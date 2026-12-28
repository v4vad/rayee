# Rayee

A local voice-to-text app for macOS. Press a hotkey, speak, and your words are typed wherever your cursor is. Everything runs on your Mac.

## Install

1. Download **Rayee.dmg** from the [latest release](https://github.com/v4vad/rayee/releases/latest)
2. Open the DMG and drag Rayee to Applications
3. Launch Rayee. It lives in your menu bar, and a short setup guide walks you through the rest
4. Allow the microphone, and Accessibility (called **Device Control and Data Access** on macOS 27) so Rayee can paste for you

**Requirements:** macOS 26 or later, Apple Silicon Mac (M1 or newer)

Rayee updates itself: new versions download in the background and install when you're not dictating.

## Features

- **Private** - Speech models run on your Mac. Nothing you say leaves it, and Rayee keeps no log of what you dictate. The internet is only needed to download models and updates.
- **Global hotkey** - Start and stop from any app (Option+Space by default)
- **Notch recorder** - A small recorder grows out of the notch while you dictate (a floating capsule on screens without a notch)
- **Live preview** - See your words in the recorder as you speak (English, Telugu and more, using macOS's own recognizer)
- **Auto-paste** - The text goes where your cursor is. When there's nowhere to paste, Rayee shows it with a Copy button, and your clipboard is put back afterwards
- **Dictionary** - Correct names it gets wrong ("write Y instead of X"), with every speech model. Whisper models can also be given names and technical terms to listen for
- **History** - Search and copy past dictations
- **Stops by itself** - Recording ends when you stop talking for a while (you choose how long), or press the hotkey again

## Models

- **Parakeet** (recommended, about 630 MB): fast and accurate in English and 24 other European languages.
- **Whisper** (75 MB to 1.6 GB): many more languages, run by [WhisperKit](https://github.com/argmaxinc/WhisperKit).
- **Apple:** the recognizer built into macOS. It also fills in when the model you chose isn't ready.
- Only the model you choose is downloaded, to `~/.rayee`. It leaves memory after 15 minutes without a dictation.

### Credits

The Parakeet model is [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) by Moondream, based on [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) by NVIDIA, [converted to Core ML](https://huggingface.co/FluidInference/parakeet-ultra-coreml) by FluidInference. It's licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), and Rayee uses it unchanged. It runs with [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0).

## Building from source

Rayee is a single native Swift app: no server, no Python.

### Prerequisites
- macOS 26+, Apple Silicon
- Xcode 26+

### Build and run
```bash
open swift/Rayee/Rayee.xcodeproj
# Press Cmd+R in Xcode
```

### Run the tests
```bash
xcodebuild test -project swift/Rayee/Rayee.xcodeproj -scheme Rayee -destination 'platform=macOS'
```
