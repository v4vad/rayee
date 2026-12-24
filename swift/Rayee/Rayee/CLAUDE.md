# Swift App — Rayee

macOS menu bar app built with SwiftUI. No server. How a dictation flows and the rules each part must keep: `docs/how-it-works.md`.

## Where things live

**Dictation flow**
- `TranscriptionCoordinator` runs one dictation: record → transcribe → tidy → correct → deliver
- `AppState` is the shared state all views read; `DictationDelivery` pastes them one at a time, in order (pure)
- `HotkeyManager` (global hotkey, CGEvent tap), `HotkeyPickerView` (choosing it)
- `MicrophoneStart` (when to signal "talk now", give up, or reuse a prepared microphone; pure), `MicrophoneStandby` (keeps the microphone ready but off, and opens it)
- `AudioRecorder` (one recording: speech detection, silence auto-stop), `AudioLevelMonitor` (waveform levels), `AudioFeedback` (start/stop sounds)
- `SpeechModelManager` (the model in memory: loading, resting, speech to text), `FluidAudioSpeechModel` (Parakeet), `WhisperSpeechModel` (Whisper)
- `SpeechModelCatalog` (which models there are, the recommended one, plain names, reasons and sizes; pure), `SpeechModelStore` (list and downloads), `SpeechModelFiles` (what's on disk, whether it's complete, load or download)
- `SpeechModelChoice` (which model is chosen, when a new one takes over, whether it's ready, when it may leave memory, and whose text wins; pure)
- `LiveTranscriber` (Apple's recognizer: preview, final text, recorded audio), `LiveTranscript` (draft vs settled words), `LivePreviewLanguages` (Apple's languages: list, state and downloads)
- `TranscriptTidy` (fixed rules applied to the text before pasting; pure), `WordCorrections` (the user's "write Y instead of X" swaps, applied after it; pure)
- `PasteTargetDetector` (does what has the keyboard take text? The rules are pure), `PasteManager` (paste and clipboard restore)
- `HistoryManager` (SQLite, undo), `TranscriptionRecord`, `HistoryList` (days, shortening long dictations; pure)

**Recorder (the notch / capsule)**
- `RecorderController` (the window), `RecorderState` (states, heights, Esc and click rules; pure), `RecorderView` (what it shows)
- `NotchGeometry` (position and size; pure), `NotchShape` (the outline and its smoothed corners)

**Settings, menu, setup**
- `SettingsView` (sidebar) with `GeneralSettingsTab`, `RecordingSettingsTab`, `ModelsSettingsTab` + `ModelRow` (Speech Model), `VocabularySettingsTab` (Dictionary: corrections and words for Whisper), `HistoryView`, `CorrectionSheet` (add, edit, or correct a word from History), `AboutSettingsTab`
- `SettingsManager` (all settings, UserDefaults), `Config` (fixed numbers: timeouts, sizes, limits)
- `SimpleMenuView` (menu-bar menu), `SystemStatus` (what's blocking Rayee and where to fix it), `OnboardingView` (5-step setup)
- `RayeeApp` (entry point), `UpdateManager` (Sparkle, install when idle), `AppLogger` (Xcode console only)

Files marked "pure" have no AppKit, so they're where unit tests live (`RayeeTests/`).
