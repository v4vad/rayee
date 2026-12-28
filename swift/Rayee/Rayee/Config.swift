//
//  Config.swift
//  Rayee
//
//  Centralized configuration values for the app.
//  All "magic numbers" (timeouts, sizes, thresholds) live here.
//  This makes it easy to find and change settings in one place.
//

import Foundation

/// Central configuration for Rayee
/// Group related settings together for easy discovery
enum Config {

    /// True when Rayee was started by Xcode to run the unit tests, not by the user
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    // MARK: - Model Storage

    /// Where speech models are downloaded to; `SpeechModelFiles` has the folders inside.
    /// Kept under ~/.rayee (NOT ~/Documents) so models never sync to
    /// iCloud and waste the user's iCloud storage.
    static let modelsRoot: URL = {
        if isRunningTests {
            // Unit tests must never read or change the user's models
            return FileManager.default.temporaryDirectory.appendingPathComponent("rayee-tests-models")
        }
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".rayee")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()

    // MARK: - Speech model in memory

    /// How long without a dictation before the speech model leaves memory (seconds)
    static let speechModelRestAfter: TimeInterval = 15 * 60

    /// Longest wait for a speech model that is still loading when recording stops; then Apple's text is used (seconds).
    /// macOS usually loads one in well under a second, but sometimes needs 10 to 30.
    static let speechModelWait: TimeInterval = 1.0

    // MARK: - Audio Recording

    /// Audio sample rate for recording (Hz) - the speech models expect 16kHz
    static let audioSampleRate: Double = 16000.0

    /// Audio level below this is considered silence
    static let silenceThreshold: Float = 0.01

    /// Minimum threshold floor for adaptive VAD (prevents near-zero threshold in dead-silent rooms)
    static let minSilenceThreshold: Float = 0.005

    /// Highest threshold adaptive VAD may choose. Stops speech during calibration from
    /// pushing the threshold above normal speaking level.
    static let maxAdaptiveSilenceThreshold: Float = 0.03

    /// Audio kept from just before speech is detected, so soft first words aren't lost (seconds)
    static let preRollDuration: TimeInterval = 2.0

    /// Longest wait for the first audio once the microphone has started (seconds)
    static let firstAudioLimit: TimeInterval = 2.0

    /// Longest wait for macOS to start the microphone at all (seconds). A Bluetooth headset can need a while.
    static let microphoneStartLimit: TimeInterval = 8.0

    /// If a microphone made ready in advance gives no audio for this long, a new one is set up (seconds)
    static let preparedMicrophoneLimit: TimeInterval = 0.7

    /// macOS can stop a microphone by itself (a headset switching to call mode). It's opened again
    /// at most this often within this many seconds.
    static let microphoneRestartLimit = 3
    static let microphoneRestartWindow: TimeInterval = 10

    /// Wait before trying again when no microphone could be opened after macOS stopped one
    static let microphoneRetryDelay: TimeInterval = 0.3

    /// Completely blank audio holds back the start sound and the red dot for at most this long (seconds)
    static let blankAudioLimit: TimeInterval = 1.0

    /// How long after the start sound is played the microphone may still pick it up (seconds)
    static let startSoundWindow: TimeInterval = 0.6

    /// The most sound in that time that is put down to the start sound: two 0.1 s chunks (seconds)
    static let startSoundAllowance: TimeInterval = 0.25

    /// Maximum recording duration before auto-stop (seconds), when the timeout switch is on
    static let maxRecordingDuration: TimeInterval = 300.0

    /// Default timeout before stopping (seconds) - user can override in settings
    static let defaultSilenceDuration: TimeInterval = 30.0

    /// Minimum silence duration for the settings slider (seconds)
    static let minSilenceDuration: TimeInterval = 5.0

    /// Maximum silence duration for the settings slider (seconds)
    static let maxSilenceDuration: TimeInterval = 60.0

    // MARK: - Apple's recognizer

    /// Longest wait for Apple's recognizer to settle the last words after recording stops (seconds)
    static let appleFinishTimeout: TimeInterval = 10.0

    /// Longest wait for Apple's recognizer to work through a finished recording (seconds)
    static let appleRecordingTimeout: TimeInterval = 60.0

    // MARK: - Recorder

    /// Number of bars in the recorder's level meter
    static let waveformBarCount = 24

    // MARK: - Pasting

    /// Longest wait for the app in front to say whether it takes text (seconds)
    static let pasteTargetTimeout: TimeInterval = 0.3

    // MARK: - UI Delays

    /// How long after pasting before the user's own clipboard is put back (seconds).
    /// Gives the target app time to read the pasted text first.
    static let clipboardRestoreDelay: TimeInterval = 1.0

    /// Delay before backup hotkey start attempt from AppDelegate (seconds)
    static let hotkeyBackupStartDelay: TimeInterval = 2.0

    /// How often to poll for accessibility permission when not yet granted (seconds)
    static let hotkeyPermissionPollInterval: TimeInterval = 3.0
}
