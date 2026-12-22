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
            .task {
                await languages.check(settings.livePreviewLanguage)
                await modelManager.refreshModels()
            }
    }

    // MARK: - Model List

    private var featuredModels: [SpeechModelInfo] {
        let names = SpeechModelCatalog.featured(
            bestWhisper: WhisperModelCatalog.best,
            selected: modelManager.selectedModelName,
            available: modelManager.models.map(\.id))
        return names.compactMap { name in modelManager.models.first { $0.id == name } }
    }

    private var otherModels: [SpeechModelInfo] {
        let featured = Set(featuredModels.map(\.id))
        return modelManager.models.filter { !featured.contains($0.id) }
    }

    private var modelListView: some View {
        Form {
            Section {
                appleRow
                ForEach(featuredModels) { row(for: $0) }
            } footer: {
                Text("Turns your voice into text, on this Mac. Bigger Whisper models are more accurate but take more space. When one can't run, Apple's writes your words instead. Apple's language is set in Recording.")
            }

            if !otherModels.isEmpty {
                Section {
                    DisclosureGroup("All models", isExpanded: $showAll) {
                        ForEach(otherModels) { row(for: $0) }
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
            description: "Built into macOS, light and fast",
            sizeText: languages.state == .checking
                ? language : "\(language) · \(languages.state == .ready ? "On this Mac" : "Needs downloading")",
            isActive: modelManager.selectedModelName == SpeechModelChoice.appleID,
            status: appleStatus,
            onUse: { AppState.shared.useAppleSpeech() },
            onDelete: nil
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

    private func row(for model: SpeechModelInfo) -> some View {
        ModelRow(
            name: model.displayName,
            description: SpeechModelCatalog.description(for: model.id),
            sizeText: "\(model.formattedSize) · \(model.locationText)",
            isActive: modelManager.selectedModelName == model.id,
            status: rowStatus(model),
            onUse: { handleUse(model) },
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
        case .error(let msg):
            return .error(msg)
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
