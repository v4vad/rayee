//
//  LivePreviewLanguages.swift
//  Rayee
//
//  The languages Apple's recognizer understands, whether the chosen one is on this Mac, and the
//  work of reserving and downloading it. One language serves the live words and Apple's own text.
//

import Foundation
import Speech

struct LanguageOption: Identifiable, Equatable {
    let id: String   // BCP-47, e.g. "en-IN"
    let name: String // e.g. "English (India)"
}

@MainActor
final class LivePreviewLanguages: ObservableObject {
    static let shared = LivePreviewLanguages()
    nonisolated static let defaultIdentifier = "en-IN"

    @Published private(set) var options: [LanguageOption] = []
    @Published private(set) var isAvailable = true
    /// The latest language asked about, and whether its speech files are on this Mac
    @Published private(set) var state: AppleLanguageState = .checking
    /// True once `load()` has filled `options`
    @Published private(set) var hasLoaded = false

    private var progressObservation: NSKeyValueObservation?

    /// Sorted by the language's name in `displayLocale`
    nonisolated static func sortedOptions(_ identifiers: [String], displayLocale: Locale) -> [LanguageOption] {
        identifiers
            .map { LanguageOption(id: $0, name: displayLocale.localizedString(forIdentifier: $0) ?? $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func load() async {
        let available = SpeechTranscriber.isAvailable
        let supported = await SpeechTranscriber.supportedLocales
        let identifiers = Array(Set(supported.map { $0.identifier(.bcp47) }))
        isAvailable = available
        options = Self.sortedOptions(identifiers, displayLocale: .current)
        hasLoaded = true
    }

    /// Looks whether a language's speech files are on this Mac. Never downloads.
    func check(_ identifier: String) async {
        guard currentTask == nil else { return }
        let mine = generation
        let found = await Self.lookUp(identifier)
        if mine == generation { state = found }
    }

    private nonisolated static func lookUp(_ identifier: String) async -> AppleLanguageState {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))
        else { return .unsupported }
        return await LivePreviewPreparer.claimIfOnThisMac(locale) ? .ready : .needsDownload
    }

    /// Keeps only the latest `identifier` reserved with Apple, and downloads its speech data if missing.
    /// Starts the work and returns; a newer pick cancels the one before it. The work belongs to the
    /// model, so leaving the Settings tab doesn't stop a first-time download.
    func choose(_ identifier: String) {
        currentTask?.cancel()
        generation += 1
        if identifier != latestIdentifier || state != .ready { state = .checking }
        latestIdentifier = identifier
        // A new pick ends any earlier download display; its task is out of date now
        progressObservation?.invalidate()
        progressObservation = nil
        let mine = generation
        currentTask = Task { [weak self] in
            await self?.perform(identifier, generation: mine)
        }
    }

    private var currentTask: Task<Void, Never>?
    /// Bumped on every pick; a task whose number is out of date has been superseded
    private var generation = 0
    private var latestIdentifier: String?

    private func isLatest(_ mine: Int) -> Bool {
        mine == generation && !Task.isCancelled
    }

    private func perform(_ identifier: String, generation mine: Int) async {
        let found = await Self.lookUp(identifier)
        guard isLatest(mine) else { return }
        // "Needs download" isn't worth showing: the download starts right away
        if found != .needsDownload { state = found }
        guard found != .unsupported else {
            AppLogger.log("Apple's recognizer doesn't support \(identifier)", category: "live")
            currentTask = nil
            return
        }
        do {
            try await reserveAndDownload(identifier, generation: mine)
            guard isLatest(mine) else { return }
            state = await Self.lookUp(identifier)
        } catch {
            guard isLatest(mine) else { return }
            AppLogger.log("Apple speech files for \(identifier) failed: \(error)", category: "live")
            // Files that are already here work even if reserving or updating them failed
            if found != .ready { state = .failed(error.localizedDescription) }
        }
        guard mine == generation else { return }
        progressObservation?.invalidate()
        progressObservation = nil
        currentTask = nil
    }

    private func reserveAndDownload(_ identifier: String, generation mine: Int) async throws {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)),
              isLatest(mine) else { return }
        for reserved in await AssetInventory.reservedLocales
        where reserved.identifier(.bcp47) != locale.identifier(.bcp47) {
            await AssetInventory.release(reservedLocale: reserved)
        }
        guard isLatest(mine) else { return }
        try await AssetInventory.reserve(locale: locale)
        guard isLatest(mine) else {
            // Superseded while reserving: give this one back (the newer pick released the rest earlier)
            // ...unless the newest pick is this same language (A, B, A): then keep it
            if identifier != latestIdentifier {
                await AssetInventory.release(reservedLocale: locale)
            }
            return
        }

        let transcriber = LivePreviewPreparer.makeTranscriber(locale, for: .preview)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]),
              isLatest(mine) else { return }
        // Files that are already usable stay usable while an update downloads
        if state != .ready { state = .downloading(0) }
        progressObservation?.invalidate()
        progressObservation = request.progress.observe(\.fractionCompleted) { progress, _ in
            let fraction = progress.fractionCompleted
            DispatchQueue.main.async { [weak self] in
                guard let self, mine == self.generation, self.state.downloadProgress != nil else { return }
                self.state = .downloading(fraction)
            }
        }
        try await request.downloadAndInstall()
    }
}
