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
    /// A model Rayee downloads and runs itself: Parakeet, or a Whisper model such as "openai_whisper-small"
    case downloaded(String)

    static let appleID = "apple"

    init(id: String) {
        self = id == Self.appleID ? .apple : .downloaded(id)
    }

    var id: String {
        switch self {
        case .apple: return Self.appleID
        case .downloaded(let id): return id
        }
    }

    /// How History names the model that wrote a dictation
    static func historyName(_ id: String) -> String {
        id == appleID ? "Apple" : SpeechModelCatalog.name(for: id)
    }
}

/// A model the user picked before it was on this Mac. The one in use stays until the new one is here,
/// and for good if its download fails or is cancelled.
struct PendingModelSwitch {
    private(set) var choice: SpeechModelChoice?
    private var pick = 0

    /// The latest pick wins. Returns its number, to give up on this pick only.
    @discardableResult
    mutating func wait(for choice: SpeechModelChoice) -> Int {
        self.choice = choice
        pick += 1
        return pick
    }

    /// Another model was picked that can be used right away
    mutating func clear() { choice = nil }

    /// A download failed or was cancelled. An older one ending doesn't undo a newer pick,
    /// not even of the same model (cancelled, then picked again).
    mutating func giveUp(on ended: SpeechModelChoice, pick endedPick: Int? = nil) {
        if choice == ended, endedPick == nil || endedPick == pick { choice = nil }
    }

    /// Whether to switch to this model, now that it's on this Mac. Never in the middle of a dictation:
    /// the model in use still has to write that one.
    func isReadyToSwitch(to arrived: SpeechModelChoice, during status: AppStatus) -> Bool {
        choice == arrived && status != .recording && status != .transcribing
    }
}

/// Where the downloaded speech model in use stands.
enum SpeechModelPhase: Equatable {
    /// None is wanted: Apple's is the chosen model, or Rayee has only just started
    case none
    /// Being downloaded or loaded
    case loading
    case loaded
    /// Let go after a quiet spell, to free memory. The next recording brings it back, so nothing is wrong
    case resting
    /// On its way back from resting
    case waking
    case failed(String)
}

/// When a speech model that isn't being used leaves memory.
enum SpeechModelRest {
    /// Seconds until the model may go; 0 means now.
    static func timeLeft(lastUse: Date, now: Date, limit: TimeInterval) -> TimeInterval {
        // Never more than the limit, even if the Mac's clock was set back
        min(limit, max(0, limit - now.timeIntervalSince(lastUse)))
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

    init(choice: SpeechModelChoice, model: SpeechModelPhase, apple: AppleLanguageState) {
        switch choice {
        case .downloaded:
            // Resting is Rayee's own doing and mends itself, so it counts as ready
            self.init(isReady: [.loaded, .resting, .waking].contains(model), isLoading: model == .loading)
        case .apple:
            self.init(isReady: apple == .ready, isLoading: apple == .checking || apple.downloadProgress != nil)
        }
    }
}

/// How the recorder's Try Again is going.
enum TryAgainResult: Equatable {
    case stillWorking, worked, failed

    /// It worked if anything can write the next dictation: the chosen model, or Apple's in its place.
    init(_ chosen: SpeechModelReadiness, apple: AppleLanguageState) {
        if chosen.isReady || apple == .ready {
            self = .worked
        } else if chosen.isLoading || apple == .checking || apple.downloadProgress != nil {
            self = .stillWorking
        } else {
            self = .failed
        }
    }
}

/// What Apple's recognizer is being used for, which decides how it's set up.
enum AppleSpeechUse: Equatable {
    /// Draft words while a downloaded model writes the text: as fast as possible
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

/// Nothing could turn the recording into text.
enum SpeechUnavailableError: Error, Equatable {
    /// Apple's is the chosen model and couldn't run, most likely because its language isn't on this Mac
    case apple
    /// The chosen model couldn't run, and neither could Apple's in its place
    case modelAndApple
}

/// Turns one finished recording into text. The models are passed in, so the choice between them can be tested.
struct DictationTranscription {
    var choice: SpeechModelChoice
    /// Waits at most this many seconds for the chosen model to be in memory, and says whether it is
    var modelIsLoaded: (_ within: TimeInterval) async -> Bool
    /// Runs the chosen model over the recording
    var model: () async throws -> SpeechText
    /// Finishes the recognizer that listened during the recording, if there was one
    var appleLive: (() async -> AppleSpeechResult)?
    /// Runs Apple's recognizer over the whole recording
    var appleRecorded: () async throws -> String

    /// The chosen model's text if it's loaded and works, even if it's empty (nothing was said).
    /// Otherwise Apple's, so a model that is missing, still loading or broken never costs the user
    /// their words, and never makes them wait long.
    func run() async throws -> SpeechText {
        if case .downloaded(let name) = choice {
            if await modelIsLoaded(Config.speechModelWait) {
                do {
                    return try await model()
                } catch {
                    AppLogger.log("\(name) couldn't write this dictation, using Apple: \(error)", category: "transcription")
                }
            } else {
                AppLogger.log("\(name) isn't loaded, using Apple", category: "transcription")
            }
        }
        do {
            return SpeechText(text: try await appleText(), model: SpeechModelChoice.appleID)
        } catch {
            throw choice == .apple ? SpeechUnavailableError.apple : .modelAndApple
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
