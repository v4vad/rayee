# How Rayee works

What happens on each dictation, the rules each part must keep, and the decisions behind them. For where the code lives, see `swift/Rayee/Rayee/CLAUDE.md`.

## One dictation, start to finish

1. **Hotkey.** `HotkeyManager` listens system-wide (Option+Space by default). Pressing it again stops. It works while the speech model is loading, resting or has failed: recording starts at once.
2. **Recording.** `AudioRecorder` captures 16 kHz mono Float32. The recorder opens at once; the start sound and the red dot follow when the first audio arrives. It keeps the last 2 s from before speech is detected, so soft first words aren't lost. It stops by itself after the user has been quiet for the chosen time (default 30 s, slider 5–60 s), or at 5 minutes.
3. **Live preview** (optional, on by default). `LiveTranscriber` feeds the same audio to Apple's on-device recognizer and shows draft words in the recorder. See the rules below.
4. **Transcription.** The chosen speech model turns the audio into text: Parakeet, a Whisper model, or Apple's recognizer. If a downloaded model can't (not loaded, failed, or still loading 1 s after you stop), Apple's text is used. `DictationTranscription` decides.
5. **Tidying.** `TranscriptTidy` applies a few fixed rules: it removes tags such as `[BLANK_AUDIO]`, capitalizes the first letter and adds a final full stop if there's no punctuation. Text that was only a tag counts as nothing said: nothing is saved, and the recorder shows "Didn't hear anything" with the microphone's name for 3 s. The same goes for a recording without speech.
6. **Correcting.** `WordCorrections` swaps the wrong spellings listed in Settings → Dictionary for the right ones, whichever model wrote the text.
7. **Delivery.** `DeliveryLine` pastes one dictation at a time, in the order spoken. Just before pasting, `PasteTargetDetector` asks macOS what has the keyboard. Only if that clearly takes no text does the recorder show a Copy card instead. Otherwise `PasteManager` pastes (clipboard + Cmd+V) and puts the user's own clipboard back 1 s later. The next recording can start meanwhile.
8. **History.** The tidied and corrected text is saved in SQLite at `~/.rayee/history.db`, with the model that really wrote it. Rows from before the AI clean-up was removed may also hold the original text (`original_text`), which History still shows.

## Rules that must hold

**Which text is used**
- Parakeet or Whisper chosen and working: its text, even when it's empty. Empty means nothing was said, not a failure.
- Chosen but unable to run, or not loaded within 1 s of the recording's end: the words Apple already heard live. Only with live words off, or if Apple stopped early, does Apple go over the recorded audio.
- Apple chosen: Apple's text, with no fallback. No other model is loaded or downloaded.
- Neither can work: the recorder says so and offers Try Again, which reloads the model and gets Apple's language files.

**Is there somewhere to paste?** (`PasteTargetRules`)
- Losing a paste that works is worse than missing a bad one. Errors, no answer within 0.3 s, unknown kinds, lists, tables and web pages all mean "can't tell", and Rayee pastes.
- "Clearly no" is only: Rayee itself, the Dock and similar; files in Finder (not renaming); and an ordinary button, checkbox or slider in an app with macOS's own controls.
- Browsers, Electron, Qt and similar apps aren't asked: what they report isn't evidence.
- Only the kind of thing is read (its role and the names of its attributes), never what's in it.

**The model in memory** (`SpeechModelManager`)
- A model picked before it's downloaded takes over once it's here, but never in the middle of a dictation. If the download fails or is cancelled, the current one stays (`PendingModelSwitch`).
- Only the chosen model is ever loaded, and never two at once. macOS can't stop preparing a model halfway, so after a switch the new one waits until the old one is really gone.
- It loads when Rayee starts and leaves memory after 15 minutes without a dictation. A recording brings it back and never waits for it. That usually takes 0.1 s (Parakeet) to 1.4 s (Whisper turbo), but macOS sometimes needs 10 to 30 s to prepare a model again (over 2 minutes for turbo). Then Apple writes that dictation, and the load finishes for the next one.
- Resting, and coming back from it, count as ready: no warning, no "loading", and no activity that would hold back an update.

**Starting the microphone** (`MicrophoneStart` has the rules, `MicrophoneStandby` does the work)
- While idle, the microphone is made ready but never turned on: no orange indicator and no idle work. Only with permission already given, and only for built-in and cabled microphones. A Bluetooth headset could switch to call mode and an iPhone could wake up, so those, and software microphones, are set up when the shortcut is pressed.
- It's made ready again when the default microphone or its format changes, after waking, and after each recording. Just before use it's compared with the current microphone. If it's stale, doesn't start, or gives no audio for 0.7 s, a new one is set up.
- No audio within 2 s of macOS starting the microphone is an error. The time a headset needs to connect isn't counted, up to 8 s.
- macOS can stop the microphone by itself: a headset settling into call mode just after the start, or disappearing halfway. Then a new one is opened at once for the same recording (whichever is the default now), without a second start sound and with everything already recorded kept. At most 3 times in 10 s. If none works, the words so far are written; only without any does the error show.
- Never hold on to the `AVAudioEngine` in a configuration-change message: it may already be on its way out, and that crashed the app (Dec 2026). Keep its identity only. A finished engine is let go 2 s later.
- Completely blank audio (a headset still switching) holds back the start sound and dot for up to 1 s. In Noisy room mode they also wait until the room is measured (0.2 s), so the sound doesn't disturb it.
- The start sound isn't speech: for 0.6 s after it, up to 0.25 s of sound is put down to it. That audio is still kept, and anything longer counts as speech.
- The microphone is opened and closed on its own queue, never on the main thread, which also handles every key press.

**Apple's recognizer**
- It needs no speech-recognition permission. Don't add one, or a prompt.
- When its text is used, finish it properly (`LiveTranscriber.finish`): cancelling drops the last words.
- When Apple writes the pasted text it runs without `fastResults`, which costs accuracy ("things taste civil" for "things stay civil"). So its live words come about 4 s after you start instead of 1 s.
- macOS reports a language as not installed until the app reserves it, even if the files are on the Mac. `LivePreviewPreparer.claimIfOnThisMac` reserves it without downloading. Downloads happen only in setup, in Settings, or with Try Again.

**Live preview**
- Apple's recognizer **crashes the app if it gets Float32 audio.** Always convert to `SpeechAnalyzer.bestAvailableAudioFormat` (16 kHz mono Int16 on the user's Mac).
- With a working Parakeet or Whisper model it's a preview only: it never changes what's pasted, and stopping, pasting and cancelling never wait for it.
- If it fails, isn't available, or the language isn't supported, dictation works exactly as without it. Failures are logged, never shown.
- It uses the audio Rayee already records, tapped before speech detection, and never opens the microphone a second time.
- At most 3 lines show. The recorder grows one line at a time and never shrinks while recording, so it doesn't jitter.
- Pauses never end a recording. The user stops with the hotkey; silence auto-stop is only a safety net.

**Recorder look (approved by the user)**
- Never covers the menu bar beside the notch. Inside the menu bar it stays as wide as the notch, and grows **down**.
- T shape: notch-wide band, 300 pt body below the menu bar. Smoothed corners: 12 everywhere on notched screens (since v0.10.4), 22 on the capsule.
- Pure black at the top lifting to `white 0.06`; glass edge brightest along the bottom; soft shadow; 24 white bars, 2 pt wide with 4 pt gaps, centred under the camera; steady red dot.
- Copy card (Dec 2026): the whole text beside a soft grey round Copy button, no stock buttons. 60 pt tall for one or two lines, up to 15 lines, then it scrolls. Corners: 30 on the capsule, 12 on notched screens. No ✕ (the user rejected it): Esc closes it, and it closes by itself after 20 s unless the pointer is over it. Copying shows a tick for 0.6 s and gives the keyboard back at once.
- The window is hidden from screenshots and screen recordings (`panel.sharingType = .none`). To tune the look, temporarily switch it to `.readOnly` on a throwaway branch so screenshots show it, and switch it back before shipping.
- Rejected: an S-curve flare ("chimney"), coloured or voice-reactive glows, cyan bars, a notch-width body (too few words per line).

**History**
- `HistoryManager.newest` is read from the database, because the list may be filtered by a search. "Copy Last Dictation" uses it.
- Deleting removes the row at once. Undo is kept in memory only, for 10 s.

**Tidying**
- Fixed rules only. They never add, change or drop a spoken word.

**Corrections** (`WordCorrections`)
- Whole words only, in any language, ignoring capitals. Punctuation next to the words stays. Any run of spaces counts as one; a hyphen isn't a space.
- The longest wrong spelling wins, and the result of a correction is never corrected again.
- They run after tidying, so the right spelling comes out exactly as entered, even at the start of a sentence.
- What the user enters is plain text, never a pattern.
- The live words aren't corrected: they're only a preview.
- "Correct a Word…" in History also changes that dictation's saved text, never its `original_text`.
- Saved in the app's settings under `corrections`, a dictionary of wrong → right. Rayee reads it when it starts.

**Unit tests**
- They run inside a hidden copy of Rayee that shares the installed app's settings, so `Config.isRunningTests` keeps them away from saved settings, `~/.rayee` and the hotkey.
- `RealSpeechTests` runs the real models on copies you make for it, one part with the network cut off. It's skipped unless asked for; see the file.

**Privacy**
- No log file. `AppLogger` prints to Xcode's console only, and dictated text is never logged.

## Models

- **Where they live:** `~/.rayee`. Parakeet is one folder, `fluidaudio_models/parakeet-ultra`. A Whisper model needs two parts in `whisperkit_models`: its own folder and a tokenizer (`models/openai/<name>`). `SpeechModelFiles` decides whether a model is whole; a download that stopped partway counts as missing.
- **Loading:** a complete model loads from disk with no network request. Rayee goes online only for a missing part, or once to repair files that fail to load. It never deletes a model by itself, only a damaged file it is about to download again.
- **Recommended:** Parakeet Ultra (632 MB), the default for new installs. Existing installs keep the model they have, so nobody gets a surprise download.
- **Languages:** Parakeet knows English and 24 other European languages. It has no Telugu; Whisper does.
- **Memory** (measured on an M4 Pro, whole app): Parakeet 670 MB loaded, about 58 MB resting. Whisper small 563 MB and 56 MB.
- **Adding another FluidAudio model:** add a case to `FluidAudioModel`; the compiler points to the rest.
- **FluidAudio's network use:** it only reads from huggingface.co, when Rayee downloads or repairs a model. Loading uses `loadLocal`, which has no network code. Its logging is switched off, because it can include dictated text.

## Updates

Sparkle reads `appcast.xml` from the `main` branch. A downloaded update installs and relaunches once Rayee has been idle (nothing recording or transcribing) for 2 minutes. Releases are built, signed and notarized on the user's Mac with `/publish-release`; there's no cloud build.

## Decisions worth remembering

| Decision | Why |
|---|---|
| Apple's recognizer for the preview, the chosen model for the pasted text | Apple's is fast and runs in its own process (about 10 MB extra for Rayee). |
| Apple's recognizer is a choice, and the fallback for the others | The user always gets their words, and Rayee can stay light with no model of its own. No model is removed because another does better. |
| Parakeet Ultra is the recommended model (Dec 2026) | In our test on Indian-accented English it got 3.7% of words wrong (Whisper small 8.5%, turbo 5.1%), wrote nothing on silence, and took about 0.05 s for 8 s of speech. Cohere Nano was as accurate with better punctuation, but was two weeks old and marked beta. |
| Dictionary words don't reach Parakeet | Tested on 100 computer-voice clips. The library's built-in word boost got 32 of 50 names right with and without it, and changed ordinary words ("Bangles" to "Bengals", "My cook" to "May cook"). Its other method needs a second model of about 100 MB. |
| Corrections are plain swaps the user enters, with none built in | Models get ordinary words right but not names, and only Whisper takes hints. Swaps work with every model and are predictable. Everyone's names differ. |
| FluidAudio is linked without its text-to-speech, speaker and number-formatting parts | Its package "traits" are empty in the Xcode project. Keep them so, or the app grows. Release builds also strip debug symbols. |
| Telugu preview shows English letters; the paste is Telugu script | That's what Apple returns. Revisit after real Telugu use. |
| Apple's language is a setting (default English (India)) | Apple's recognizer needs one language per recording; Whisper still detects the language by itself. |
| No "can't hear you" warning during a recording | User decision (Dec 2026). The message comes only afterwards. |
| No "stop at a natural pause" | The user pauses to think. They stop with the hotkey. |
| No fast-mode switch | WhisperKit already decodes greedily; the switch could do nothing. |
| No AI clean-up (Smart Dictation removed, Dec 2026) | In the user's history it changed nothing or only punctuation 78% of the time, and at least 9 of 446 results were badly wrong (it answered the dictation or made up text). Fixed rules are predictable, and the app is far smaller. |
| WhisperKit, Sparkle and FluidAudio follow releases (from 1.2.0, 2.11.0 and 0.18.8, below the next major version) | A fresh checkout may pick up a newer minor release, so read its notes for changed defaults. We keep WhisperKit 1.2.0's own: quiet, uncertain stretches now count as silence, and speech that starts late in a window is kept. |
| No log file | The user felt a log "might seem shady". |
| Rejected: trimming trailing silence before transcription, changing the clipboard backup | User decisions. |
| Never make the user grant microphone or Accessibility again | Test builds signed differently count as a new app to macOS, so avoid them on the user's Mac. |
