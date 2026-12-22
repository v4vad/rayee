//
//  WhisperSpeechModel.swift
//  Rayee
//
//  A Whisper model, run by WhisperKit.
//

import Foundation
import WhisperKit

final class WhisperSpeechModel: LoadedSpeechModel {
    private let whisperKit: WhisperKit

    private init(_ whisperKit: WhisperKit) {
        self.whisperKit = whisperKit
    }

    /// Loads from the folders on disk. WhisperKit asks Hugging Face for the file list on every start
    /// unless it's given the folder.
    static func load(_ name: String, from files: SpeechModelFiles) async throws -> WhisperSpeechModel {
        WhisperSpeechModel(try await WhisperKit(WhisperKitConfig(
            model: name,
            downloadBase: files.whisperBase,
            modelFolder: files.modelFolder(name).path,
            tokenizerFolder: files.whisperBase,
            load: true,
            download: false)))
    }

    /// Downloads the model, its tokenizer, or both. The small tokenizer comes first, so progress is the model's.
    static func download(
        _ name: String, into files: SpeechModelFiles, repairing: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if repairing { files.forgetDamagedFiles(of: name) }
        if repairing || !files.isTokenizerComplete(for: name) {
            _ = try await HubApiWrapper(downloadBase: files.whisperBase).snapshot(
                from: HubApiWrapper.Repo(id: SpeechModelFiles.tokenizerRepo(for: name)),
                matching: SpeechModelFiles.tokenizerDownloadFiles)
        }
        if repairing || !files.isModelComplete(name) {
            _ = try await WhisperKit.download(variant: name, downloadBase: files.whisperBase) {
                progress($0.fractionCompleted)
            }
        }
    }

    func transcribe(_ audio: [Float], vocabulary: [String]) async throws -> String {
        var options = DecodingOptions()
        if let prompt = Self.vocabularyPrompt(vocabulary), let tokens = whisperKit.tokenizer?.encode(text: prompt) {
            options = DecodingOptions(promptTokens: tokens)
        }
        let results = try await whisperKit.transcribe(audioArray: audio, decodeOptions: options)
        return results.map(\.text).joined(separator: " ")
    }

    func close() async {
        await whisperKit.unloadModels()
    }

    static func vocabularyPrompt(_ words: [String]) -> String? {
        words.isEmpty ? nil : words.joined(separator: ", ")
    }
}
