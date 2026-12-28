//
//  SpeechModelCatalog.swift
//  Rayee
//
//  The speech models Rayee can download, which one it recommends, and what Settings says about each.
//  Pure logic with no downloads, so it can be unit-tested.
//

import Foundation
import WhisperKit

/// Speech models run by the FluidAudio library. To add another one, add a case here;
/// the compiler then points to what else it needs, here and in FluidAudioSpeechModel.
/// The raw value is saved as the user's choice and in History, so never change one.
enum FluidAudioModel: String, CaseIterable {
    case parakeetUltra = "parakeet-ultra"

    var name: String {
        switch self {
        case .parakeetUltra: return "Parakeet"
        }
    }

    var description: String {
        switch self {
        case .parakeetUltra: return "Fast, and among the most accurate in our tests. Knows English and 24 other European languages, but not Telugu."
        }
    }

    var sizeMB: Int {
        switch self {
        case .parakeetUltra: return 632
        }
    }

    /// Everything the model can't load without
    var requiredFiles: [String] {
        switch self {
        case .parakeetUltra:
            return ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"].flatMap { part in
                ["analytics/coremldata.bin", "coremldata.bin", "model.mil", "weights/weight.bin"]
                    .map { "\(part).mlmodelc/\($0)" }
            } + ["parakeet_vocab.json"]
        }
    }
}

/// All downloadable speech models, whichever library runs them. IDs that aren't FluidAudio's are Whisper's.
enum SpeechModelCatalog {
    /// Nearly as accurate as the best model tested, much more accurate than Whisper small on Indian English,
    /// and fast. The reasons are in docs/how-it-works.md.
    static let recommended = FluidAudioModel.parakeetUltra.rawValue

    /// The plain name shown in Settings and History
    static func name(for id: String) -> String {
        FluidAudioModel(rawValue: id)?.name ?? WhisperModelCatalog.name(for: id)
    }

    /// Why to pick it, in a sentence or two. What it says about accuracy comes from our own small test
    /// (Indian-accented English, December 2026); see docs/how-it-works.md.
    static func description(for id: String) -> String {
        FluidAudioModel(rawValue: id)?.description ?? WhisperModelCatalog.description(for: id)
    }

    static let appleDescription =
        "Built into macOS, so it uses the least memory. A bit less accurate than Parakeet in our tests."

    /// Only Whisper models can be told about the words in the Dictionary
    static func usesDictionary(_ choice: SpeechModelChoice) -> Bool {
        guard case .downloaded(let id) = choice else { return false }
        return FluidAudioModel(rawValue: id) == nil
    }

    /// Download size in MB
    static func sizeMB(for id: String) -> Int {
        FluidAudioModel(rawValue: id)?.sizeMB ?? WhisperModelCatalog.estimatedSizeMB(for: id)
    }

    /// The few models Settings shows, best choice first. The rest sit behind "All models".
    static func shortList(bestWhisper: String) -> [SpeechModelChoice] {
        [.downloaded(recommended), .apple, .downloaded(WhisperModelCatalog.legacyDefault), .downloaded(bestWhisper)]
    }

    /// Saves a speech model choice once, for installs that don't have one yet.
    /// Rayee used to save the choice only when the user picked a model, so an existing user
    /// with nothing saved would otherwise be moved to the new default and a large download.
    static func pinDefaultIfNeeded(in defaults: UserDefaults, isExistingInstall: Bool) {
        guard defaults.string(forKey: SettingsKey.selectedSpeechModel) == nil,
              defaults.string(forKey: SettingsKey.selectedModel) == nil else { return }
        defaults.set(isExistingInstall ? WhisperModelCatalog.legacyDefault : recommended,
                     forKey: SettingsKey.selectedSpeechModel)
    }
}

/// The Whisper models, run by WhisperKit.
enum WhisperModelCatalog {
    /// Large v3 turbo (September 2024 weights), compressed: close to large-v3 accuracy at a fraction of the size.
    /// Preferred where the Mac supports it (M2 and later).
    static let preferred = "openai_whisper-large-v3-v20240930_turbo_632MB"

    /// The preferred turbo model if this Mac supports it, otherwise WhisperKit's default for this Mac.
    static func bestModel(supported: [String], deviceDefault: String) -> String {
        supported.contains(preferred) ? preferred : deviceDefault
    }

    /// The best Whisper model for this Mac.
    static var best: String {
        let support = WhisperKit.recommendedModels()
        return bestModel(supported: support.supported, deviceDefault: support.default)
    }

    /// The default before v0.9. Existing installs that never picked a model keep it.
    static let legacyDefault = "openai_whisper-small"

    /// A plain name, such as "Whisper Small" or "Whisper Large (turbo)". Also reads the names old versions of
    /// Rayee saved in History, such as "small". A name it doesn't know stays as it is.
    static func name(for id: String) -> String {
        guard let size = ["large", "medium", "small", "base", "tiny"].first(where: id.contains) else { return id }
        var name = (id.contains("distil") ? "Distil-Whisper " : "Whisper ") + size.capitalized
        // OpenAI's own turbo model goes by its date
        if id.contains("v20240930") { return name + " (turbo)" }
        if let version = ["v2", "v3"].first(where: id.contains) { name += " \(version)" }
        if id.contains("turbo") { name += " (turbo)" }
        if id.contains(".en") { name += " (English)" }
        return name
    }

    /// Hugging Face's sizes in MB for models whose name doesn't say, checked in December 2026
    private static let sizes = [
        "openai_whisper-tiny": 77, "openai_whisper-tiny.en": 153, "openai_whisper-base": 147,
        "openai_whisper-small": 486, "openai_whisper-medium": 1530,
        "openai_whisper-large-v3-v20240930": 1620, "openai_whisper-large-v3-v20240930_turbo": 1638,
        "distil-whisper_distil-large-v3": 1515, "distil-whisper_distil-large-v3_turbo": 1527,
    ]

    /// Download size in MB. Compressed models carry theirs in the name, e.g. "..._632MB".
    static func estimatedSizeMB(for name: String) -> Int {
        if let range = name.range(of: #"_(\d+)MB$"#, options: .regularExpression),
           let size = Int(name[range].dropFirst().dropLast(2)) { return size }
        if let size = sizes[name] { return size }
        if name.contains("distil-large") { return 1515 }
        if name.contains("distil-medium") { return 790 }
        if name.contains("distil-small") { return 330 }
        if name.contains("large") { return 3100 }
        if name.contains("medium") { return 1530 }
        if name.contains("base") { return 147 }
        if name.contains("tiny") { return 77 }
        return 486
    }

    /// Why to pick it, for Settings
    static func description(for name: String) -> String {
        if name.contains("distil") { return "A smaller, faster cut of Whisper. English only." }
        if name.contains("v20240930") {
            return "More accurate than Whisper Small in our tests, but slower. Knows many languages, including Telugu."
        }
        if name.contains("large-v2") { return "An older large model. Slow." }
        if name.contains("large") { return "Bigger and slower than Whisper Large (turbo)." }
        let languages = name.contains(".en") ? "English only." : "Knows many languages, including Telugu."
        if name.contains("medium") { return "Between Whisper Small and Large in size. \(languages)" }
        if name.contains("small") {
            return name.contains(".en") ? "Whisper Small for English only."
                : "\(languages) Makes more mistakes than Whisper Large (turbo)."
        }
        if name.contains("base") { return "Small, but makes more mistakes than Whisper Small. \(languages)" }
        if name.contains("tiny") { return "The smallest. Expect more mistakes. \(languages)" }
        return "A Whisper model."
    }
}

/// Which models Settings lists, and what each row says.
enum SpeechModelList {
    /// The FluidAudio models, what Argmax offers for this Mac, plus anything else already downloaded.
    static func names(offeredWhisper: [String], onThisMac: Set<String>) -> [String] {
        let offered = FluidAudioModel.allCases.map(\.rawValue) + offeredWhisper
        return offered + onThisMac.subtracting(offered).sorted()
    }

    /// A download under way, or one that failed, keeps saying so when the list is refreshed.
    static func status(previous: SpeechModelStatus?, isOnThisMac: Bool) -> SpeechModelStatus {
        if case .downloading = previous { return previous! }
        if isOnThisMac { return .ready }
        if case .error = previous { return previous! }
        return .notDownloaded
    }
}
