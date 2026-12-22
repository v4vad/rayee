//
//  ModelsSettingsTab.swift
//  Rayee
//
//  Settings → Speech Model
//

import SwiftUI

struct ModelsSettingsTab: View {
    @ObservedObject private var modelManager = WhisperKitModelManager.shared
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

    private var featuredModels: [WKModelInfo] {
        let names = WhisperModelCatalog.featured(
            recommended: WhisperModelCatalog.recommended,
            selected: modelManager.selectedModelName,
            available: modelManager.models.map(\.id))
        return names.compactMap { name in modelManager.models.first { $0.id == name } }
    }

    private var otherModels: [WKModelInfo] {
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

    // MARK: - Whisper

    private func row(for model: WKModelInfo) -> some View {
        ModelRow(
            name: "Whisper \(model.displayName)",
            description: modelDescription(model),
            sizeText: "\(model.formattedSize) · \(model.locationText)",
            isActive: modelManager.selectedModelName == model.id,
            status: rowStatus(model),
            onUse: { handleUse(model) },
            onDelete: canDelete(model) ? { handleDelete(model) } : nil
        )
    }

    // MARK: - Status & Actions

    private func rowStatus(_ model: WKModelInfo) -> ModelRowStatus {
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

    private func canDelete(_ model: WKModelInfo) -> Bool {
        if case .ready = model.status {
            return modelManager.selectedModelName != model.id
        }
        return false
    }

    private func handleUse(_ model: WKModelInfo) {
        if case .ready = model.status {
            AppState.shared.useSpeechModel(model.id)
        } else {
            modelManager.downloadModel(model.id)
        }
    }

    private func handleDelete(_ model: WKModelInfo) {
        modelManager.deleteModel(model.id)
    }

    // MARK: - Description Helper

    private func modelDescription(_ model: WKModelInfo) -> String {
        WhisperModelCatalog.description(for: model.id)
    }
}
