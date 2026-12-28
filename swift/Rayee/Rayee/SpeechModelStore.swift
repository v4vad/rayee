import Foundation
import WhisperKit
import SwiftUI

struct SpeechModelInfo: Identifiable, Equatable {
    let id: String       // "parakeet-ultra", or a WhisperKit model name such as "openai_whisper-small"
    var status: SpeechModelStatus
    var sizeMB: Int

    var displayName: String { SpeechModelCatalog.name(for: id) }

    var formattedSize: String {
        sizeMB >= 1000
            ? String(format: "%.1f GB", Double(sizeMB) / 1000.0)
            : "\(sizeMB) MB"
    }

    var locationText: String {
        switch status {
        case .ready: return "On this Mac"
        case .downloading: return "Downloading"
        case .notDownloaded, .error: return "Needs downloading"
        }
    }
}

enum SpeechModelStatus: Equatable {
    case notDownloaded
    case downloading(fractionCompleted: Double)
    case ready
    case error(String)
}

/// The speech models on this Mac and the ones that can be downloaded.
@MainActor
class SpeechModelStore: ObservableObject {
    static let shared = SpeechModelStore()

    @Published var models: [SpeechModelInfo] = []
    @Published var selectedModelName: String
    @Published var errorMessage: String?
    /// 0 to 1 for each model being downloaded
    @Published private(set) var downloadProgress: [String: Double] = [:]

    private let files: SpeechModelFiles
    private let fetch: Fetch
    private var downloads: [String: Task<Void, Error>] = [:]
    /// Hugging Face's list, asked for once per launch
    private var latestOffered: [String]?

    typealias Fetch = (_ model: String, _ files: SpeechModelFiles, _ repairing: Bool,
                       _ progress: @escaping @Sendable (Double) -> Void) async throws -> Void

    init(files: SpeechModelFiles = SpeechModelFiles(root: Config.modelsRoot),
         fetch: @escaping Fetch = { try await SpeechModelLibrary.download($0, into: $1, repairing: $2, progress: $3) }) {
        self.files = files
        self.fetch = fetch
        selectedModelName = SettingsManager.shared.selectedSpeechModel
    }

    // MARK: - Model Listing

    /// Shows the models WhisperKit knows and the ones on this Mac at once, then asks Hugging Face
    /// for the latest list. Offline, the first list simply stays.
    func refreshModels() async {
        showModels(offered: latestOffered
                   ?? ModelUtilities.formatModelFiles(WhisperKit.recommendedModels().supported))
        if latestOffered == nil {
            latestOffered = try? await WhisperKit.fetchAvailableModels(downloadBase: files.whisperBase)
        }
        if let latestOffered { showModels(offered: latestOffered) }
    }

    private func showModels(offered: [String]) {
        let onThisMac = files.completeModels()
        models = SpeechModelList.names(offeredWhisper: offered, onThisMac: onThisMac).map { name in
            let previous = models.first { $0.id == name }?.status
            return SpeechModelInfo(
                id: name,
                status: previous == nil && downloadProgress[name] != nil
                    ? .downloading(fractionCompleted: downloadProgress[name] ?? 0)
                    : SpeechModelList.status(previous: previous, isOnThisMac: onThisMac.contains(name)),
                sizeMB: SpeechModelCatalog.sizeMB(for: name)
            )
        }
    }

    // MARK: - Download

    /// Downloads whatever this model is missing. When repairing, checks
    /// every file and downloads damaged ones again. Asking twice for one model shares a single download;
    /// cancelling the caller's task stops it (what's already here is kept, and used next time).
    func download(_ name: String, repairing: Bool) async throws {
        // One that was just cancelled may still be stopping: don't join it, start over after it
        while let old = downloads[name], old.isCancelled { _ = await old.result }
        let task = downloads[name] ?? startDownload(name, repairing: repairing)
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Stops a download. What's already here is kept, and used next time.
    func cancelDownload(_ name: String) {
        guard let task = downloads[name] else { return }
        task.cancel()
        downloadProgress.removeValue(forKey: name)
        updateStatus(name, .notDownloaded)
    }

    private func startDownload(_ name: String, repairing: Bool) -> Task<Void, Error> {
        updateStatus(name, .downloading(fractionCompleted: 0))
        downloadProgress[name] = 0
        let files = files
        let task = Task {
            defer {
                downloads.removeValue(forKey: name)
                downloadProgress.removeValue(forKey: name)
            }
            do {
                try await fetch(name, files, repairing) { [weak self] fraction in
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

    private func showProgress(_ name: String, _ fraction: Double) {
        // Progress can arrive after the download ended; that must not bring the bar back
        guard let task = downloads[name], !task.isCancelled else { return }
        // Only publish when the whole-number percent moves, to avoid needless redraws
        guard Self.progressChanged(from: downloadProgress[name], to: fraction) else { return }
        downloadProgress[name] = fraction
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
        SettingsManager.shared.selectedSpeechModel = name
    }

    // MARK: - Delete

    /// Deletes a model's files. The one in use can't be deleted.
    func deleteModel(_ name: String) {
        guard name != selectedModelName else { return }
        let modelFolder = files.modelFolder(name)

        do {
            if FileManager.default.fileExists(atPath: modelFolder.path) {
                try FileManager.default.removeItem(at: modelFolder)
            }
            updateStatus(name, .notDownloaded)
        } catch {
            errorMessage = "Couldn't delete \(SpeechModelCatalog.name(for: name)): \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func updateStatus(_ name: String, _ status: SpeechModelStatus) {
        if let i = models.firstIndex(where: { $0.id == name }) {
            models[i].status = status
        }
    }
}
