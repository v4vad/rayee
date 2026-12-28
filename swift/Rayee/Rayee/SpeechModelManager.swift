//
//  SpeechModelManager.swift
//  Rayee
//
//  Holds the downloaded speech model in use: loads it, lets it go after a quiet spell, brings it back
//  when a recording starts, and turns recordings into text with it. Never keeps two in memory.
//

import Foundation

/// What a speech model heard, and which model it was.
struct SpeechText: Equatable, Sendable {
    let text: String
    let model: String
}

/// A speech model in memory, whichever library runs it.
protocol LoadedSpeechModel: AnyObject {
    /// 16 kHz mono audio in, text out. Empty text means nothing was said.
    func transcribe(_ audio: [Float], vocabulary: [String]) async throws -> String
    /// Frees the model's memory. It can't be used afterwards.
    func close() async
}

/// Finds the library that runs a model.
enum SpeechModelLibrary {
    /// Loads a complete model from disk. Never goes online.
    static func load(_ name: String, from files: SpeechModelFiles) async throws -> any LoadedSpeechModel {
        if let model = FluidAudioModel(rawValue: name) {
            return try await FluidAudioSpeechModel.load(model, from: files.modelFolder(name))
        }
        return try await WhisperSpeechModel.load(name, from: files)
    }

    /// Downloads whatever the model is missing. When repairing, checks every file and replaces damaged ones.
    static func download(
        _ name: String, into files: SpeechModelFiles, repairing: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if let model = FluidAudioModel(rawValue: name) {
            try await FluidAudioSpeechModel.download(model, into: files, repairing: repairing, progress: progress)
        } else {
            try await WhisperSpeechModel.download(name, into: files, repairing: repairing, progress: progress)
        }
    }
}

@MainActor
final class SpeechModelManager: ObservableObject {
    static let shared = SpeechModelManager(
        files: SpeechModelFiles(root: Config.modelsRoot),
        download: { model, repairing in
            try await SpeechModelStore.shared.download(model, repairing: repairing)
        })

    @Published private(set) var phase = SpeechModelPhase.none

    private let files: SpeechModelFiles
    private let download: (_ model: String, _ repairing: Bool) async throws -> Void
    private let load: (_ model: String, _ files: SpeechModelFiles) async throws -> any LoadedSpeechModel
    private let restAfter: TimeInterval

    /// The model that is in memory, on its way, or resting
    private var modelName: String?
    private var model: (any LoadedSpeechModel)?
    private var loadTask: Task<Void, Never>?
    private var transcribing: Task<Void, Never>?
    /// Ends when every model let go of so far has really left memory
    private var memoryIsFree = Task<Void, Never> {}

    private var isDictating = false
    private var lastUse = Date()
    private var restTimer: Timer?

    init(files: SpeechModelFiles,
         restAfter: TimeInterval = Config.speechModelRestAfter,
         download: @escaping (_ model: String, _ repairing: Bool) async throws -> Void,
         load: @escaping (_ model: String, _ files: SpeechModelFiles) async throws -> any LoadedSpeechModel
             = SpeechModelLibrary.load) {
        self.files = files
        self.restAfter = restAfter
        self.download = download
        self.load = load
    }

    // MARK: - Loading

    /// Loads a model and returns when it's done, whether or not it worked (see `phase`).
    /// The model it replaces is let go first.
    func loadModel(_ name: String) async {
        await startLoading(name)?.value
    }

    @discardableResult
    private func startLoading(_ name: String) -> Task<Void, Never>? {
        if name == modelName, model != nil || loadTask != nil { return loadTask }
        let isWaking = name == modelName && phase == .resting
        letGo()
        modelName = name
        phase = isWaking ? .waking : .loading
        let memoryIsFree = memoryIsFree
        let task = Task { await performLoad(name, after: memoryIsFree) }
        loadTask = task
        return task
    }

    /// Lets go of the model, and stops loading or downloading one that was on its way.
    func unload() {
        letGo()
        phase = .none
    }

    private func letGo() {
        restTimer?.invalidate()
        restTimer = nil
        let earlier = memoryIsFree, loading = loadTask, working = transcribing, old = model
        loading?.cancel()
        loadTask = nil
        model = nil
        modelName = nil
        guard loading != nil || old != nil else { return }
        memoryIsFree = Task {
            await earlier.value
            await loading?.value   // Preparing a model can't be interrupted; it's closed once done
            await working?.value
            await old?.close()
        }
    }

    private func performLoad(_ name: String, after memoryIsFree: Task<Void, Never>) async {
        let files = files
        let download = download
        let load = load
        let plan = SpeechModelLoadPlan<any LoadedSpeechModel>(
            isComplete: { files.isComplete(name) },
            load: {
                await memoryIsFree.value
                try Task.checkCancellation()
                return try await load(name, files)
            },
            download: { [weak self] repairing in
                self?.isGoingOnline()
                try await download(name, repairing)
            })
        let result: Result<any LoadedSpeechModel, Error>
        do {
            result = .success(try await plan.run())
        } catch {
            result = .failure(error)
        }

        // Another choice was made meanwhile; its own load reports the phase now
        guard !Task.isCancelled else {
            if case .success(let unwanted) = result { await unwanted.close() }
            return
        }
        loadTask = nil
        switch result {
        case .success(let loaded):
            model = loaded
            phase = .loaded
            lastUse = Date()
            restWhenUnused()
            AppLogger.log("Speech model loaded: \(name)", category: "model")
        case .failure(let error):
            phase = .failed(error.localizedDescription)
            AppLogger.log("Speech model load failed: \(error)", category: "model")
        }
    }

    /// A model that comes back from resting does so quietly, unless it needs a download
    private func isGoingOnline() {
        if !Task.isCancelled, phase == .waking { phase = .loading }
    }

    // MARK: - Resting

    /// A recording started: keep the model, or bring it back. Returns at once.
    func dictationStarted() {
        isDictating = true
        restWhenUnused()
        if phase == .resting, let modelName { startLoading(modelName) }
    }

    /// The dictation is written, cancelled or failed.
    func dictationEnded() {
        isDictating = false
        lastUse = Date()
        restWhenUnused()
    }

    /// Lets the model go if it has been unused long enough, or looks again when that time comes.
    private func restWhenUnused() {
        restTimer?.invalidate()
        restTimer = nil
        guard phase == .loaded, !isDictating, let modelName else { return }
        let wait = SpeechModelRest.timeLeft(lastUse: lastUse, now: Date(), limit: restAfter)
        guard wait > 0 else {
            letGo()
            self.modelName = modelName
            phase = .resting
            AppLogger.log("Speech model unloaded after a quiet spell: \(modelName)", category: "model")
            return
        }
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.restWhenUnused() }
        }
        timer.tolerance = min(30, wait / 10)
        RunLoop.main.add(timer, forMode: .common)
        restTimer = timer
    }

    // MARK: - Transcription

    /// Whether the model is in memory, after waiting at most this long for one that is on its way.
    func isLoaded(within seconds: TimeInterval) async -> Bool {
        await loadTask?.wait(atMost: seconds)
        return model != nil
    }

    func transcribe(_ audio: [Float], vocabulary: [String]) async throws -> SpeechText {
        guard let model, let modelName else { throw SpeechModelError.notLoaded }
        let work = Task { try await model.transcribe(audio, vocabulary: vocabulary) }
        transcribing = Task { _ = await work.result }
        defer { transcribing = nil }
        let text = try await work.value
        return SpeechText(text: text.trimmingCharacters(in: .whitespaces), model: modelName)
    }
}
