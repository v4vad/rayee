# Rayee Roadmap

## Next feature: in-place preview

Show the live words at the text cursor, in the app you're typing into, instead of only in the notch. The likely route is a macOS input method's temporary "marked text". Brainstorm first, then a quick spike in the apps the user dictates into most, before any real build.

## Next update (not released yet)

- **Smart Dictation (the AI clean-up) removed**, so the app is much smaller. Simple fixed rules now add the first capital and final full stop, and drop tags like `[BLANK_AUDIO]`. Why: [docs/how-it-works.md](docs/how-it-works.md).
- **Parakeet is the new recommended speech model** (NVIDIA's, improved by Moondream): fewer mistakes than Whisper small and faster. New installs get it; existing ones keep their model until you pick another. Why: [docs/how-it-works.md](docs/how-it-works.md).
- **The speech model leaves memory after 15 minutes without a dictation** and comes back when you start recording. If it isn't back in time, Apple's recognizer writes that one.
- **"Download & Use" now does both:** the model you had stays in use until the new one is downloaded.
- **"Copy Last Dictation" in the menu**, with its first few words.
- **"Pasted" is more often true:** if you're clearly not in a place that takes text, such as files in Finder, the Copy card appears instead.
- **New Copy card:** a small pill with your whole text (up to 15 lines, then it scrolls) and one round Copy button, which shows a tick. Esc closes it, or it closes by itself after 20 seconds.
- **"Didn't hear anything"** shows for 3 seconds, with the microphone that was used, when a recording has no words.
- **Corrections in Settings → Dictionary:** "when Rayee writes X, write Y instead", for names. They work with every speech model. In History, right-click a dictation (or press ⌘E) → Correct a Word… to add one and fix that dictation too.
- **New History page:** by day, whole messages, a Copy button that's always there, and undo for Delete.
- **New Speech Model page:** four models with plain names and a reason for each. Downloads can be cancelled, and sizes are now the real ones (Whisper Small is 486 MB, not 244).
- **Apple's recognizer is a speech model you can choose**, and it fills in when another model isn't ready. The shortcut works while a model is loading. History shows which model wrote each dictation.
- **Starts without the internet:** a model that's on the Mac loads from disk. Settings lists what's on this Mac when offline too.
- **The speech model loads when Rayee starts**, not at the first dictation, so the first one is faster.
- **First words aren't lost:** the microphone is made ready in advance (but stays off), the start sound and red dot wait until it really hears you, and the last 2 seconds before detected speech are kept.
- **Bluetooth microphones:** no more false "Couldn't start the microphone" when a headset switches to call mode. If the microphone changes or disappears while you talk, Rayee goes on with the next one and keeps your words. Fixed a crash when the microphone changed.
- **Fixed:** a small memory leak with every key pressed. WhisperKit 1.2.0 and Sparkle 2.11.0.

## Known issues

- **"Pasted" can flash briefly** at the start of a new recording.
- **Apple's language isn't downloaded by itself on Macs that are already set up.** If it's missing, there are no live words and no fallback until Settings → Recording is opened or Try Again is pressed. New setups download it.
- **Dictionary words reach only Whisper models**, not Parakeet or Apple's recognizer. Corrections work with all of them.
- **Parakeet has no Telugu.** Use a Whisper model for it.

## Hands-on checks

Things no unit test covers. Walk through [docs/manual-checks.md](docs/manual-checks.md) with a release build.

---

## Shipped

- **v0.10.4** (Oct 31, 2026): tighter notch recorder corners (12 instead of 20); docs cleaned up.
- **v0.10.3** (Oct 31): new app icon.
- **v0.10.2** (Oct 31): updates install by themselves after 2 minutes idle; no log file at all.
- **v0.10.1** (Oct 31): faster live words, fewer redraws, Settings restyled like System Settings, macOS 27's "Device Control and Data Access" name in warnings.
- **v0.10** (Oct 30): live preview of your words in the recorder (Apple's on-device recognizer); notch recorder; Settings sidebar; 5-step setup guide; Smart Dictation uses Apple Intelligence or Qwen3; dictations stay in order when one is still being cleaned up. Needs macOS 26.
- **v0.9** (Oct 15): large-v3 turbo speech model for new installs; choice of writing model; Smart Dictation cleans up instead of answering what you dictated.
- **v0.8** (Oct 15): errors shown instead of the panel silently closing; recordings up to 5 minutes; first word no longer clipped; clipboard put back after paste.
- **v0.4**: Python removed. One native Swift app with WhisperKit and mlx-swift-lm.
