//
//  SpeechModelFiles.swift
//  Rayee
//
//  Where a downloaded speech model lives on this Mac, whether everything it needs is there, and what to do
//  about it: load from disk when complete, go online only for what's missing or damaged.
//

import Foundation
import CryptoKit

/// The files of downloaded speech models. A FluidAudio model (Parakeet) is one folder. A Whisper model
/// needs two parts: its own folder, and the tokenizer (the word list), which WhisperKit keeps in a
/// separate folder shared between models.
struct SpeechModelFiles: Sendable {
    /// `~/.rayee`, except in tests
    let root: URL

    /// <fluidAudioBase>/<model's folder>/
    var fluidAudioBase: URL { root.appendingPathComponent("fluidaudio_models") }

    /// <whisperBase>/models/argmaxinc/whisperkit-coreml/<model>/ and <whisperBase>/models/openai/<tokenizer>/
    var whisperBase: URL { root.appendingPathComponent("whisperkit_models") }

    static let modelRepo = "argmaxinc/whisperkit-coreml"

    /// Every Whisper model on Hugging Face has these, and can't load without them.
    static let requiredModelFiles: [String] = ["AudioEncoder", "MelSpectrogram", "TextDecoder"].flatMap { part in
        ["analytics/coremldata.bin", "coremldata.bin", "metadata.json", "model.mil", "weights/weight.bin"]
            .map { "\(part).mlmodelc/\($0)" }
    } + ["config.json", "generation_config.json"]

    static let requiredTokenizerFiles = ["tokenizer.json", "tokenizer_config.json"]
    static let tokenizerDownloadFiles = requiredTokenizerFiles + ["config.json"]

    /// The tokenizer WhisperKit looks for with this model, e.g. "openai/whisper-small".
    /// Mirrors WhisperKit, which works it out from the loaded model's shape.
    static func tokenizerRepo(for model: String) -> String {
        let english = model.contains(".en") ? ".en" : ""
        if model.contains("large-v3") { return "openai/whisper-large-v3" }
        if model.contains("large") { return "openai/whisper-large-v2" }
        for size in ["medium", "small", "base", "tiny"] where model.contains(size) {
            return "openai/whisper-\(size)\(english)"
        }
        return "openai/whisper-base"
    }

    /// Whether a folder has everything, given its files and the downloader's own notes about it.
    /// Both downloaders move each file into place only once it's whole. WhisperKit's keeps "<file>.metadata"
    /// for finished files and "<file>.<tag>.incomplete" for unfinished ones; FluidAudio's keeps
    /// "<file>.partial" for unfinished ones. So a note about a file that isn't there means the download
    /// stopped partway.
    static func isComplete(required: [String], fileSizes: [String: Int], downloadNotes: [String]) -> Bool {
        (required + downloadNotes.compactMap(notedFile)).allSatisfy { (fileSizes[$0] ?? 0) > 0 }
    }

    /// The file a downloader note is about, or nil if it isn't a note.
    static func notedFile(_ note: String) -> String? {
        for ending in [".metadata", ".partial"] where note.hasSuffix(ending) {
            return String(note.dropLast(ending.count))
        }
        guard note.hasSuffix(".incomplete") else { return nil }
        let tagged = note.dropLast(".incomplete".count)
        return tagged.lastIndex(of: ".").map { String(tagged[..<$0]) }
    }

    // MARK: - Folders

    func modelFolder(_ model: String) -> URL {
        if let fluidAudio = FluidAudioModel(rawValue: model) {
            return fluidAudioBase.appendingPathComponent(fluidAudio.folder)
        }
        return whisperBase.appendingPathComponent("models/\(Self.modelRepo)/\(model)")
    }

    func tokenizerFolder(for model: String) -> URL {
        whisperBase.appendingPathComponent("models/\(Self.tokenizerRepo(for: model))")
    }

    private func modelNotes(_ model: String) -> URL {
        whisperBase.appendingPathComponent("models/\(Self.modelRepo)/.cache/huggingface/download/\(model)")
    }

    private func tokenizerNotes(for model: String) -> URL {
        tokenizerFolder(for: model).appendingPathComponent(".cache/huggingface/download")
    }

    // MARK: - What's on this Mac

    /// Whether a Whisper model's own folder is whole
    func isModelComplete(_ model: String) -> Bool {
        Self.isComplete(required: Self.requiredModelFiles,
                        fileSizes: Self.fileSizes(in: modelFolder(model)),
                        downloadNotes: Array(Self.fileSizes(in: modelNotes(model)).keys))
    }

    func isTokenizerComplete(for model: String) -> Bool {
        Self.isComplete(required: Self.requiredTokenizerFiles,
                        fileSizes: Self.fileSizes(in: tokenizerFolder(for: model)),
                        downloadNotes: Array(Self.fileSizes(in: tokenizerNotes(for: model)).keys))
    }

    /// True when the model can be loaded without the internet.
    func isComplete(_ model: String) -> Bool {
        if let fluidAudio = FluidAudioModel(rawValue: model) {
            let sizes = Self.fileSizes(in: modelFolder(model))
            return Self.isComplete(
                required: fluidAudio.requiredFiles, fileSizes: sizes,
                downloadNotes: sizes.keys.filter { $0.hasSuffix(".partial") })
        }
        return isModelComplete(model) && isTokenizerComplete(for: model)
    }

    /// Models that can be loaded without the internet.
    func completeModels() -> Set<String> {
        let folder = whisperBase.appendingPathComponent("models/\(Self.modelRepo)")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set((names.filter { !$0.hasPrefix(".") } + FluidAudioModel.allCases.map(\.rawValue)).filter(isComplete))
    }

    /// Relative path and size of every file under a folder; empty if the folder doesn't exist.
    private static func fileSizes(in folder: URL) -> [String: Int] {
        guard let paths = FileManager.default.enumerator(atPath: folder.path) else { return [:] }
        var sizes: [String: Int] = [:]
        while let path = paths.nextObject() as? String {
            guard paths.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
            sizes[path] = paths.fileAttributes?[.size] as? Int ?? 0
        }
        return sizes
    }

    // MARK: - Repair

    /// Makes the next download fetch a Whisper model's damaged files again. The downloader trusts its "finished" notes
    /// without looking at the files, so this removes the notes (never the files) that don't match.
    func forgetDamagedFiles(of model: String) {
        for (folder, notes) in [(modelFolder(model), modelNotes(model)),
                                (tokenizerFolder(for: model), tokenizerNotes(for: model))] {
            for note in Self.fileSizes(in: notes).keys where note.hasSuffix(".metadata") {
                guard let name = Self.notedFile(note),
                      let text = try? String(contentsOf: notes.appendingPathComponent(note), encoding: .utf8)
                else { continue }
                let lines = text.components(separatedBy: .newlines)
                let expected = lines.count > 1 ? lines[1] : ""
                if !Self.matches(file: folder.appendingPathComponent(name), fingerprint: expected) {
                    AppLogger.log("Speech model file is damaged: \(name)", category: "model")
                    try? FileManager.default.removeItem(at: notes.appendingPathComponent(note))
                }
            }
        }
    }

    /// The same for a FluidAudio model, whose downloader trusts any file of the right size, so damaged ones
    /// have to go. Only called with the fingerprints just read from Hugging Face, so a good copy can be fetched.
    func removeDamagedFiles(of model: String, fingerprints: [String: String]) {
        for (name, fingerprint) in fingerprints {
            let file = modelFolder(model).appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path),
                  !Self.matches(file: file, fingerprint: fingerprint) else { continue }
            AppLogger.log("Speech model file is damaged: \(name)", category: "model")
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Hugging Face's fingerprint is a SHA-256 for big files and a git blob SHA-1 for small ones.
    static func matches(file: URL, fingerprint: String) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return false }
        func hex(_ digest: some Sequence<UInt8>) -> String { digest.map { String(format: "%02x", $0) }.joined() }
        switch fingerprint.count {
        case 64:
            return hex(SHA256.hash(data: data)) == fingerprint
        case 40:
            var hash = Insecure.SHA1()
            hash.update(data: Data("blob \(data.count)\0".utf8))
            hash.update(data: data)
            return hex(hash.finalize()) == fingerprint
        default:
            return false
        }
    }
}

enum SpeechModelError: LocalizedError {
    case downloadIncomplete
    case notLoaded

    var errorDescription: String? {
        switch self {
        case .downloadIncomplete:
            return "The speech model didn't finish downloading. Check your internet connection and try again."
        case .notLoaded:
            return "The speech model isn't loaded."
        }
    }
}

/// The order things are tried in when loading a model. The work itself is passed in, so it can be tested.
struct SpeechModelLoadPlan<Model> {
    var isComplete: () -> Bool
    var load: () async throws -> Model
    /// Goes online. `repairing` is true after the files on disk failed to load.
    var download: (_ repairing: Bool) async throws -> Void

    /// Loads from disk, without the internet when everything is there.
    /// If loading fails, tries one repair download and loads once more.
    func run() async throws -> Model {
        if !isComplete() {
            try await download(false)
            guard isComplete() else { throw SpeechModelError.downloadIncomplete }
        }
        do {
            return try await load()
        } catch let loadError {
            try Task.checkCancellation()
            do {
                try await download(true)
            } catch {
                throw loadError   // Offline, most likely: say why it didn't load, not that the repair failed
            }
            return try await load()
        }
    }
}
