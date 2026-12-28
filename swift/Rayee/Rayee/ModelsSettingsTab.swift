//
//  ModelsSettingsTab.swift
//  Rayee
//
//  Settings → Speech Model
//

import SwiftUI

struct ModelsSettingsTab: View {
    @ObservedObject private var modelManager = SpeechModelStore.shared
    @ObservedObject private var languages = LivePreviewLanguages.shared
    @ObservedObject private var settings = SettingsManager.shared

    @State private var showAll = false

    var body: some View {
        modelListView
            // Never hide the model in use
            .onChange(of: modelManager.selectedModelName, initial: true) { _, inUse in
                if !isInShortList(inUse) { showAll = true }
            }
            .task {
                await languages.check(settings.livePreviewLanguage)
                await modelManager.refreshModels()
            }
    }

    // MARK: - Model List

    private let shortList = SpeechModelCatalog.shortList(bestWhisper: WhisperModelCatalog.best)

    private func isInShortList(_ id: String) -> Bool { shortList.contains { $0.id == id } }

    private var modelListView: some View {
        Form {
            Section {
                ForEach(shortList, id: \.id) { choice in
                    if choice == .apple {
                        appleRow
                    } else if let model = modelManager.models.first(where: { $0.id == choice.id }) {
                        row(for: model)
                    }
                }
            } footer: {
                Text("Turns your voice into text, on this Mac. The model in use keeps working while another one downloads. Only the Whisper models use your Dictionary words; Parakeet and Apple don't. Apple's language is set in Recording.")
            }

            let others = modelManager.models.filter { !isInShortList($0.id) }
            if !others.isEmpty {
                Section {
                    DisclosureGroup("All models", isExpanded: $showAll) {
                        ForEach(others) { row(for: $0, technicalName: $0.id).padding(.vertical, 4) }
                    }
                }
            }

            if let error = modelManager.errorMessage {
                Section {
                    LabeledContent {
                        Button("Dismiss") { modelManager.errorMessage = nil }
                    } label: {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Apple

    private var appleRow: some View {
        let language = Locale.current.localizedString(forIdentifier: settings.livePreviewLanguage)
            ?? settings.livePreviewLanguage
        return ModelRow(
            name: "Apple",
            description: SpeechModelCatalog.appleDescription,
            details: ["Stored by macOS", language]
                + (languages.state == .checking ? [] : [languages.state == .ready ? "On this Mac" : "Needs downloading"]),
            isActive: modelManager.selectedModelName == SpeechModelChoice.appleID,
            status: appleStatus,
            onUse: { AppState.shared.useAppleSpeech() }
        )
    }

    private var appleStatus: ModelRowStatus {
        switch languages.state {
        case .checking: return .loading
        case .needsDownload: return .notDownloaded
        case .downloading(let fraction): return .downloading(progress: fraction > 0 ? fraction * 100 : nil)
        case .ready: return .ready
        case .unsupported: return .error("Apple's recognizer doesn't know this language. Pick another in Recording.")
        case .failed(let message): return .error(message)
        }
    }

    // MARK: - Downloaded models

    private func row(for model: SpeechModelInfo, technicalName: String? = nil) -> some View {
        let isActive = modelManager.selectedModelName == model.id
        return ModelRow(
            name: model.displayName,
            isRecommended: model.id == SpeechModelCatalog.recommended,
            description: SpeechModelCatalog.description(for: model.id),
            details: [model.formattedSize, model.locationText]
                + (SpeechModelCatalog.usesDictionary(.downloaded(model.id)) ? ["Uses Dictionary words"] : []),
            technicalName: technicalName,
            isActive: isActive,
            status: rowStatus(model),
            onUse: { handleUse(model) },
            // The model in use is needed, so its own download can't be stopped
            onCancel: isActive ? nil : { AppState.shared.cancelSpeechModelDownload(model.id) },
            onDelete: canDelete(model) ? { handleDelete(model) } : nil
        )
    }

    // MARK: - Status & Actions

    private func rowStatus(_ model: SpeechModelInfo) -> ModelRowStatus {
        switch model.status {
        case .notDownloaded:
            return .notDownloaded
        case .downloading(let fraction):
            return .downloading(progress: fraction * 100)
        case .ready:
            return .ready
        case .error:
            return .error("Couldn't download. Check your internet connection and free disk space.")
        }
    }

    private func canDelete(_ model: SpeechModelInfo) -> Bool {
        if case .ready = model.status {
            return modelManager.selectedModelName != model.id
        }
        return false
    }

    private func handleUse(_ model: SpeechModelInfo) {
        if case .ready = model.status {
            AppState.shared.useSpeechModel(model.id)
        } else {
            AppState.shared.downloadAndUseSpeechModel(model.id)
        }
    }

    private func handleDelete(_ model: SpeechModelInfo) {
        modelManager.deleteModel(model.id)
    }
}
