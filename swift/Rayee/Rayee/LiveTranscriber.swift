//
//  LiveTranscriber.swift
//  Rayee
//
//  Apple's on-device recognizer (SpeechAnalyzer): draft words while the user speaks, and the final
//  text when Apple's is the model that writes the dictation. It needs no permission of its own.
//

import Foundation
import AVFoundation
import Speech

/// Decides whether the live preview can run, so the rule can be tested without Apple's speech assets.
enum LivePreviewGate {
    static func shouldRun(isAvailable: Bool, supportedLocale: Locale?, installed: Bool) -> Bool {
        isAvailable && supportedLocale != nil && installed
    }
}

/// What Apple's recognizer needs for one language, worked out once and reused by every dictation.
struct LivePreviewSetup: @unchecked Sendable {
    let locale: Locale
    let format: AVAudioFormat
}

/// Does the slow per-language checks once, and keeps Apple's recognizer loaded between dictations,
/// so the first live words come sooner. Never starts a download.
actor LivePreviewPreparer {
    static let shared = LivePreviewPreparer()

    /// Apple keeps its speech model loaded while Rayee runs. It lives in a macOS process, not Rayee's memory.
    /// Not for recorded audio, which is rarely needed: then the model goes away again.
    static func options(for use: AppleSpeechUse) -> SpeechAnalyzer.Options {
        SpeechAnalyzer.Options(
            priority: .userInitiated, modelRetention: use == .recordedAudio ? .whileInUse : .processLifetime)
    }

    /// `fastResults` shows words sooner but makes them less accurate, so only the preview uses it.
    static func makeTranscriber(_ locale: Locale, for use: AppleSpeechUse) -> SpeechTranscriber {
        var reporting: Set<SpeechTranscriber.ReportingOption> = []
        if use.showsWords { reporting.insert(.volatileResults) }
        if use == .preview { reporting.insert(.fastResults) }
        return SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: reporting, attributeOptions: [])
    }

    /// Whether a language's speech files can be used now. macOS shares them between apps but says
    /// "not installed" until an app reserves the language, so files already on this Mac are reserved here.
    /// Never downloads.
    static func claimIfOnThisMac(_ locale: Locale) async -> Bool {
        let modules: [any SpeechModule] = [makeTranscriber(locale, for: .preview)]
        if await AssetInventory.status(forModules: modules) == .installed { return true }
        let name = locale.identifier(.bcp47)
        guard await SpeechTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == name }) else {
            return false
        }
        do {
            try await AssetInventory.reserve(locale: locale)
        } catch {
            AppLogger.log("Couldn't reserve \(name): \(error)", category: "live")
        }
        return await AssetInventory.status(forModules: modules) == .installed
    }

    private var ready: [String: LivePreviewSetup] = [:]
    private var warmed: Set<String> = []

    /// The setup for a language, or nil when it can't be previewed right now.
    /// Only a ready answer is remembered, so a language that finishes downloading is picked up next time.
    func setup(for languageIdentifier: String) async -> LivePreviewSetup? {
        if let known = ready[languageIdentifier] { return known }

        let supported = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: languageIdentifier))
        guard let locale = supported else {
            AppLogger.log("Live preview off: language \(languageIdentifier) not supported", category: "live")
            return nil
        }
        let modules: [any SpeechModule] = [Self.makeTranscriber(locale, for: .preview)]
        let installed = await Self.claimIfOnThisMac(locale)
        guard LivePreviewGate.shouldRun(
            isAvailable: SpeechTranscriber.isAvailable, supportedLocale: supported, installed: installed
        ) else {
            AppLogger.log("Live preview off: speech assets not ready for \(languageIdentifier)", category: "live")
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            AppLogger.log("Live preview off: no usable audio format", category: "live")
            return nil
        }
        let setup = LivePreviewSetup(locale: locale, format: format)
        ready[languageIdentifier] = setup
        return setup
    }

    /// Loads Apple's recognizer before the first dictation. Does nothing if it's already loaded.
    func warmUp(languageIdentifier: String) async {
        guard !warmed.contains(languageIdentifier),
              let setup = await setup(for: languageIdentifier) else { return }
        let analyzer = SpeechAnalyzer(
            modules: [Self.makeTranscriber(setup.locale, for: .preview)], options: Self.options(for: .preview))
        do {
            try await analyzer.prepareToAnalyze(in: setup.format)
            warmed.insert(languageIdentifier)
            AppLogger.log("Live preview ready for \(languageIdentifier)", category: "live")
        } catch {
            AppLogger.log("Live preview warm-up failed: \(error)", category: "live")
        }
        await analyzer.cancelAndFinishNow()
    }

    /// Drops what was remembered, after the recognizer failed (for example, the language was removed).
    func forget(_ languageIdentifier: String) {
        ready[languageIdentifier] = nil
        warmed.remove(languageIdentifier)
    }
}

final class LiveTranscriber: @unchecked Sendable {
    /// Always called on the main thread, and never after `stop()`
    var onTranscript: ((LiveTranscript) -> Void)?

    private let languageIdentifier: String
    private let use: AppleSpeechUse
    /// When the recording started, for the "first words after" log line
    private let startedAt = Date()

    private let rawStream: AsyncStream<AVAudioPCMBuffer>
    private let rawContinuation: AsyncStream<AVAudioPCMBuffer>.Continuation

    // Guarded by `lock`
    private let lock = NSLock()
    private var isStopped = false
    private var hasStarted = false
    private var setupTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var latest = LiveTranscript()
    private var heardEverything = false

    init(languageIdentifier: String, use: AppleSpeechUse) {
        self.languageIdentifier = languageIdentifier
        self.use = use
        // Unlimited, so no words are dropped if the recognizer is slow to start.
        // A recording ends after 5 minutes, which is at most 20 MB.
        (rawStream, rawContinuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
    }

    /// Returns immediately; the setup runs in a task.
    func start() {
        lock.lock()
        guard !isStopped, !hasStarted else { lock.unlock(); return }
        hasStarted = true
        setupTask = Task { [weak self] in
            await self?.run()
        }
        lock.unlock()
    }

    /// Thread-safe and never blocks. Audio sent before setup finishes is held by the stream.
    func append(_ buffer: AVAudioPCMBuffer) {
        rawContinuation.yield(buffer)
    }

    /// Call when the recording is over: waits until the recognizer has settled every word, including the
    /// last ones, and returns the whole text. Gives up after `timeout` seconds with what it has.
    func finish(timeout: TimeInterval) async -> AppleSpeechResult {
        rawContinuation.finish()
        let work = lock.withLock { setupTask }
        await work?.wait(atMost: timeout)
        let result: AppleSpeechResult = lock.withLock {
            let text = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return heardEverything ? .complete(text) : .partial(text)
        }
        stop()
        return result
    }

    /// Fire-and-forget and idempotent. Drops whatever is still being worked out.
    func stop() {
        lock.lock()
        guard !isStopped else { lock.unlock(); return }
        isStopped = true
        let setup = setupTask
        let results = resultsTask
        let analyzer = analyzer
        setupTask = nil
        resultsTask = nil
        self.analyzer = nil
        lock.unlock()

        rawContinuation.finish()
        setup?.cancel()
        results?.cancel()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    // MARK: - Setup

    private var stopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return isStopped
    }

    private func run() async {
        do {
            guard !stopped else { return }

            guard let setup = await LivePreviewPreparer.shared.setup(for: languageIdentifier) else {
                stop()
                return
            }
            let transcriber = LivePreviewPreparer.makeTranscriber(setup.locale, for: use)
            let modules: [any SpeechModule] = [transcriber]
            let targetFormat = setup.format

            guard let sourceFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
                AppLogger.log("Live preview off: no usable audio format", category: "live")
                stop()
                return
            }

            let (inputStream, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: modules, options: LivePreviewPreparer.options(for: use))

            lock.lock()
            if isStopped {
                lock.unlock()
                inputContinuation.finish()
                return
            }
            self.analyzer = analyzer
            lock.unlock()

            try await analyzer.prepareToAnalyze(in: targetFormat)

            let startedAt = self.startedAt
            let results = Task { [weak self] in
                var transcript = LiveTranscript()
                var loggedFirstWords = false
                do {
                    for try await result in transcriber.results {
                        transcript.apply(String(result.text.characters), isFinal: result.isFinal)
                        if !loggedFirstWords && !transcript.isEmpty {
                            loggedFirstWords = true
                            AppLogger.log(String(format: "Live first words after %.2f s",
                                                 Date().timeIntervalSince(startedAt)), category: "live")
                        }
                        self?.deliver(transcript)
                    }
                } catch {
                    self?.fail(error)
                }
            }
            lock.lock()
            if isStopped {
                lock.unlock()
                results.cancel()
                inputContinuation.finish()
                await analyzer.cancelAndFinishNow()
                return
            }
            resultsTask = results
            lock.unlock()

            try await analyzer.start(inputSequence: inputStream)

            for await buffer in rawStream {
                if let converted = Self.convertForAnalyzer(buffer, using: converter, to: targetFormat) {
                    inputContinuation.yield(AnalyzerInput(buffer: converted))
                }
            }
            inputContinuation.finish()
            guard !stopped else { return }

            // The recording is over: settle the last words instead of dropping them
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            await results.value
            lock.withLock { if !isStopped { heardEverything = true } }
        } catch {
            fail(error)
        }
    }

    private func deliver(_ transcript: LiveTranscript) {
        lock.withLock { latest = transcript }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.onTranscript?(transcript)
        }
    }

    private func fail(_ error: Error) {
        if !stopped {
            let language = languageIdentifier
            Task { await LivePreviewPreparer.shared.forget(language) }
            let text = "\(error)".lowercased()
            if text.contains("authoriz") || text.contains("permission") {
                AppLogger.log("Live preview needs speech-recognition permission", category: "live")
            } else {
                AppLogger.log("Live preview off: \(error)", category: "live")
            }
        }
        stop()
    }
}

/// Lets only the first of several callers through.
private final class FirstCaller: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}

extension Task where Success == Void, Failure == Never {
    /// Waits for the task to end, but no longer than this. The task itself goes on.
    func wait(atMost seconds: TimeInterval) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let first = FirstCaller()
            Task { await value; if first.claim() { done.resume() } }
            Task { try? await Task<Never, Never>.sleep(for: .seconds(seconds)); if first.claim() { done.resume() } }
        }
    }
}

extension LiveTranscriber {
    /// Runs Apple's recognizer over a finished recording (16 kHz mono).
    static func transcribe(_ samples: [Float], languageIdentifier: String) async throws -> String {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Config.audioSampleRate, channels: 1, interleaved: false)
        else { throw SpeechUnavailableError.apple }
        let transcriber = LiveTranscriber(languageIdentifier: languageIdentifier, use: .recordedAudio)
        transcriber.start()
        let chunk = Int(Config.audioSampleRate)
        for start in stride(from: 0, to: samples.count, by: chunk) {
            let part = samples[start..<min(start + chunk, samples.count)]
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.count)),
                  let channel = buffer.floatChannelData?[0] else { throw SpeechUnavailableError.apple }
            buffer.frameLength = buffer.frameCapacity
            part.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: part.count) }
            transcriber.append(buffer)
        }
        guard case .complete(let text) = await transcriber.finish(timeout: Config.appleRecordingTimeout) else {
            throw SpeechUnavailableError.apple
        }
        return text
    }

    /// Converts a Rayee buffer (16 kHz mono Float32) to the format Apple's recognizer needs.
    static func convertForAnalyzer(
        _ buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        to format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        AudioRecorder.convert(buffer, using: converter, to: format)
    }
}
