import XCTest
import AVFoundation
import Speech
@testable import Rayee

/// Runs the real speech models on real audio. Skipped unless RAYEE_REAL_SPEECH names a folder with
/// copies made for the test (never point it at ~/.rayee):
///   speech.wav           16 kHz mono speech with "please move", ending in the words "purple elephant"
///   whisperkit_models/   a copy of ~/.rayee/whisperkit_models with Whisper small
///   fluidaudio_models/   filled by testOnlineParakeetDownloadsAndResumes, which the other Parakeet tests need
/// From the command line: TEST_RUNNER_RAYEE_REAL_SPEECH=/path xcodebuild test -only-testing:RayeeTests/RealSpeechTests/<test> …
/// Run the "offline" tests one at a time: they cut off the network for the rest of the process.
final class RealSpeechTests: XCTestCase {
    private let model = "openai_whisper-small"
    private let parakeet = "parakeet-ultra"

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

    /// The app's own manager and download code, on the test folder
    @MainActor
    private func makeManager(_ root: URL, restAfter: TimeInterval = 900, onDownload: @escaping (String) -> Void = { _ in })
        -> SpeechModelManager {
        let files = SpeechModelFiles(root: root)
        return SpeechModelManager(files: files, restAfter: restAfter, download: { name, repairing in
            onDownload(repairing ? "repair" : "download")
            try await SpeechModelLibrary.download(name, into: files, repairing: repairing) { _ in }
        })
    }

    @MainActor
    private func load(_ name: String, from root: URL) async -> (manager: SpeechModelManager, downloads: [String]) {
        URLProtocol.registerClass(RequestLog.self)
        RequestLog.urls = []
        var downloads: [String] = []
        let manager = makeManager(root) { downloads.append($0) }
        await manager.loadModel(name)
        return (manager, downloads)
    }

    @MainActor
    func testOfflineCompleteModelsLoadWithNoRequests() async throws {
        try await cutOffNetwork()
        for name in [model, parakeet] {
            let (manager, downloads) = await load(name, from: try folder())
            XCTAssertEqual(manager.phase, .loaded)
            XCTAssertEqual(downloads, [])
            XCTAssertEqual(RequestLog.urls, [])
            for vocabulary in [[], ["Rayee", "Hyderabad"]] {
                let heard = try await manager.transcribe(try speech(), vocabulary: vocabulary)
                try report("Offline, \(name), words \(vocabulary): \(heard.text)")
                XCTAssertEqual(heard.model, name)
                XCTAssertTrue(heard.text.lowercased().contains("purple elephant"), heard.text)
            }
            manager.unload()
        }
        // The log does notice when something is asked for
        try? await WhisperSpeechModel.download("openai_whisper-tiny", into: SpeechModelFiles(
            root: try folder().appendingPathComponent("none")), repairing: false) { _ in }
        XCTAssertFalse(RequestLog.urls.isEmpty)
    }

    @MainActor
    func testOfflineAMissingPartFailsAndKeepsTheRest() async throws {
        let root = try folder().appendingPathComponent("without-tokenizer")
        try await cutOffNetwork()
        let (manager, downloads) = await load(model, from: root)
        guard case .failed(let message) = manager.phase else { return XCTFail("\(manager.phase)") }
        XCTAssertEqual(downloads, ["download"])
        XCTAssertTrue(SpeechModelFiles(root: root).isModelComplete(model))
        try report("Offline with a part missing: \(message)")
    }

    /// Needs the internet: downloads about 3 MB.
    @MainActor
    func testOnlineAMissingOrDamagedPartIsFetched() async throws {
        let root = try folder().appendingPathComponent("to-repair")
        let files = SpeechModelFiles(root: root)
        let tokenizer = files.tokenizerFolder(for: model).appendingPathComponent("tokenizer.json")
        try FileManager.default.removeItem(at: tokenizer)
        let missing = await load(model, from: root)
        XCTAssertEqual(missing.manager.phase, .loaded)
        XCTAssertEqual(missing.downloads, ["download"])

        try Data("{ cut".utf8).write(to: tokenizer)
        let damaged = await load(model, from: root)
        XCTAssertEqual(damaged.manager.phase, .loaded)
        XCTAssertEqual(damaged.downloads, ["repair"])
    }

    // MARK: - Parakeet

    /// Needs the internet: downloads 632 MB, stopping once partway, unless the model is already there.
    /// Then damages one small file and lets the app repair it.
    @MainActor
    func testOnlineParakeetDownloadsAndResumes() async throws {
        let root = try folder()
        let files = SpeechModelFiles(root: root)
        nonisolated(unsafe) var progress: [Double] = []
        if !files.isComplete(parakeet) {
            let name = parakeet
            let first = Task { try await SpeechModelLibrary.download(name, into: files, repairing: false) { progress.append($0) } }
            while (progress.last ?? 0) < 0.1 { try await Task.sleep(for: .milliseconds(20)) }
            first.cancel()
            _ = await first.result
            XCTAssertFalse(files.isComplete(parakeet), "a stopped download counts as missing")
            progress = []
            try await SpeechModelLibrary.download(name, into: files, repairing: false) { progress.append($0) }
            try report("Resumed at \(progress.first { $0 > 0 } ?? -1), ended at \(progress.last ?? -1)")
            XCTAssertEqual(progress, progress.sorted())
            XCTAssertEqual(progress.last ?? 0, 1, accuracy: 0.01)
        }
        XCTAssertTrue(files.isComplete(parakeet))

        // Same size, wrong contents: the library itself wouldn't notice
        let vocabulary = files.modelFolder(parakeet).appendingPathComponent("parakeet_vocab.json")
        let good = try Data(contentsOf: vocabulary)
        try Data(repeating: 0x20, count: good.count).write(to: vocabulary)
        let repaired = await load(parakeet, from: root)
        XCTAssertEqual(repaired.manager.phase, .loaded)
        XCTAssertEqual(repaired.downloads, ["repair"])
        XCTAssertEqual(try Data(contentsOf: vocabulary), good)
    }

    /// Ordinary and Neural Engine memory of this process, in MB, as macOS's own `footprint` tool sees it
    private func memory() throws -> String {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
        tool.arguments = ["\(ProcessInfo.processInfo.processIdentifier)"]
        let output = Pipe()
        tool.standardOutput = output
        try tool.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.components(separatedBy: .newlines)
            .filter { $0.contains("Footprint:") || $0.lowercased().contains("neural") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ")
    }

    /// Loads, dictates, rests, comes back and dictates again, with memory noted at each step.
    @MainActor
    func testModelsRestAndComeBack() async throws {
        let samples = try speech()
        try report("Memory before any model: \(try memory())")
        for name in [parakeet, model] {
            let manager = makeManager(try folder(), restAfter: 3)
            for round in 1...3 {
                let start = Date()
                if round == 1 { await manager.loadModel(name) } else { manager.dictationStarted() }
                let isLoaded = await manager.isLoaded(within: 60)
                let loading = Date().timeIntervalSince(start)
                XCTAssertTrue(isLoaded)
                let heard = try await manager.transcribe(samples, vocabulary: [])
                XCTAssertTrue(heard.text.lowercased().contains("purple elephant"), heard.text)
                let writing = Date().timeIntervalSince(start) - loading
                try report(String(format: "%@ round %d: loaded in %.2f s, wrote %.1f s of audio in %.2f s",
                                  name, round, loading, Double(samples.count) / 16_000, writing))
                try report("  loaded: \(try memory())")
                manager.dictationEnded()
                while manager.phase != .resting { try await Task.sleep(for: .milliseconds(50)) }
                try await Task.sleep(for: .seconds(1))
                try report("  resting: \(try memory())")
            }
        }
    }

    @MainActor
    func testParakeetHearsNothingInSilenceAndCopesWithShortAndLongAudio() async throws {
        let (manager, _) = await load(parakeet, from: try folder())
        let samples = try speech()
        var noise = SystemRandomNumberGenerator()
        for (what, audio) in [("nothing at all", []), ("5 s of silence", [Float](repeating: 0, count: 80_000)),
                              ("5 s of faint noise", (0..<80_000).map { _ in Float.random(in: -0.003...0.003, using: &noise) })] {
            let heard = try await manager.transcribe(audio, vocabulary: [])
            XCTAssertEqual(heard.text, "", what)
        }
        var long: [Float] = []
        while long.count < 120 * 16_000 { long += samples + [Float](repeating: 0, count: 8_000) }
        let times = long.count / (samples.count + 8_000)
        let heard = try await manager.transcribe(long, vocabulary: [])
        XCTAssertEqual(heard.text.lowercased().components(separatedBy: "purple elephant").count - 1, times, heard.text)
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

    /// Dictations made before Parakeet is loaded, while it loads, and once it's there.
    @MainActor
    func testAppleFillsInUntilTheModelIsLoaded() async throws {
        let manager = makeManager(try folder()) { _ in XCTFail("nothing to download") }
        let samples = try speech()
        let language = language
        func dictate() async throws -> SpeechText {
            try await DictationTranscription(
                choice: .downloaded(parakeet),
                modelIsLoaded: { await manager.isLoaded(within: $0) },
                model: { try await manager.transcribe(samples, vocabulary: []) },
                appleLive: nil,
                appleRecorded: { try await LiveTranscriber.transcribe(samples, languageIdentifier: language) }
            ).run()
        }
        let before = try await dictate()
        let loading = Task { await manager.loadModel(parakeet) }
        while manager.phase != .loading { await Task.yield() }
        let start = Date()
        let during = try await dictate()
        let took = Date().timeIntervalSince(start)
        let wasSlow = manager.phase == .loading
        await loading.value
        let after = try await dictate()
        for (name, heard) in [("not loaded", before), ("loading, slow \(wasSlow), \(took) s", during), ("loaded", after)] {
            try report("Parakeet \(name): written by \(heard.model): \(heard.text)")
            XCTAssertTrue(heard.text.lowercased().contains("purple elephant"), heard.text)
        }
        XCTAssertEqual(before.model, "apple")
        // Loading usually takes a fraction of a second, but up to 30 s when macOS has to prepare the model again
        XCTAssertEqual(during.model, wasSlow ? "apple" : parakeet)
        XCTAssertEqual(after.model, parakeet)
    }
}
