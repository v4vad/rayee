//
//  FluidAudioSpeechModel.swift
//  Rayee
//
//  Parakeet, run by the FluidAudio library. The only file that knows about FluidAudio.
//  Rayee links the library without its text-to-speech and speaker-recognition parts (the package's
//  "traits" are switched off in the Xcode project), which keeps the app small.
//

import Foundation
import FluidAudio

extension FluidAudioModel {
    /// The model's name in FluidAudio
    var version: AsrModelVersion {
        switch self {
        case .parakeetUltra: return .ultra
        }
    }

    /// Where FluidAudio downloads it from
    var repo: Repo {
        switch self {
        case .parakeetUltra: return .parakeetUltra
        }
    }

    /// The folder FluidAudio downloads it into
    var folder: String { repo.folderName }
}

final class FluidAudioSpeechModel: LoadedSpeechModel {
    private let recognizer: AsrManager

    private init(_ recognizer: AsrManager) {
        self.recognizer = recognizer
    }

    /// The library would otherwise write to the Mac's log, dictated text included in some builds
    private static let keepLibraryQuiet: Void = {
        FluidAudio::AppLogger.mirrorsToConsole = false
        FluidAudio::AppLogger.minimumLevel = .fault
    }()

    /// Loads from this folder only: `loadLocal` never goes online, unlike the library's other ways to load.
    static func load(_ model: FluidAudioModel, from folder: URL) async throws -> FluidAudioSpeechModel {
        _ = keepLibraryQuiet
        return FluidAudioSpeechModel(AsrManager(models: try AsrModels.loadLocal(from: folder, version: model.version)))
    }

    static func download(
        _ model: FluidAudioModel, into files: SpeechModelFiles, repairing: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        _ = keepLibraryQuiet
        let repo = model.repo
        if repairing {
            files.removeDamagedFiles(of: model.rawValue, fingerprints: try await fingerprints(of: repo))
        }
        try await ModelHub.download(repo, to: files.fluidAudioBase) {
            // The library counts a download as the first half, and loading as the second
            progress(min(1, $0.fractionCompleted * 2))
        }
    }

    /// Hugging Face's fingerprint of every file in the model
    private static func fingerprints(of repo: Repo) async throws -> [String: String] {
        struct RemoteFile: Decodable {
            struct Large: Decodable { let oid: String }
            let type: String
            let path: String
            let oid: String
            let lfs: Large?
        }
        let url = try ModelRegistry.apiModels(repo.remotePath, "tree/\(repo.revision)?recursive=true")
        let files = try JSONDecoder().decode([RemoteFile].self, from: try await ModelHub.fetchWithAuth(from: url).0)
        return Dictionary(files.filter { $0.type == "file" }.map { ($0.path, $0.lfs?.oid ?? $0.oid) },
                          uniquingKeysWith: { first, _ in first })
    }

    func transcribe(_ audio: [Float], vocabulary: [String]) async throws -> String {
        // Dictionary words are left out on purpose: the library's word boost changed ordinary words
        // ("Bangles" to "Bengals") and got no more names right. See docs/how-it-works.md.
        var state = try TdtDecoderState(decoderLayers: await recognizer.decoderLayerCount)
        return try await recognizer.transcribe(Self.longEnough(audio), decoderState: &state).text
    }

    /// The library refuses audio under 0.3 s; silence after it changes nothing.
    static func longEnough(_ audio: [Float]) -> [Float] {
        let shortest = Int(Config.audioSampleRate)
        return audio.count >= shortest ? audio : audio + [Float](repeating: 0, count: shortest - audio.count)
    }

    func close() async {
        await recognizer.cleanup()
    }
}
