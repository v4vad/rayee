import XCTest
@testable import Rayee

/// Which model is in memory and when, tried with made-up models.
@MainActor
final class SpeechModelManagerTests: XCTestCase {
    private var files: SpeechModelFiles!
    /// Models in memory now, and the most there ever were at once
    private var inMemory: [String] = []
    private var mostInMemory = 0
    private var loads: [String] = []
    /// Models whose loading waits until the test lets it finish
    private var held: [String: CheckedContinuation<Void, Never>] = [:]
    private var slowModels: Set<String> = []
    private var failingModels: Set<String> = []
    private var downloads: [String] = []

    private let parakeet = "parakeet-ultra"
    private let small = "openai_whisper-small"

    private struct Broken: Error {}

    private final class FakeModel: LoadedSpeechModel {
        let onClose: () async -> Void
        var words = "hello"
        var hold: (() async -> Void)?
        init(onClose: @escaping () async -> Void) { self.onClose = onClose }
        func transcribe(_ audio: [Float], vocabulary: [String]) async throws -> String { await hold?(); return words }
        func close() async { await onClose() }
    }
    private var lastModel: FakeModel?

    override func setUp() async throws {
        files = SpeechModelFiles(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("rayee-manager-\(UUID().uuidString)"))
        for name in [parakeet, small] { try writeComplete(name) }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: files.root)
    }

    private func writeComplete(_ name: String) throws {
        let required = FluidAudioModel(rawValue: name)?.requiredFiles ?? SpeechModelFiles.requiredModelFiles
        var all = required.map { files.modelFolder(name).appendingPathComponent($0) }
        if FluidAudioModel(rawValue: name) == nil {
            all += SpeechModelFiles.requiredTokenizerFiles.map { files.tokenizerFolder(for: name).appendingPathComponent($0) }
        }
        for file in all {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
    }

    private func makeManager(restAfter: TimeInterval = 60) -> SpeechModelManager {
        SpeechModelManager(
            files: files, restAfter: restAfter,
            download: { @MainActor name, _ in self.downloads.append(name) },
            load: { @MainActor name, _ in try await self.load(name) })
    }

    private func load(_ name: String) async throws -> any LoadedSpeechModel {
        loads.append(name)
        inMemory.append(name)   // A model takes memory from the moment it starts loading
        mostInMemory = max(mostInMemory, inMemory.count)
        if slowModels.contains(name) { await withCheckedContinuation { held[name] = $0 } }
        let model = FakeModel { @MainActor in self.inMemory.removeAll { $0 == name } }
        if failingModels.contains(name) { await model.close(); throw Broken() }
        lastModel = model
        return model
    }

    /// Gives other tasks a chance until something is true, for at most 2 seconds
    private func eventually(_ what: String, line: UInt = #line, _ isTrue: () -> Bool) async {
        for _ in 0..<400 where !isTrue() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isTrue(), what, line: line)
    }

    private func finishLoading(_ name: String) { held.removeValue(forKey: name)?.resume() }

    // MARK: - One model at a time

    func testSwitchingLetsTheOldModelGoBeforeTheNewOneLoads() async {
        let manager = makeManager()
        await manager.loadModel(small)
        await manager.loadModel(parakeet)
        XCTAssertEqual(manager.phase, .loaded)
        XCTAssertEqual(inMemory, [parakeet])
        XCTAssertEqual(mostInMemory, 1)
    }

    func testSwitchingDuringALoadNeverLeavesTwoLoaded() async {
        let manager = makeManager()
        slowModels = [small]
        let first = Task { await manager.loadModel(self.small) }
        await eventually("small starts loading") { held[small] != nil }

        let second = Task { await manager.loadModel(self.parakeet) }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(loads, [small], "Parakeet must wait until the load that can't be stopped is over")

        finishLoading(small)
        await first.value
        await second.value
        XCTAssertEqual(manager.phase, .loaded)
        XCTAssertEqual(inMemory, [parakeet])
        XCTAssertEqual(mostInMemory, 1)
    }

    func testChoosingAppleDuringALoadLeavesNothingLoaded() async {
        let manager = makeManager()
        slowModels = [parakeet]
        let loading = Task { await manager.loadModel(self.parakeet) }
        await eventually("Parakeet starts loading") { held[parakeet] != nil }
        manager.unload()
        finishLoading(parakeet)
        await loading.value
        await eventually("nothing in memory") { inMemory.isEmpty }
        XCTAssertEqual(manager.phase, .none)
        let isLoaded = await manager.isLoaded(within: 0)
        XCTAssertFalse(isLoaded)
    }

    func testSwitchingWaitsForTheDictationBeingWritten() async throws {
        let manager = makeManager()
        await manager.loadModel(small)
        var release: CheckedContinuation<Void, Never>?
        lastModel?.hold = { @MainActor in await withCheckedContinuation { release = $0 } }
        let writing = Task { try await manager.transcribe([], vocabulary: []) }
        await eventually("writing") { release != nil }
        let switching = Task { await manager.loadModel(self.parakeet) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(inMemory, [small])
        release?.resume()
        let heard = try await writing.value
        XCTAssertEqual(heard, SpeechText(text: "hello", model: small))
        await switching.value
        XCTAssertEqual(inMemory, [parakeet])
        XCTAssertEqual(mostInMemory, 1)
    }

    // MARK: - Resting

    func testAnUnusedModelLeavesMemoryAndCountsAsReady() async {
        let manager = makeManager(restAfter: 0.05)
        await manager.loadModel(parakeet)
        await eventually("resting") { manager.phase == .resting }
        await eventually("memory is free") { inMemory.isEmpty }
        XCTAssertEqual(SpeechModelReadiness(choice: .downloaded(parakeet), model: manager.phase, apple: .needsDownload),
                       .init(isReady: true, isLoading: false))
    }

    func testAModelIsKeptDuringADictationHoweverLong() async throws {
        let manager = makeManager(restAfter: 0.05)
        manager.dictationStarted()
        await manager.loadModel(parakeet)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(manager.phase, .loaded)
        manager.dictationEnded()
        XCTAssertEqual(manager.phase, .loaded, "the wait starts when the dictation ends")
        await eventually("resting") { manager.phase == .resting }
    }

    func testARecordingBringsTheModelBackQuietly() async {
        let manager = makeManager(restAfter: 0.05)
        await manager.loadModel(parakeet)
        await eventually("resting") { manager.phase == .resting }
        slowModels = [parakeet]
        manager.dictationStarted()
        XCTAssertEqual(manager.phase, .waking)
        await eventually("loading again") { held[parakeet] != nil }
        XCTAssertEqual(SpeechModelReadiness(choice: .downloaded(parakeet), model: manager.phase, apple: .ready),
                       .init(isReady: true, isLoading: false))
        finishLoading(parakeet)
        let isLoaded = await manager.isLoaded(within: 1)
        XCTAssertTrue(isLoaded)
        XCTAssertEqual(manager.phase, .loaded)
        XCTAssertEqual(loads, [parakeet, parakeet])
    }

    func testAModelThatCannotComeBackIsShownAsFailed() async {
        let manager = makeManager(restAfter: 0.05)
        await manager.loadModel(parakeet)
        await eventually("resting") { manager.phase == .resting }
        failingModels = [parakeet]
        manager.dictationStarted()
        await eventually("failed") { if case .failed = manager.phase { true } else { false } }
    }

    func testARecordingLoadsNothingWhenNoModelIsWanted() async throws {
        let manager = makeManager()
        manager.dictationStarted()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(loads, [])
        XCTAssertEqual(manager.phase, .none)
    }

    // MARK: - Waiting for a model at the end of a recording

    func testTheWaitForASlowModelIsShortAndItsLoadGoesOn() async {
        let manager = makeManager()
        slowModels = [parakeet]
        let loading = Task { await manager.loadModel(self.parakeet) }
        await eventually("loading") { held[parakeet] != nil }
        let start = Date()
        let isLoaded = await manager.isLoaded(within: 0.2)
        XCTAssertFalse(isLoaded)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.19)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.9)
        finishLoading(parakeet)
        await loading.value
        XCTAssertEqual(manager.phase, .loaded, "ready for the next dictation")
    }

    func testAMissingModelIsDownloadedBeforeLoading() async throws {
        try FileManager.default.removeItem(at: files.modelFolder(parakeet).appendingPathComponent("parakeet_vocab.json"))
        let manager = makeManager()
        await manager.loadModel(parakeet)
        XCTAssertEqual(downloads, [parakeet])
        XCTAssertEqual(loads, [], "a download that brought nothing leaves nothing to load")
        guard case .failed = manager.phase else { return XCTFail("\(manager.phase)") }
    }

    // MARK: - Dictionary words for Whisper

    func testVocabularyPrompt() {
        XCTAssertEqual(WhisperSpeechModel.vocabularyPrompt(["Karthik", "Rayee", "Telugu"]), "Karthik, Rayee, Telugu")
        XCTAssertNil(WhisperSpeechModel.vocabularyPrompt([]))
    }
}
