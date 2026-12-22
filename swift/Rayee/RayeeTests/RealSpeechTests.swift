import XCTest
import AVFoundation
import Speech
@testable import Rayee

/// Runs the real speech models on real audio. Skipped unless RAYEE_REAL_SPEECH names a folder with
/// copies made for the test (never point it at ~/.rayee):
///   speech.wav    16 kHz mono speech ending in the words "purple elephant"
///   models/       a copy of ~/.rayee/whisperkit_models with Whisper small
/// From the command line: TEST_RUNNER_RAYEE_REAL_SPEECH=/path xcodebuild test -only-testing:RayeeTests/RealSpeechTests/<test> …
/// Run the "offline" tests one at a time: they cut off the network for the rest of the process.
final class RealSpeechTests: XCTestCase {
    private let model = "openai_whisper-small"

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["RAYEE_REAL_SPEECH"] else {
            throw XCTSkip("Set RAYEE_REAL_SPEECH to run the real speech models")
        }
        XCTAssertFalse(path.contains("/.rayee"))
        return URL(fileURLWithPath: path)
    }

    private func speech(_ name: String = "speech.wav") throws -> [Float] {
        let file = try AVAudioFile(forReading: try folder().appendingPathComponent(name))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        XCTAssertEqual(buffer.format.sampleRate, 16_000)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// Adds a line to results.txt in the test folder, for a person to read
    private func report(_ line: String) throws {
        let url = try folder().appendingPathComponent("results.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try (old + line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Notes every web request made through URLSession.shared, which starts all of WhisperKit's downloads.
    private final class RequestLog: URLProtocol {
        nonisolated(unsafe) static var urls: [String] = []
        override class func canInit(with request: URLRequest) -> Bool {
            urls.append(request.url?.absoluteString ?? "?")
            return false
        }
    }

    /// macOS itself then refuses this process any internet connection, for good.
    private func cutOffNetwork() async throws {
        typealias SandboxInit = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_init"))
        let applied = unsafeBitCast(symbol, to: SandboxInit.self)("(version 1)(allow default)(deny network*)", 0, nil)
        XCTAssertEqual(applied, 0)
        do {
            _ = try await URLSession(configuration: .ephemeral).data(from: URL(string: "https://huggingface.co")!)
            XCTFail("The network is still reachable, so this test would prove nothing")
        } catch {}
    }

    @MainActor
    private func load(from base: URL) async -> (manager: WhisperKitManager, downloads: [String]) {
        URLProtocol.registerClass(RequestLog.self)
        RequestLog.urls = []
        let files = SpeechModelFiles(base: base)
        var downloads: [String] = []
        let manager = WhisperKitManager(files: files) { name, repairing in
            downloads.append(repairing ? "repair" : "download")
            try await WhisperKitModelManager.fetch(name, into: files, repairing: repairing) { _ in }
        }
        await manager.loadModel(model)
        return (manager, downloads)
    }

    @MainActor
    func testOfflineACompleteModelLoadsWithNoRequests() async throws {
        let base = try folder().appendingPathComponent("models")
        try await cutOffNetwork()
        let (manager, downloads) = await load(from: base)
        XCTAssertTrue(manager.isLoaded, manager.loadError ?? "")
        XCTAssertEqual(downloads, [])
        XCTAssertEqual(RequestLog.urls, [])

        for vocabulary in [[], ["Rayee", "Hyderabad"]] {
            let heard = try await manager.transcribe(audioBuffer: try speech(), vocabulary: vocabulary)
            try report("Whisper heard, words \(vocabulary): \(heard.text)")
            XCTAssertEqual(heard.model, model)
            XCTAssertTrue(heard.text.lowercased().contains("purple elephant"), heard.text)
        }
        // The log does notice when something is asked for
        _ = try? await WhisperKitModelManager.fetch("openai_whisper-tiny", into: SpeechModelFiles(
            base: base.appendingPathComponent("none")), repairing: false) { _ in }
        XCTAssertFalse(RequestLog.urls.isEmpty)
    }

    @MainActor
    func testOfflineAMissingPartFailsAndKeepsTheRest() async throws {
        let base = try folder().appendingPathComponent("models-without-tokenizer")
        try await cutOffNetwork()
        let (manager, downloads) = await load(from: base)
        XCTAssertFalse(manager.isLoaded)
        XCTAssertFalse(manager.isLoading)
        XCTAssertNotNil(manager.loadError)
        XCTAssertEqual(downloads, ["download"])
        XCTAssertTrue(SpeechModelFiles(base: base).isModelComplete(model))
        try report("Offline with a part missing: \(manager.loadError ?? "")")
    }

    /// Needs the internet: downloads about 3 MB.
    @MainActor
    func testOnlineAMissingOrDamagedPartIsFetched() async throws {
        let base = try folder().appendingPathComponent("models-to-repair")
        let files = SpeechModelFiles(base: base)
        let tokenizer = files.tokenizerFolder(for: model).appendingPathComponent("tokenizer.json")
        try FileManager.default.removeItem(at: tokenizer)
        let missing = await load(from: base)
        XCTAssertTrue(missing.manager.isLoaded, missing.manager.loadError ?? "")
        XCTAssertEqual(missing.downloads, ["download"])

        try Data("{ cut".utf8).write(to: tokenizer)
        let damaged = await load(from: base)
        XCTAssertTrue(damaged.manager.isLoaded, damaged.manager.loadError ?? "")
        XCTAssertEqual(damaged.downloads, ["repair"])
    }

    // MARK: - Apple's recognizer

    private let language = "en-IN"

    /// Gives back the language this test app reserved
    override func tearDown() async throws {
        guard ProcessInfo.processInfo.environment["RAYEE_REAL_SPEECH"] != nil else { return }
        for locale in await AssetInventory.reservedLocales { await AssetInventory.release(reservedLocale: locale) }
    }

    /// Feeds audio the way the microphone does. `speed` 1 is real time.
    private func listen(_ samples: [Float], use: AppleSpeechUse, speed: Double) async throws
        -> (result: AppleSpeechResult, firstWords: Double?, finishing: Double) {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let transcriber = LiveTranscriber(languageIdentifier: language, use: use)
        let start = Date()
        nonisolated(unsafe) var firstWords: Double?
        transcriber.onTranscript = { if firstWords == nil, !$0.isEmpty { firstWords = Date().timeIntervalSince(start) } }
        transcriber.start()
        for offset in stride(from: 0, to: samples.count, by: 1_600) {
            let part = Array(samples[offset..<min(offset + 1_600, samples.count)])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.count))!
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(from: part, count: part.count)
            transcriber.append(buffer)
            try await Task.sleep(for: .seconds(0.1 / speed))
        }
        let stopped = Date()
        let result = await transcriber.finish(timeout: Config.appleFinishTimeout)
        return (result, firstWords, Date().timeIntervalSince(stopped))
    }

    func testAppleKeepsTheLastWords() async throws {
        await LivePreviewPreparer.shared.warmUp(languageIdentifier: language)
        let samples = try speech()
        for use in [AppleSpeechUse.preview, .dictation(showsWords: true), .dictation(showsWords: false)] {
            let heard = try await listen(samples, use: use, speed: 1)
            try report("Apple \(use), first words \(heard.firstWords ?? -1) s, finished in \(heard.finishing) s: \(heard.result)")
            guard case .complete(let text) = heard.result else { return XCTFail("\(heard.result)") }
            XCTAssertTrue(text.lowercased().contains("purple elephant"), text)
            XCTAssertTrue(text.lowercased().contains("please move"), text)
            if use.showsWords { XCTAssertNotNil(heard.firstWords) }
        }
    }

    func testAppleReadsARecording() async throws {
        let start = Date()
        let text = try await LiveTranscriber.transcribe(try speech(), languageIdentifier: language)
        try report("Apple, recorded audio, \(Date().timeIntervalSince(start)) s: \(text)")
        XCTAssertTrue(text.lowercased().contains("purple elephant"), text)
    }

    /// Dictations made before Whisper is loaded, while it loads, and once it's there.
    @MainActor
    func testAppleFillsInUntilWhisperIsLoaded() async throws {
        let files = SpeechModelFiles(base: try folder().appendingPathComponent("models"))
        let manager = WhisperKitManager(files: files) { _, _ in XCTFail("nothing to download") }
        let samples = try speech()
        let language = language
        func dictate() async throws -> SpeechText {
            try await DictationTranscription(
                choice: .whisper(model),
                whisper: { try await manager.transcribe(audioBuffer: samples, vocabulary: []) },
                appleLive: nil,
                appleRecorded: { try await LiveTranscriber.transcribe(samples, languageIdentifier: language) }
            ).run()
        }
        let before = try await dictate()
        let loading = Task { await manager.loadModel(model) }
        while !manager.isLoading { await Task.yield() }
        let during = try await dictate()
        XCTAssertTrue(manager.isLoading, "Whisper loaded too fast for this test to mean anything")
        await loading.value
        let after = try await dictate()
        for (name, heard) in [("not loaded", before), ("loading", during), ("loaded", after)] {
            try report("Whisper \(name): written by \(heard.model): \(heard.text)")
            XCTAssertTrue(heard.text.lowercased().contains("purple elephant"), heard.text)
        }
        XCTAssertEqual([before.model, during.model, after.model], ["apple", "apple", model])
    }
}
