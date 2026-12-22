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
        case .parakeetUltra: return "Fast and accurate in English and 24 other European languages"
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

    /// The plain name shown in Settings
    static func name(for id: String) -> String {
        FluidAudioModel(rawValue: id)?.name ?? "Whisper \(WhisperModelCatalog.shortName(for: id))"
    }

    static func description(for id: String) -> String {
        let text = FluidAudioModel(rawValue: id)?.description ?? WhisperModelCatalog.description(for: id)
        return id == recommended ? "Recommended — \(text.prefix(1).lowercased() + text.dropFirst())" : text
    }

    /// Download size in MB
    static func sizeMB(for id: String) -> Int {
        FluidAudioModel(rawValue: id)?.sizeMB ?? WhisperModelCatalog.estimatedSizeMB(for: id)
    }

    /// The models Settings shows first: the recommended one, Whisper's best for this Mac, a smaller and
    /// a smallest one, and whichever is in use. The rest sit behind "All models".
    static func featured(bestWhisper: String, selected: String, available: [String]) -> [String] {
        var seen = Set<String>()
        return [recommended, bestWhisper, WhisperModelCatalog.legacyDefault, "openai_whisper-base", selected]
            .filter { available.contains($0) && seen.insert($0).inserted }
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

    static func shortName(for name: String) -> String {
        name.replacingOccurrences(of: "openai_whisper-", with: "")
            .replacingOccurrences(of: "distil-whisper_distil-", with: "distil-")
    }

    /// Download size in MB. Compressed models carry their size in the name, e.g. "..._632MB".
    static func estimatedSizeMB(for name: String) -> Int {
        if let range = name.range(of: #"_(\d+)MB$"#, options: .regularExpression) {
            let digits = name[range].dropFirst().dropLast(2)
            if let size = Int(digits) { return size }
        }
        if name.contains("distil-large") { return 756 }
        if name.contains("distil-medium") { return 394 }
        if name.contains("distil-small") { return 166 }
        if name.contains("large") { return 1600 }
        if name.contains("medium") { return 793 }
        if name.contains("small") { return 244 }
        if name.contains("base") { return 145 }
        if name.contains("tiny") { return 75 }
        return 244
    }

    /// One-line description for the Models tab.
    static func description(for name: String) -> String {
        if name.contains("distil-large") { return "Distilled large, English only" }
        if name.contains("distil-medium") { return "Distilled medium, English only" }
        if name.contains("distil-small") { return "Distilled small, English only" }
        if name.contains("turbo") { return "Fast large model, great accuracy" }
        if name.contains("large-v3") { return "Highest accuracy, slowest" }
        if name.contains("large-v2") { return "High accuracy, large size" }
        if name.contains("medium") { return "Good accuracy, moderate speed" }
        if name.contains("small") { return "Balanced speed and accuracy" }
        if name.contains("base") { return "Fast with reasonable accuracy" }
        if name.contains("tiny") { return "Fastest, lower accuracy" }
        return "WhisperKit model"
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
