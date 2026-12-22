//
//  AppState.swift
//  Rayee
//
//  Tracks the app's current state: what it's doing, transcribed text, errors, etc.
//  This is the "brain" that all UI components read from.
//  Recording → transcription → paste lives in TranscriptionCoordinator.
//

import Foundation
import SwiftUI
import AppKit
import Combine

// What the app is currently doing
enum AppStatus: String {
    case ready = "Ready"
    case recording = "Listening..."
    case transcribing = "Transcribing..."
    case error = "Error"

    /// What the shortcut does now. A speech model that is loading or failed doesn't matter:
    /// recording starts at once, and Apple's recognizer fills in.
    var hotkeyAction: HotkeyAction {
        switch self {
        case .ready, .error: return .start
        case .recording: return .stop
        case .transcribing: return .ignore
        }
    }

    func menuBarIcon(isSpeechModelLoading: Bool) -> String {
        switch self {
        case .ready: return isSpeechModelLoading ? "arrow.down.circle" : "waveform"
        case .recording: return "waveform.circle.fill"
        case .transcribing: return "text.bubble"
        case .error: return "exclamationmark.triangle"
        }
    }
}

enum HotkeyAction {
    case start, stop, ignore
}

/// Main state container - all UI components read from this
class AppState: ObservableObject {
    /// Shared singleton so both SwiftUI views and AppKit controllers use the same state
    static let shared = AppState()

    // MARK: - Published State

    /// Current status (ready, recording, etc.)
    @Published var status: AppStatus = .ready {
        didSet { lastActivity = Date() }
    }

    /// When Rayee last started or finished something; updates wait for a quiet spell after it
    private(set) var lastActivity: Date?

    /// True while a dictation is being recorded, transcribed or shown
    var isBusy: Bool {
        status == .recording || status == .transcribing || recorder.phase != .hidden
    }

    /// The transcribed text from your speech
    @Published var transcribedText: String = ""

    /// Error message if something goes wrong
    @Published var errorMessage: String?

    /// Whether the chosen speech model is loaded and ready
    @Published var isSpeechModelReady: Bool = false

    /// Whether the chosen speech model is being downloaded or loaded
    @Published var isSpeechModelLoading: Bool = false

    /// The speech model in use
    @Published private var speechModel = SpeechModelChoice(id: SettingsManager.shared.selectedWhisperKitModel)

    /// The user picked Apple while its language was still missing; it becomes the model in use once downloaded
    private var waitingForApple = false

    /// The user pressed Try Again; if that fails too, the recorder says so
    private var isTryingAgain = false

    // MARK: - Dependencies

    /// Handles recording → transcription → paste flow
    private let transcriptionCoordinator = TranscriptionCoordinator()

    /// Manages global hotkey listening
    let hotkeyManager = HotkeyManager.shared

    /// Shows the recorder that grows out of the notch
    private let recorder = RecorderController()

    /// For observing state changes
    private var cancellables = Set<AnyCancellable>()

    /// When set (onboarding's "Try it" step), finished text goes here instead of being pasted
    var practiceHandler: ((String) -> Void)?

    // MARK: - Initialization

    init() {
        setupBindings()
        setupHotkey()
        // Unit tests must not listen for the user's hotkey or load a model from ~/.rayee
        guard !Config.isRunningTests else { return }
        startHotkeyListening()
        loadSpeechModel()
        MicrophoneStandby.shared.refresh()
    }

    deinit {
        hotkeyManager.stop()
    }

    // MARK: - Public Methods

    /// Start recording and transcription
    /// When autoPaste is true (and settings allow), text is pasted where cursor is
    func startTranscription(autoPaste: Bool = false) {
        guard status.hotkeyAction == .start else { return }
        errorMessage = nil
        transcriptionCoordinator.startTranscription(autoPaste: autoPaste)
    }

    /// Stop recording and begin transcription (called from UI button)
    func stopRecording() {
        transcriptionCoordinator.stopRecording()
    }

    /// Get the chosen speech model ready: at startup, after a new choice, or to try again.
    /// With Apple's chosen, no Whisper model is loaded or downloaded.
    func loadSpeechModel() {
        let choice = SpeechModelChoice(id: SettingsManager.shared.selectedWhisperKitModel)
        speechModel = choice
        Task { @MainActor in
            let language = SettingsManager.shared.livePreviewLanguage
            switch choice {
            case .apple:
                WhisperKitManager.shared.unload()
                LivePreviewLanguages.shared.choose(language)
            case .whisper(let name):
                // Apple's recognizer fills in while Whisper loads. This only looks; it never downloads.
                Task { await LivePreviewLanguages.shared.check(language) }
                await WhisperKitManager.shared.loadModel(name)
            }
        }
    }

    /// The recorder's Try Again: load the speech model afresh, and get Apple's files if they're missing.
    @MainActor
    private func tryAgain() {
        if WhisperKitManager.shared.isLoaded { WhisperKitManager.shared.unload() }
        LivePreviewLanguages.shared.choose(SettingsManager.shared.livePreviewLanguage)
        loadSpeechModel()
        isTryingAgain = true   // Last, so the state before the new attempt isn't taken for its result
    }

    /// Switch to another speech model that's already on this Mac
    @MainActor
    func useSpeechModel(_ id: String) {
        waitingForApple = false
        WhisperKitModelManager.shared.selectModel(id)
        loadSpeechModel()
    }

    /// Switch to Apple's recognizer. If its language is missing, it's downloaded first and
    /// the current model stays in use until then.
    @MainActor
    func useAppleSpeech() {
        if LivePreviewLanguages.shared.state == .ready {
            useSpeechModel(SpeechModelChoice.appleID)
        } else {
            waitingForApple = true
            LivePreviewLanguages.shared.choose(SettingsManager.shared.livePreviewLanguage)
        }
    }

    /// Start listening for the global hotkey
    func startHotkeyListening() {
        AppLogger.log("startHotkeyListening() called", category: "hotkey")
        // Dispatch to main thread to ensure setupBindings() and setupHotkey()
        // have finished setting callbacks before start() runs
        DispatchQueue.main.async { [weak self] in
            self?.hotkeyManager.start()
        }
    }

    // MARK: - Computed Properties

    /// Icon to show in the menu bar
    var menuBarIcon: String {
        status.menuBarIcon(isSpeechModelLoading: isSpeechModelLoading)
    }

    // MARK: - Private Methods

    private func speechModelChanged(_ readiness: SpeechModelReadiness, apple: AppleLanguageState) {
        if isSpeechModelReady != readiness.isReady { isSpeechModelReady = readiness.isReady }
        if isSpeechModelLoading != readiness.isLoading { isSpeechModelLoading = readiness.isLoading }
        lastActivity = Date()   // Don't restart for an update while a model is on its way

        guard isTryingAgain else { return }
        let result = TryAgainResult(readiness, apple: apple)
        guard result != .stillWorking else { return }
        isTryingAgain = false
        if result == .failed && !isBusy {
            let error: SpeechUnavailableError = speechModel == .apple ? .apple : .whisperAndApple
            handleTranscriptionResult(.error(
                message: UserFacingError.message(for: error), action: UserFacingError.action(for: error)))
        }
    }

    private func appleSpeechBecameReady() {
        guard !Config.isRunningTests else { return }
        if waitingForApple {
            MainActor.assumeIsolated { useSpeechModel(SpeechModelChoice.appleID) }
        }
        if speechModel == .apple {
            // Keep it loaded, so words come sooner
            let language = SettingsManager.shared.livePreviewLanguage
            Task { await LivePreviewPreparer.shared.warmUp(languageIdentifier: language) }
        }
    }

    /// Set up Combine bindings to observe child components
    private func setupBindings() {
        // Observe the speech models. Their publishers are main-actor isolated, so they're
        // subscribed to on the main actor. We schedule this after init completes.
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let whisper = WhisperKitManager.shared
            let languages = LivePreviewLanguages.shared
            Publishers.CombineLatest4(whisper.$isLoaded, whisper.$isLoading, languages.$state, self.$speechModel)
                .map { (SpeechModelReadiness(choice: $3, whisperLoaded: $0, whisperLoading: $1, apple: $2), $2) }
                .removeDuplicates(by: ==)
                .sink { [weak self] in self?.speechModelChanged($0, apple: $1) }
                .store(in: &self.cancellables)

            languages.$state
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    switch state {
                    case .ready: self?.appleSpeechBecameReady()
                    case .failed, .unsupported: self?.waitingForApple = false
                    case .checking, .needsDownload, .downloading: break
                    }
                }
                .store(in: &self.cancellables)
        }

        // Observe transcription coordinator - recording state
        transcriptionCoordinator.$isRecording
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRecording in
                guard let self = self else { return }
                // Ignore stale values: a start failure flips true then false in one turn, and a late "true" would wipe the error
                guard isRecording == self.transcriptionCoordinator.isRecording else { return }
                if isRecording {
                    self.status = .recording
                    self.recorder.show(.listening)
                }
            }
            .store(in: &cancellables)

        // Observe transcription coordinator - transcribing state
        transcriptionCoordinator.$isTranscribing
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isTranscribing in
                guard let self = self, isTranscribing else { return }
                self.status = .transcribing
                self.recorder.show(.transcribing)
            }
            .store(in: &cancellables)

        // Handle transcription completion
        transcriptionCoordinator.onTranscriptionComplete = { [weak self] result in
            self?.handleTranscriptionResult(result)
        }

        // The microphone hears the user: show the red dot
        transcriptionCoordinator.onListening = { [weak self] in
            self?.recorder.microphoneHears()
        }

        // Forward audio levels to the recorder's bars
        transcriptionCoordinator.onAudioLevelUpdate = { [weak self] level in
            self?.recorder.audioLevelMonitor.addLevel(level)
        }

        // Forward live words to the recorder's preview
        transcriptionCoordinator.onLiveTranscript = { [weak self] transcript in
            self?.recorder.showLiveTranscript(transcript)
        }

        // Load Apple's recognizer at launch and whenever the preview language changes,
        // so the first live words of a dictation come sooner
        SettingsManager.shared.$livePreviewEnabled
            .combineLatest(SettingsManager.shared.$livePreviewLanguage)
            .sink { enabled, language in
                guard enabled else { return }
                Task { await LivePreviewPreparer.shared.warmUp(languageIdentifier: language) }
            }
            .store(in: &cancellables)

        // Recorder clicks and buttons
        recorder.onCommand = { [weak self] command in
            self?.perform(command)
        }
        recorder.onCopy = { [weak self] text in
            self?.copyToClipboard(text)
        }
        recorder.onErrorAction = { [weak self] action in
            self?.recorder.hide()
            switch action {
            case .openMicrophoneSettings:
                SystemSettingsLink.open(SystemSettingsLink.microphone)
            case .reloadSpeechModel:
                self?.status = .ready
                MainActor.assumeIsolated { self?.tryAgain() }
            }
        }
    }

    /// Handle transcription completion results
    private func handleTranscriptionResult(_ result: TranscriptionResult) {
        switch result {
        case .success(let text, var didPaste):
            transcribedText = text
            status = .ready

            // Onboarding's practice box counts as a paste target
            if let practiceHandler, !didPaste, !text.isEmpty {
                practiceHandler(text)
                didPaste = true
            }

            recorder.show(RecorderRules.afterTranscription(text: text, didPaste: didPaste))

        case .cancelled:
            status = .ready
            recorder.hide()

        case .error(let message, let action):
            errorMessage = message
            status = .error
            // Explain what went wrong; Esc, ✕ or the timer closes it
            recorder.show(.error(message: message, action: action))
        }
    }

    /// Set up the global hotkey callback
    private func setupHotkey() {
        // Handle main hotkey (Option+Space by default)
        // Now works as a toggle: press to start, press again to stop and transcribe
        hotkeyManager.onHotkeyPressed = { [weak self] in
            guard let self = self else { return }
            AppLogger.log("Hotkey pressed! Current status: \(self.status.rawValue)", category: "hotkey")

            switch self.status.hotkeyAction {
            case .stop: self.transcriptionCoordinator.stopRecording()
            case .start: self.startTranscription(autoPaste: true)
            case .ignore: AppLogger.log("Hotkey ignored - status is \(self.status.rawValue)", category: "hotkey")
            }
        }

        // Esc cancels a recording or closes a result or error.
        // Returns true to consume the key; false lets it reach the user's app.
        hotkeyManager.onEscapePressed = { [weak self] in
            guard let self = self else { return false }
            let command = RecorderRules.escape(in: self.recorder.phase)
            guard command != .none else { return false }
            // This runs inside the event tap, so only the decision is made here;
            // the actual work (stopping audio, pasting, hiding) runs right after.
            DispatchQueue.main.async { [weak self] in
                self?.perform(command)
            }
            return true
        }
    }

    // MARK: - Recorder Commands

    private func perform(_ command: RecorderCommand) {
        switch command {
        case .none: break
        case .stopRecording: stopRecording()
        case .cancelRecording: cancelRecording()
        case .dismiss: recorder.hide()
        }
    }

    /// Cancel recording without transcribing (called when user presses Escape)
    func cancelRecording() {
        transcriptionCoordinator.cancel()
        status = .ready
        recorder.hide()
    }

    private func copyToClipboard(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        transcribedText = text
        recorder.hide()
    }
}
