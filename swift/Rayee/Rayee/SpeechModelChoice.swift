//
//  SpeechModelChoice.swift
//  Rayee
//
//  Which speech model the user picked, whether it's ready, and which one writes a dictation.
//  Pure logic, so it can be tested without any speech model.
//

import Foundation

/// The speech model picked in Settings. Saved, and written in History, by its ID.
enum SpeechModelChoice: Equatable {
    /// The recognizer built into macOS
    case apple
    /// A Whisper model, e.g. "openai_whisper-small"
    case whisper(String)

    static let appleID = "apple"

    init(id: String) {
        self = id == Self.appleID ? .apple : .whisper(id)
    }

    /// How History names the model that wrote a dictation
    static func historyName(_ id: String) -> String {
        id == appleID ? "Apple" : id
    }
}

/// Apple's speech files for the chosen language. macOS keeps and shares them between apps.
enum AppleLanguageState: Equatable {
    case checking
    case needsDownload
    /// 0 to 1. 0 also means Apple reports no progress yet.
    case downloading(Double)
    case ready
    case unsupported
    case failed(String)

    var downloadProgress: Double? {
        if case .downloading(let fraction) = self { return fraction }
        return nil
    }
}

/// Whether the chosen speech model can be used now, or is on its way.
struct SpeechModelReadiness: Equatable {
    var isReady: Bool
    var isLoading: Bool

    init(isReady: Bool, isLoading: Bool) {
        self.isReady = isReady
        self.isLoading = isLoading
    }

    init(choice: SpeechModelChoice, whisperLoaded: Bool, whisperLoading: Bool, apple: AppleLanguageState) {
        switch choice {
        case .whisper:
            self.init(isReady: whisperLoaded, isLoading: whisperLoading)
        case .apple:
            self.init(isReady: apple == .ready, isLoading: apple == .checking || apple.downloadProgress != nil)
        }
    }
}

/// What Apple's recognizer is being used for, which decides how it's set up.
enum AppleSpeechUse: Equatable {
    /// Draft words while Whisper writes the text: as fast as possible
    case preview
    /// Its text is what gets pasted: accuracy first
    case dictation(showsWords: Bool)
    /// A finished recording
    case recordedAudio

    /// What Apple's recognizer does while the user speaks, or nil if it isn't needed.
    static func whileRecording(_ choice: SpeechModelChoice, showsWords: Bool) -> AppleSpeechUse? {
        if choice == .apple { return .dictation(showsWords: showsWords) }
        return showsWords ? .preview : nil
    }

    var showsWords: Bool { self == .preview || self == .dictation(showsWords: true) }
}

/// What Apple's recognizer made of a recording.
enum AppleSpeechResult: Equatable, Sendable {
    /// It heard everything. Empty text means no words were spoken.
    case complete(String)
    /// It stopped early or couldn't start; whatever it had by then
    case partial(String)
}

enum SpeechUnavailableError: Error, Equatable {
    /// No speech model could work on the recording
    case noModel
}

/// Turns one finished recording into text. The models are passed in, so the choice between them can be tested.
struct DictationTranscription {
    var choice: SpeechModelChoice
    var whisper: () async throws -> SpeechText
    /// Finishes the recognizer that listened during the recording, if there was one
    var appleLive: (() async -> AppleSpeechResult)?
    /// Runs Apple's recognizer over the whole recording
    var appleRecorded: () async throws -> String

    func run() async throws -> SpeechText {
        switch choice {
        case .whisper: return try await whisper()
        case .apple: return SpeechText(text: try await appleText(), model: SpeechModelChoice.appleID)
        }
    }

    /// The words Apple already heard while the user spoke; only if that didn't work, the recording again.
    private func appleText() async throws -> String {
        var heardSoFar = ""
        if let appleLive {
            switch await appleLive() {
            case .complete(let text): return text
            case .partial(let text): heardSoFar = text
            }
        }
        do {
            return try await appleRecorded()
        } catch {
            if heardSoFar.isEmpty { throw error }
            return heardSoFar
        }
    }
}
