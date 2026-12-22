import XCTest
import AVFoundation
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
}
