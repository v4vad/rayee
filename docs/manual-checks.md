# Hands-on checks

Things the unit tests can't cover. Try them with a release build, tick what works, and fix or note what doesn't. Most of these have never been tried in the real app: the user chose (Oct 18, 2026) to test everything together with a later release.

## Recorder

- [ ] MacBook screen: the recorder grows out of the notch, and menu-bar icons beside the notch can still be clicked while it's open.
- [ ] The corners look right: smooth, 12 on every corner, nothing clipped.
- [ ] External monitor: the capsule appears on the screen with the pointer, with the same edge and shadow.
- [ ] Over a full-screen app, the recorder still shows.
- [ ] During a screen recording (⌘⇧5), the recorder doesn't appear in the video (best effort).

## Dictating and pasting

- [ ] Built-in microphone: speak the instant you press the hotkey. The first word is in the transcript.
- [ ] AirPods as the microphone: the recorder opens at once, and the red dot and start sound come a little later. Speak on the sound: the first word is there.
- [ ] While Rayee is idle there's no orange microphone dot in the menu bar, and music on AirPods keeps its full quality.
- [ ] Bluetooth headset as the microphone: dictate ten times in a row. "Couldn't start the microphone" never shows. Turn the headset off in the middle of a dictation and keep talking: the words from before and after are both there.
- [ ] After sleep, and after switching between AirPods and the built-in microphone: the next dictation works.
- [ ] Press the hotkey twice quickly, or the hotkey then Esc: the recorder closes and the orange dot goes away.
- [ ] Press the hotkey, say nothing after the start sound, press it again: nothing is pasted, the error sound plays, and "Didn't hear anything" shows the right microphone for about 3 s. Esc closes it, and the shortcut starts a new recording at once. Try it with the speakers loud.
- [ ] Say only "yes" right after the start sound: it's pasted.
- [ ] Noisy room: Rayee still stops by itself after you stop talking.
- [ ] Dictating into TextEdit shows "Pasted", the shape retracts, and the text is there.
- [ ] Finder desktop in front: the Copy card appears with the whole text, and Return copies: a tick shows, the card closes, and ⌘V works right away. ✕ appears with the pointer over the card, and closes it. Pressing the hotkey while the Copy card is open pastes into the previous app, without flicker.
- [ ] Esc while "Pasted" is showing reaches the app in front.
- [ ] Two short dictations in quick succession: both are pasted, in the order spoken, and your own clipboard is back afterwards.
- [ ] Press the hotkey, make a noise without speaking, press it again: "Didn't hear anything" shows, nothing is pasted, and nothing is added to History.
- [ ] Esc during a recording: it closes with no message.
- [ ] Change the hotkey: the new one works, and the recorder and menu show it.

## Where pasting works

Dictate a few words into each. All of these must paste:

- [ ] Notes, Mail, Messages and TextEdit
- [ ] Safari and Chrome: the address bar, a search box, Gmail and Google Docs
- [ ] Slack, VS Code or another Electron app
- [ ] Terminal and any other terminal you use
- [ ] A cell in Numbers or Excel that's selected but not opened
- [ ] A password field
- [ ] Finder: while renaming a file (in a window and on the desktop), and in its search field
- [ ] Spotlight (⌘Space), opened over Finder

These must show the Copy card:

- [ ] Finder with a file selected, and the desktop
- [ ] Switching from a text field to Finder right after stopping the recording

## Live preview

- [ ] English: grey words appear within about a second and turn white after a pause.
- [ ] Pause for 10 s mid-sentence: the recording keeps going, and new words follow on.
- [ ] Pause twice in one dictation: settled sentences are separated by a space (not "so.And").
- [ ] A dictation of 1 minute or more: only the last 2–3 lines show, and the recorder doesn't jitter.
- [ ] Switch it off: the recorder looks exactly as it does without the feature.
- [ ] Telugu: the first download shows progress, the preview is in English letters, and the paste is in Telugu script.

## Speech models

- [ ] Settings → Speech Model → Parakeet → Download & Use: progress shows, the old model keeps working meanwhile, then Parakeet is "In Use". Dictate: History says "Parakeet".
- [ ] Leave Rayee alone for 20 minutes, then dictate one short sentence: it's pasted within a second or so of stopping. Activity Monitor shows Rayee's memory low before it. The menu showed no warning.
- [ ] Download a model and press Cancel, then once more with Wi-Fi off: the model you had stays In Use and still works. Then download it fully: it switches by itself.
- [ ] Delete a model that isn't in use, then download it again.
- [ ] New install (or a fresh user account): setup downloads Parakeet with a progress bar.
- [ ] Settings → About: the Parakeet credit's links and "Show Licenses" open.
- [ ] Settings → Speech Model → Apple → Use: dictate, and the last words are there. History says "Apple". Do it once with live words off.
- [ ] Switch back to Whisper small, and press the shortcut right away while the menu-bar icon shows the arrow: recording starts at once and your words are pasted.
- [ ] Turn off Wi-Fi, quit and reopen Rayee: Whisper still loads, and Settings → Speech Model lists it as "On this Mac".
- [ ] Neither model available (for example, Apple's language set to one that isn't downloaded, offline, with a Whisper model that isn't on this Mac): the recorder explains it and "Try Again" is readable and works.

## Permissions and setup

- [ ] Microphone turned off in System Settings: the error appears with "Open Settings".
- [ ] Change a permission, then reopen the menu: the warning updates.
- [ ] Settings → About → Run Setup Again: all 5 steps work (mic bars move, Accessibility moves on by itself), and "Hello Rayee" lands in the practice box.

## Settings

- [ ] Sidebar: selecting items works and the window sizes sensibly. Opening a menu link while Settings is already open goes to the right page.
- [ ] Dictionary: add a correction for a name Rayee gets wrong, then dictate it with Parakeet and with Apple: the right spelling is pasted and in History. Edit it, then remove it.
- [ ] Dictionary: with a Whisper model, the words to listen for are still there and still help.
- [ ] History: right-click a dictation → Correct a Word…, and the same with ⌘E. After Save, the dictation shows the right word and the correction is in Dictionary.
- [ ] Menu: "Copy Last Dictation" shows the first words of your newest dictation, also right after restarting Rayee, and ⌘V pastes all of it.
- [ ] History: search works, and scrolling down loads older days. An old dictation that Smart Dictation changed offers "Show original" when opened.
- [ ] History by keyboard: arrows select, Return opens, ⌘C copies ("Copied" shows), Delete deletes, ⌘Z brings it back. Right-click has Copy, Correct a Word… and Delete.
- [ ] History with VoiceOver: each dictation reads its words and time, and offers Copy, Correct a Word and Delete as actions.
- [ ] History → "…" → Clear All History asks first. (Cancel it, unless you mean it.)
