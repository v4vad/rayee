import Foundation
import WhisperKit
import SwiftUI

struct WKModelInfo: Identifiable, Equatable {
    let id: String       // WhisperKit model name, e.g. "openai_whisper-small"
    var status: WKModelStatus
    var sizeMB: Int

    var displayName: String {
        id.replacingOccurrences(of: "openai_whisper-", with: "")
          .replacingOccurrences(of: "distil-whisper_distil-", with: "distil-")
    }

    var formattedSize: String {
        sizeMB >= 1000
            ? String(format: "%.1f GB", Double(sizeMB) / 1000.0)
            : "\(sizeMB) MB"
    }

    var locationText: String { status == .ready ? "On this Mac" : "Needs downloading" }
}

enum WKModelStatus: Equatable {
    case notDownloaded
    case downloading(fractionCompleted: Double)
    case ready
    case error(String)
}

/// Which speech model to recommend, plus size and description estimates for the Models tab.
/// Pure logic with no downloads, so it can be unit-tested.
enum WhisperModelCatalog {
    /// Large v3 turbo (September 2024 weights), compressed: close to large-v3 accuracy at a fraction of the size.
    /// Preferred where the Mac supports it (M2 and later).
    static let preferred = "openai_whisper-large-v3-v20240930_turbo_632MB"

    /// The preferred turbo model if this Mac supports it, otherwise WhisperKit's default for this Mac.
    static func recommendedModel(supported: [String], deviceDefault: String) -> String {
        supported.contains(preferred) ? preferred : deviceDefault
    }

    /// The model to recommend on this Mac.
    static var recommended: String {
        let support = WhisperKit.recommendedModels()
        return recommendedModel(supported: support.supported, deviceDefault: support.default)
    }

    /// The default before v0.9. Existing installs that never picked a model keep it.
    static let legacyDefault = "openai_whisper-small"

    /// The models Settings shows first: the recommended one, a smaller and a smallest choice,
    /// and whichever is in use. The rest sit behind "Show all models".
    static func featured(recommended: String, selected: String, available: [String]) -> [String] {
        var seen = Set<String>()
        return [recommended, legacyDefault, "openai_whisper-base", selected]
            .filter { available.contains($0) && seen.insert($0).inserted }
    }

    /// Saves a speech model choice once, for installs that don't have one yet.
    /// Rayee used to save the choice only when the user picked a model, so an existing user
    /// with nothing saved would otherwise be moved to the new default and a large download.
    static func pinDefaultIfNeeded(in defaults: UserDefaults, isExistingInstall: Bool) {
        guard defaults.string(forKey: SettingsKey.selectedWhisperKitModel) == nil,
              defaults.string(forKey: SettingsKey.selectedModel) == nil else { return }
        defaults.set(isExistingInstall ? legacyDefault : recommended, forKey: SettingsKey.selectedWhisperKitModel)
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
        if name == recommended { return "Recommended — fast large model, great accuracy" }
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

/// Which models Settings lists, and what each row says. Pure logic, so it can be unit-tested.
enum WhisperModelList {
    /// What Argmax offers for this Mac, plus anything else already downloaded.
    static func names(offered: [String], onThisMac: Set<String>) -> [String] {
        offered + onThisMac.subtracting(offered).sorted()
    }

    /// A download under way, or one that failed, keeps saying so when the list is refreshed.
    static func status(previous: WKModelStatus?, isOnThisMac: Bool) -> WKModelStatus {
        if case .downloading = previous { return previous! }
        if isOnThisMac { return .ready }
        if case .error = previous { return previous! }
        return .notDownloaded
    }
}

@MainActor
class WhisperKitModelManager: ObservableObject {
    static let shared = WhisperKitModelManager()

    @Published var models: [WKModelInfo] = []
    @Published var selectedModelName: String = WhisperModelCatalog.recommended
    @Published var errorMessage: String?

    private let files = SpeechModelFiles(base: Config.whisperKitDownloadBase)
    private var downloads: [String: Task<Void, Error>] = [:]
    /// Hugging Face's list, asked for once per launch
    private var latestOffered: [String]?

    private init() {
        selectedModelName = SettingsManager.shared.selectedWhisperKitModel
    }

    // MARK: - Model Listing

    /// Shows the models WhisperKit knows and the ones on this Mac at once, then asks Hugging Face
    /// for the latest list. Offline, the first list simply stays.
    func refreshModels() async {
        showModels(offered: latestOffered
                   ?? ModelUtilities.formatModelFiles(WhisperKit.recommendedModels().supported))
        if latestOffered == nil {
            latestOffered = try? await WhisperKit.fetchAvailableModels(downloadBase: files.base)
        }
        if let latestOffered { showModels(offered: latestOffered) }
    }

    private func showModels(offered: [String]) {
        let onThisMac = files.completeModels()
        models = WhisperModelList.names(offered: offered, onThisMac: onThisMac).map { name in
            let previous = models.first { $0.id == name }?.status
            return WKModelInfo(
                id: name,
                status: downloads[name] != nil && previous == nil
                    ? .downloading(fractionCompleted: 0)
                    : WhisperModelList.status(previous: previous, isOnThisMac: onThisMac.contains(name)),
                sizeMB: WhisperModelCatalog.estimatedSizeMB(for: name)
            )
        }
    }

    // MARK: - Download

    /// Settings' download button.
    func downloadModel(_ name: String) {
        Task { try? await download(name, repairing: false) }
    }

    /// Downloads whatever this model is missing: the model, its tokenizer, or both. When repairing, checks
    /// every file and downloads damaged ones again. Asking twice for one model shares a single download;
    /// cancelling the caller's task stops it (what's already here is kept, and used next time).
    func download(_ name: String, repairing: Bool) async throws {
        let task = downloads[name] ?? startDownload(name, repairing: repairing)
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func startDownload(_ name: String, repairing: Bool) -> Task<Void, Error> {
        updateStatus(name, .downloading(fractionCompleted: 0))
        let files = files
        let task = Task {
            defer { downloads.removeValue(forKey: name) }
            do {
                try await Self.fetch(name, into: files, repairing: repairing) { [weak self] fraction in
                    Task { @MainActor in self?.showProgress(name, fraction) }
                }
                guard files.isComplete(name) else { throw SpeechModelError.downloadIncomplete }
                updateStatus(name, .ready)
            } catch {
                updateStatus(name, Task.isCancelled ? .notDownloaded : .error(error.localizedDescription))
                throw error
            }
        }
        downloads[name] = task
        return task
    }

    /// The download itself, outside the main actor. The small tokenizer comes first, so progress is the model's.
    nonisolated static func fetch(
        _ name: String, into files: SpeechModelFiles, repairing: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if repairing { files.forgetDamagedFiles(of: name) }
        if repairing || !files.isTokenizerComplete(for: name) {
            _ = try await HubApiWrapper(downloadBase: files.base).snapshot(
                from: HubApiWrapper.Repo(id: SpeechModelFiles.tokenizerRepo(for: name)),
                matching: SpeechModelFiles.tokenizerDownloadFiles)
        }
        if repairing || !files.isModelComplete(name) {
            _ = try await WhisperKit.download(variant: name, downloadBase: files.base) {
                progress($0.fractionCompleted)
            }
        }
    }

    private func showProgress(_ name: String, _ fraction: Double) {
        // Progress can arrive after the download ended; that must not bring the bar back
        guard downloads[name] != nil else { return }
        // Only publish when the whole-number percent moves, to avoid needless redraws
        if let current = models.first(where: { $0.id == name }),
           case .downloading(let old) = current.status,
           !Self.progressChanged(from: old, to: fraction) {
            return
        }
        updateStatus(name, .downloading(fractionCompleted: fraction))
    }

    /// Whether a new download fraction is worth publishing: the first value, a new whole-number
    /// percent, or reaching 100%.
    nonisolated static func progressChanged(from old: Double?, to new: Double) -> Bool {
        guard let old else { return true }
        if new >= 1 { return old < 1 }
        return Int((new * 100).rounded(.down)) != Int((old * 100).rounded(.down))
    }

    // MARK: - Selection

    func selectModel(_ name: String) {
        selectedModelName = name
        UserDefaults.standard.set(name, forKey: "selectedWhisperKitModel")
    }

    // MARK: - Delete

    func deleteModel(_ name: String) {
        let modelFolder = files.modelFolder(name)

        do {
            if FileManager.default.fileExists(atPath: modelFolder.path) {
                try FileManager.default.removeItem(at: modelFolder)
            }
            updateStatus(name, .notDownloaded)
            if selectedModelName == name {
                selectModel(WhisperModelCatalog.recommended)
            }
        } catch {
            errorMessage = "Failed to delete model: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func updateStatus(_ name: String, _ status: WKModelStatus) {
        if let i = models.firstIndex(where: { $0.id == name }) {
            models[i].status = status
        }
    }
}
