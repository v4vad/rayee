//
//  TranscriptionCoordinator.swift
//  Rayee
//
//  Coordinates the entire transcription flow:
//  1. Start recording (via AudioRecorder)
//  2. Turn the audio into text on-device, with the chosen speech model
//  3. Save to history and auto-paste if enabled
//
//  This keeps AppState simple - it just observes the coordinator's state.
//

import Foundation
import Combine

/// Result of a transcription attempt
enum TranscriptionResult {
    /// The text is ready and about to be pasted. `.success` follows
    case delivering
    /// didPaste is false when the text still has to reach the user some other way.
    /// isLatest is false when the next recording has started since
    case success(text: String, didPaste: Bool, isLatest: Bool)
    /// No speech, or the speech model found no words in it
    case nothingHeard(microphone: String?)
    case error(message: String, action: RecorderErrorAction?)
}

/// Turns internal errors into short, plain-language messages for the recording panel.
enum UserFacingError {
    static func message(for error: Error) -> String {
        if let recorderError = error as? AudioRecorderError {
            switch recorderError {
            case .noMicrophonePermission:
                return "Rayee can't use the microphone. Allow it in System Settings → Privacy & Security → Microphone, then try again."
            case .engineStartFailed:
                return "Couldn't start the microphone. Check that one is connected and not in use by another app."
            case .noAudioRecorded:
                return "Rayee didn't hear anything. Check your microphone and try again."
            }
        }
        if let unavailable = error as? SpeechUnavailableError {
            switch unavailable {
            case .apple:
                return "Rayee couldn't write that down. Apple's speech files for your language aren't ready on this Mac."
            case .modelAndApple:
                return "Rayee couldn't write that down. Your speech model isn't ready, and Apple's isn't on this Mac to fill in."
            }
        }
        return "Transcription failed: \(error.localizedDescription)"
    }

    /// The button the recorder offers with this error, if any.
    static func action(for error: Error) -> RecorderErrorAction? {
        if let recorderError = error as? AudioRecorderError, case .noMicrophonePermission = recorderError {
            return .openMicrophoneSettings
        }
        if error is SpeechUnavailableError { return .reloadSpeechModel }
        return nil
    }
}

/// Coordinates the recording → transcription → paste flow
class TranscriptionCoordinator: ObservableObject {
    /// Current phase of the transcription process
    @Published private(set) var isRecording = false
    @Published private(set) var isTranscribing = false

    /// Dependencies
    private let settings: SettingsManager
    private let historyManager: HistoryManager
    private let audioFeedback: AudioFeedback
    private let pasteManager: PasteManager

    /// Audio recorder instance (created per recording session)
    private var audioRecorder: AudioRecorder?

    /// Apple's recognizer, listening while the user speaks (created per recording session, only if needed)
    private var liveTranscriber: LiveTranscriber?

    /// The speech model and Apple language this recording started with
    private var choice = SpeechModelChoice.apple
    private var language = LivePreviewLanguages.defaultIdentifier

    /// Counts recordings, to tell whether another one started while a text was being pasted
    private var recordingNumber = 0

    /// Whether to auto-paste after current transcription
    private var pendingAutoPaste = false

    /// Everything Rayee pastes goes through this line, so dictations land in the order they were spoken
    let deliveryLine: DeliveryLine

    /// Callback when transcription completes
    var onTranscriptionComplete: ((TranscriptionResult) -> Void)?

    /// Callback when the microphone really hears the user (for the red dot)
    var onListening: (() -> Void)?

    /// Callback for audio level updates (for waveform visualization)
    var onAudioLevelUpdate: ((Float) -> Void)?

    /// Callback for live words while recording (for the recorder's preview)
    var onLiveTranscript: ((LiveTranscript) -> Void)?

    // MARK: - Initialization

    init(
        settings: SettingsManager = .shared,
        historyManager: HistoryManager = .shared,
        audioFeedback: AudioFeedback = .shared,
        pasteManager: PasteManager = .shared
    ) {
        self.settings = settings
        self.historyManager = historyManager
        self.audioFeedback = audioFeedback
        self.pasteManager = pasteManager
        // No wait before pasting: the recorder never takes focus away from the user's app
        self.deliveryLine = DeliveryLine(paste: { text, done in
            await pasteManager.paste(text, done: done)
        })
    }

    // MARK: - Public Methods

    /// Start the transcription flow
    /// - Parameter autoPaste: If true (and enabled in settings), text is pasted automatically
    func startTranscription(autoPaste: Bool = false) {
        guard !isRecording && !isTranscribing else {
            print("[TranscriptionCoordinator] Already in progress")
            return
        }

        pendingAutoPaste = autoPaste
        startRecording()
    }

    /// Stop recording and send audio for transcription
    func stopRecording() {
        if isRecording {
            audioRecorder?.stopRecording()
        }
    }

    /// Cancel recording without transcribing (e.g., user pressed Escape)
    func cancel() {
        if isRecording {
            stopLiveTranscriber()
            audioRecorder?.cancelRecording()
            audioRecorder = nil
            isRecording = false
            audioFeedback.playErrorSound()
        }
        // A transcription already in progress runs to completion
    }

    // MARK: - Private Methods

    /// Start recording audio
    private func startRecording() {
        // Nothing to ask: start in this very moment
        if AudioRecorder.hasMicrophonePermission() {
            beginRecordingSession()
            return
        }
        Task { @MainActor in
            // Request microphone permission if needed
            let hasPermission = await AudioRecorder.requestMicrophonePermission()
            if !hasPermission {
                // Permission might show denied but still work - try anyway
                print("[TranscriptionCoordinator] Permission check returned false, attempting recording...")
            }

            self.beginRecordingSession()
        }
    }

    /// Actually start the audio recording session
    private func beginRecordingSession() {
        // The shortcut can be pressed twice while macOS asks for permission
        guard !isRecording && !isTranscribing else { return }

        // This opens the recorder. The start sound and the red dot wait until the microphone hears something.
        isRecording = true
        recordingNumber += 1

        // Create recorder with user's settings
        let recorder = AudioRecorder(
            silenceDuration: settings.silenceDuration,
            adaptiveVADEnabled: settings.adaptiveVADEnabled
        )
        audioRecorder = recorder
        recorder.onListening = { [weak self, weak recorder] in
            guard let self else { return }
            self.onListening?()
            if self.audioFeedback.playStartSound() { recorder?.startSoundPlayed() }
        }

        // Set up callbacks
        recorder.onRecordingComplete = { [weak self] result in
            self?.handleRecordingComplete(result)
        }

        // Forward audio levels to the UI for waveform visualization
        recorder.onAudioLevel = { [weak self] level in
            self?.onAudioLevelUpdate?(level)
        }

        // Apple's recognizer hears the same audio: to show words while the user speaks,
        // and to write the text when it's the chosen speech model.
        choice = SpeechModelChoice(id: settings.selectedSpeechModel)
        language = settings.livePreviewLanguage
        if let use = AppleSpeechUse.whileRecording(choice, showsWords: settings.livePreviewEnabled) {
            let transcriber = LiveTranscriber(languageIdentifier: language, use: use)
            liveTranscriber = transcriber
            recorder.onRawBuffer = { [weak transcriber] buffer in
                transcriber?.append(buffer)
            }
            if use.showsWords {
                transcriber.onTranscript = { [weak self, weak transcriber] transcript in
                    guard let self, let transcriber, self.liveTranscriber === transcriber else { return }
                    self.onLiveTranscript?(transcript)
                }
            }
            transcriber.start()
        }

        recorder.startRecording()
    }

    /// Tear down Apple's recognizer without waiting for it
    private func stopLiveTranscriber() {
        liveTranscriber?.stop()
        liveTranscriber = nil
    }

    /// Handle when recording finishes
    private func handleRecordingComplete(_ result: Result<RecordingResult, AudioRecorderError>) {
        let microphone = audioRecorder?.microphoneName
        audioRecorder = nil
        isRecording = false
        let live = liveTranscriber
        liveTranscriber = nil

        switch result {
        case .success(let recordingResult):
            AppLogger.log("Recording complete: \(String(format: "%.1f", recordingResult.duration))s", category: "transcription")
            transcribeRecording(recordingResult, live: live, microphone: microphone)

        case .failure(let error):
            live?.stop()
            // A denied microphone records pure silence or nothing at all. Say so.
            if !AudioRecorder.hasMicrophonePermission() {
                AppLogger.log("Nothing heard and microphone permission is missing", category: "transcription")
                handleRecordingError(AudioRecorderError.noMicrophonePermission)
                return
            }
            if case .noAudioRecorded = error {
                AppLogger.log("Recording ended with no speech detected", category: "transcription")
                handleNothingHeard(microphone: microphone)
            } else {
                AppLogger.log("Recording failed: \(error.localizedDescription)", category: "transcription")
                handleRecordingError(error)
            }
        }
    }

    /// Tell the user no words came out, and which microphone was listening
    private func handleNothingHeard(microphone: String?) {
        audioFeedback.playErrorSound()
        onTranscriptionComplete?(.nothingHeard(microphone: microphone))
    }

    /// Handle recording errors
    private func handleRecordingError(_ error: Error) {
        stopLiveTranscriber()
        isRecording = false
        audioRecorder = nil
        audioFeedback.playErrorSound()
        onTranscriptionComplete?(.error(
            message: UserFacingError.message(for: error), action: UserFacingError.action(for: error)))
    }

    /// Turn the recording into text with the chosen speech model, or Apple's if that one can't
    private func transcribeRecording(_ result: RecordingResult, live: LiveTranscriber?, microphone: String?) {
        isTranscribing = true
        let language = language
        let vocabulary = settings.vocabularyList
        let corrections = settings.corrections
        let transcription = DictationTranscription(
            choice: choice,
            modelIsLoaded: { await SpeechModelManager.shared.isLoaded(within: $0) },
            model: { try await SpeechModelManager.shared.transcribe(result.audioData, vocabulary: vocabulary) },
            appleLive: live.map { live in { await live.finish(timeout: Config.appleFinishTimeout) } },
            appleRecorded: {
                try await LiveTranscriber.transcribe(result.audioData, languageIdentifier: language)
            })

        Task { @MainActor in
            // Once the chosen model's text is in, drop the preview without waiting for it
            defer { live?.stop() }
            do {
                let heard = try await transcription.run()
                self.handleTranscriptionSuccess(
                    Self.finalText(heard.text, corrections: corrections), model: heard.model, microphone: microphone)
            } catch {
                self.handleTranscriptionError(error)
            }
        }
    }

    /// The text to paste and save, whichever model wrote it. Corrections come last, so that tidying
    /// can't capitalize a name the user wants in small letters.
    static func finalText(_ heard: String, corrections: WordCorrections) -> String {
        corrections.apply(to: TranscriptTidy.tidy(heard))
    }

    /// Handle successful transcription
    private func handleTranscriptionSuccess(_ text: String, model: String, microphone: String?) {
        isTranscribing = false
        AppLogger.log("Transcription succeeded: \(text.count) characters", category: "transcription")
        guard !text.isEmpty else {
            handleNothingHeard(microphone: microphone)
            return
        }
        audioFeedback.playStopSound()
        historyManager.saveTranscription(text: text, model: model)

        guard RecorderRules.canPaste(
            requested: pendingAutoPaste,
            enabled: settings.autoPasteEnabled,
            text: text,
            hasAccessibility: pasteManager.hasAccessibilityPermission())
        else {
            onTranscriptionComplete?(.success(text: text, didPaste: false, isLatest: true))
            return
        }
        // The next recording may start while this one is being pasted
        onTranscriptionComplete?(.delivering)
        let number = recordingNumber
        deliveryLine.add(text) { [weak self] didPaste in
            guard let self else { return }
            self.onTranscriptionComplete?(
                .success(text: text, didPaste: didPaste, isLatest: number == self.recordingNumber))
        }
    }

    /// Handle transcription errors
    private func handleTranscriptionError(_ error: Error) {
        isTranscribing = false
        AppLogger.log("Transcription failed: \(error.localizedDescription)", category: "transcription")
        audioFeedback.playErrorSound()
        onTranscriptionComplete?(.error(
            message: UserFacingError.message(for: error), action: UserFacingError.action(for: error)))
    }
}
