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
    case loadingModels = "Loading AI models..."
    case ready = "Ready"
    case recording = "Listening..."
    case transcribing = "Transcribing..."
    case error = "Error"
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

    /// Whether WhisperKit model is loaded and ready
    @Published var isWhisperReady: Bool = false

    /// Whether WhisperKit model is currently loading
    @Published var isWhisperLoading: Bool = false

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
        loadWhisperModel()
    }

    deinit {
        hotkeyManager.stop()
    }

    // MARK: - Public Methods

    /// Start recording and transcription
    /// When autoPaste is true (and settings allow), text is pasted where cursor is
    func startTranscription(autoPaste: Bool = false) {
        guard status == .ready || status == .error else { return }
        errorMessage = nil
        transcriptionCoordinator.startTranscription(autoPaste: autoPaste)
    }

    /// Stop recording and begin transcription (called from UI button)
    func stopRecording() {
        transcriptionCoordinator.stopRecording()
    }

    /// Load the WhisperKit model at startup
    func loadWhisperModel() {
        let modelName = SettingsManager.shared.selectedWhisperKitModel
        Task { await WhisperKitManager.shared.loadModel(modelName) }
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
        switch status {
        case .loadingModels: return "arrow.down.circle"
        case .ready: return "waveform"
        case .recording: return "waveform.circle.fill"
        case .transcribing: return "text.bubble"
        case .error: return "exclamationmark.triangle"
        }
    }

    // MARK: - Private Methods

    /// Set up Combine bindings to observe child components
    private func setupBindings() {
        // Observe WhisperKitManager — model loading state.
        // WhisperKitManager is @MainActor isolated, so its publishers must be
        // subscribed on the main actor. We schedule this after init completes.
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            WhisperKitManager.shared.$isLoaded
                .sink { [weak self] loaded in
                    self?.isWhisperReady = loaded
                    if loaded && self?.status == .loadingModels {
                        self?.status = .ready
                    }
                }
                .store(in: &self.cancellables)

            WhisperKitManager.shared.$isLoading
                .sink { [weak self] loading in
                    self?.isWhisperLoading = loading
                    if loading { self?.status = .loadingModels }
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
            SystemSettingsLink.open(action.settingsURL)
            self?.recorder.hide()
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

            if self.status == .recording {
                // Already recording - stop and transcribe
                self.transcriptionCoordinator.stopRecording()
            } else if self.status == .ready || self.status == .error {
                // Not recording - start transcription
                self.startTranscription(autoPaste: true)
            } else {
                AppLogger.log("Hotkey ignored - status is \(self.status.rawValue)", category: "hotkey")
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
