import Foundation
import WhisperKit

/// What a speech model heard, and which model it was.
struct SpeechText: Equatable, Sendable {
    let text: String
    let model: String
}

/// Holds the Whisper model in use and turns recordings into text with it.
@MainActor
final class WhisperKitManager: ObservableObject {
    static let shared = WhisperKitManager(
        files: SpeechModelFiles(base: Config.whisperKitDownloadBase),
        download: { model, repairing in
            try await WhisperKitModelManager.shared.download(model, repairing: repairing)
        })

    @Published private(set) var isLoading = false
    @Published private(set) var isLoaded = false
    @Published private(set) var loadError: String?

    private let files: SpeechModelFiles
    private let download: (_ model: String, _ repairing: Bool) async throws -> Void

    private var whisperKit: WhisperKit?
    private var currentModelName: String?
    private var loadTask: Task<Void, Never>?
    private var loadingModelName: String?

    init(files: SpeechModelFiles, download: @escaping (_ model: String, _ repairing: Bool) async throws -> Void) {
        self.files = files
        self.download = download
    }

    // MARK: - Model Loading

    /// Loads a model and returns when it's done, whether or not it worked (see `isLoaded` and `loadError`).
    /// The model it replaces is let go first, so two are never kept in memory.
    func loadModel(_ modelName: String) async {
        if modelName == currentModelName && whisperKit != nil { return }
        if let loadTask, modelName == loadingModelName {
            await loadTask.value
            return
        }
        unload()
        isLoading = true
        loadingModelName = modelName
        let task = Task { await performLoad(modelName) }
        loadTask = task
        await task.value
    }

    /// Lets go of the model, and stops loading or downloading one that was on its way.
    func unload() {
        loadTask?.cancel()
        loadTask = nil
        loadingModelName = nil
        whisperKit = nil
        currentModelName = nil
        loadError = nil
        if isLoaded { isLoaded = false }
        if isLoading { isLoading = false }
    }

    private func performLoad(_ modelName: String) async {
        let files = files
        let download = download
        let plan = SpeechModelLoadPlan(
            isComplete: { files.isComplete(modelName) },
            load: { try await WhisperKit(Self.localConfig(for: modelName, files: files)) },
            download: { repairing in try await download(modelName, repairing) })
        let result: Result<WhisperKit, Error>
        do {
            result = .success(try await plan.run())
        } catch {
            result = .failure(error)
        }

        // Another choice was made meanwhile; its own load reports the state now
        guard !Task.isCancelled else { return }
        loadTask = nil
        loadingModelName = nil
        switch result {
        case .success(let kit):
            whisperKit = kit
            currentModelName = modelName
            isLoaded = true
            AppLogger.log("WhisperKit loaded: \(modelName)", category: "whisper")
        case .failure(let error):
            loadError = error.localizedDescription
            AppLogger.log("WhisperKit load failed: \(error)", category: "whisper")
        }
        isLoading = false
    }

    /// Loads from the folders on disk. WhisperKit asks Hugging Face for the file list on every start
    /// unless it's given the folder.
    private nonisolated static func localConfig(for model: String, files: SpeechModelFiles) -> WhisperKitConfig {
        WhisperKitConfig(
            model: model,
            downloadBase: files.base,
            modelFolder: files.modelFolder(model).path,
            tokenizerFolder: files.base,
            load: true,
            download: false)
    }

    // MARK: - Transcription

    func transcribe(audioBuffer: [Float], vocabulary: [String]) async throws -> SpeechText {
        guard let wk = whisperKit, let model = currentModelName else {
            throw WhisperKitError.modelNotLoaded
        }

        var options = DecodingOptions()
        if let prompt = Self.buildVocabularyPrompt(from: vocabulary),
           let tokens = wk.tokenizer?.encode(text: prompt) {
            options = DecodingOptions(promptTokens: tokens)
        }

        let results = try await wk.transcribe(audioArray: audioBuffer, decodeOptions: options)
        let text = results.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return SpeechText(text: text, model: model)
    }

    // MARK: - Helpers

    nonisolated static func buildVocabularyPrompt(from words: [String]) -> String? {
        guard !words.isEmpty else { return nil }
        return words.joined(separator: ", ")
    }
}

enum WhisperKitError: LocalizedError {
    case modelNotLoaded

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            return "Transcription model is not loaded. Please wait for initialization."
        }
    }
}
