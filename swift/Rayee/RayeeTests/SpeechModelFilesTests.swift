import XCTest
@testable import Rayee

final class SpeechModelFilesTests: XCTestCase {
    private let model = "openai_whisper-small"
    private var files: SpeechModelFiles!

    override func setUpWithError() throws {
        files = SpeechModelFiles(base: FileManager.default.temporaryDirectory
            .appendingPathComponent("rayee-model-files-\(UUID().uuidString)"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: files.base)
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func writeCompleteModel() throws {
        for file in SpeechModelFiles.requiredModelFiles {
            try write("x", to: files.modelFolder(model).appendingPathComponent(file))
        }
        for file in SpeechModelFiles.requiredTokenizerFiles {
            try write("x", to: files.tokenizerFolder(for: model).appendingPathComponent(file))
        }
    }

    // MARK: - What counts as complete

    private func complete(_ sizes: [String: Int], notes: [String] = []) -> Bool {
        SpeechModelFiles.isComplete(required: ["a.bin", "weights/w.bin"], fileSizes: sizes, downloadNotes: notes)
    }

    func testAllFilesPresentIsComplete() {
        XCTAssertTrue(complete(["a.bin": 1, "weights/w.bin": 9],
                               notes: ["a.bin.metadata", "weights/w.bin.metadata"]))
    }

    func testAMissingOrEmptyFileIsNotComplete() {
        XCTAssertFalse(complete(["a.bin": 1]))
        XCTAssertFalse(complete(["a.bin": 1, "weights/w.bin": 0]))
        XCTAssertFalse(complete([:]))
    }

    func testADownloadStoppedPartwayThroughAnExtraFileIsNotComplete() {
        // Some models have extra parts; an unfinished one shows only in the downloader's notes
        XCTAssertFalse(complete(["a.bin": 1, "weights/w.bin": 9], notes: ["extra/p.bin.0abc12.incomplete"]))
        XCTAssertFalse(complete(["a.bin": 1, "weights/w.bin": 9], notes: ["extra/p.bin.metadata"]))
    }

    func testAnOldUnfinishedNoteDoesNotMatterOnceTheFileIsThere() {
        XCTAssertTrue(complete(["a.bin": 1, "weights/w.bin": 9], notes: ["weights/w.bin.0abc12.incomplete"]))
    }

    func testBothPartsAreNeededOnDisk() throws {
        XCTAssertFalse(files.isComplete(model))
        try writeCompleteModel()
        XCTAssertTrue(files.isComplete(model))
        XCTAssertEqual(files.completeModels(), [model])

        try FileManager.default.removeItem(at: files.tokenizerFolder(for: model).appendingPathComponent("tokenizer.json"))
        XCTAssertTrue(files.isModelComplete(model))
        XCTAssertFalse(files.isComplete(model))
        XCTAssertEqual(files.completeModels(), [])
    }

    func testEachModelUsesTheTokenizerWhisperKitLooksFor() {
        let expected = [
            "openai_whisper-small": "openai/whisper-small",
            "openai_whisper-small.en_217MB": "openai/whisper-small.en",
            "openai_whisper-tiny": "openai/whisper-tiny",
            "openai_whisper-large-v2_949MB": "openai/whisper-large-v2",
            "openai_whisper-large-v3-v20240930_turbo_632MB": "openai/whisper-large-v3",
            "distil-whisper_distil-large-v3_594MB": "openai/whisper-large-v3",
            "distil-whisper_distil-medium.en": "openai/whisper-medium.en",
        ]
        for (model, tokenizer) in expected {
            XCTAssertEqual(SpeechModelFiles.tokenizerRepo(for: model), tokenizer, model)
        }
    }

    // MARK: - Repair

    func testRepairForgetsOnlyDamagedFilesAndDeletesNothing() throws {
        // "hello" as Hugging Face fingerprints it: SHA-256 for big files, git's SHA-1 for small ones
        let sha256 = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let gitSHA1 = "b6fc4c620b67d95f953a5c1c1230aaab5db5a1b0"
        let folder = files.modelFolder(model)
        let notes = files.base.appendingPathComponent(
            "models/argmaxinc/whisperkit-coreml/.cache/huggingface/download/\(model)")
        for (name, text, fingerprint) in [("big.bin", "hello", sha256), ("small.json", "hello", gitSHA1),
                                          ("cut.bin", "hel", sha256), ("cut.json", "hel", gitSHA1)] {
            try write(text, to: folder.appendingPathComponent(name))
            try write("commit\n\(fingerprint)\n1.0\n", to: notes.appendingPathComponent("\(name).metadata"))
        }

        files.forgetDamagedFiles(of: model)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: notes.path).sorted(),
                       ["big.bin.metadata", "small.json.metadata"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 4)
    }

    // MARK: - Order of loading and downloading

    private struct Boom: Error, Equatable { let id: Int }

    /// Runs a plan and reports what it did, in order.
    private func run(complete: [Bool], loads: [Bool], downloadWorks: Bool = true) async -> (steps: [String], error: Error?) {
        var steps: [String] = []
        var complete = complete
        var loads = loads
        var loadNumber = 0
        let plan = SpeechModelLoadPlan<Int>(
            isComplete: { complete.removeFirst() },
            load: {
                steps.append("load")
                loadNumber += 1
                guard loads.removeFirst() else { throw Boom(id: loadNumber) }
                return 1
            },
            download: { repairing in
                steps.append(repairing ? "repair" : "download")
                if !downloadWorks { throw Boom(id: 100) }
            })
        do {
            _ = try await plan.run()
            return (steps, nil)
        } catch {
            return (steps, error)
        }
    }

    func testACompleteModelLoadsWithoutGoingOnline() async {
        let result = await run(complete: [true], loads: [true])
        XCTAssertEqual(result.steps, ["load"])
        XCTAssertNil(result.error)
    }

    func testAnIncompleteModelIsDownloadedFirst() async {
        let result = await run(complete: [false, true], loads: [true])
        XCTAssertEqual(result.steps, ["download", "load"])
        XCTAssertNil(result.error)
    }

    func testADownloadThatEndsWithPartsMissingIsAnError() async {
        let result = await run(complete: [false, false], loads: [])
        XCTAssertEqual(result.steps, ["download"])
        XCTAssertTrue(result.error is SpeechModelError)
    }

    func testAFailedLoadIsRepairedOnlyOnce() async {
        let repaired = await run(complete: [true], loads: [false, true])
        XCTAssertEqual(repaired.steps, ["load", "repair", "load"])
        XCTAssertNil(repaired.error)

        let hopeless = await run(complete: [true], loads: [false, false])
        XCTAssertEqual(hopeless.steps, ["load", "repair", "load"])
        XCTAssertEqual(hopeless.error as? Boom, Boom(id: 2))
    }

    func testARepairThatCannotGoOnlineReportsWhyTheModelDidNotLoad() async {
        let result = await run(complete: [true], loads: [false], downloadWorks: false)
        XCTAssertEqual(result.steps, ["load", "repair"])
        XCTAssertEqual(result.error as? Boom, Boom(id: 1))
    }

    // MARK: - Settings list

    func testModelsOnThisMacAreListedEvenIfNotOffered() {
        XCTAssertEqual(WhisperModelList.names(offered: ["base", "small"], onThisMac: ["small", "old-one"]),
                       ["base", "small", "old-one"])
    }

    func testRefreshingTheListKeepsDownloadsAndErrors() {
        let half = WKModelStatus.downloading(fractionCompleted: 0.5)
        XCTAssertEqual(WhisperModelList.status(previous: nil, isOnThisMac: true), .ready)
        XCTAssertEqual(WhisperModelList.status(previous: .ready, isOnThisMac: false), .notDownloaded)
        XCTAssertEqual(WhisperModelList.status(previous: half, isOnThisMac: true), half)
        XCTAssertEqual(WhisperModelList.status(previous: .error("x"), isOnThisMac: false), .error("x"))
        XCTAssertEqual(WhisperModelList.status(previous: .error("x"), isOnThisMac: true), .ready)
    }

    func testEachRowSaysWhereTheModelIs() {
        XCTAssertEqual(WKModelInfo(id: "a", status: .ready, sizeMB: 1).locationText, "On this Mac")
        XCTAssertEqual(WKModelInfo(id: "a", status: .notDownloaded, sizeMB: 1).locationText, "Needs downloading")
    }
}
