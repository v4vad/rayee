import XCTest
@testable import Rayee

final class SpeechModelFilesTests: XCTestCase {
    private let model = "openai_whisper-small"
    private var files: SpeechModelFiles!

    override func setUpWithError() throws {
        files = SpeechModelFiles(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("rayee-model-files-\(UUID().uuidString)"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: files.root)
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
        XCTAssertFalse(complete(["a.bin": 1, "weights/w.bin": 9], notes: ["extra/p.bin.partial"]))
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

    func testParakeetIsCompleteOnlyWithEveryFile() throws {
        let parakeet = "parakeet-ultra"
        let folder = files.modelFolder(parakeet)
        XCTAssertEqual(folder.path, files.root.path + "/fluidaudio_models/parakeet-ultra")
        XCTAssertFalse(files.isComplete(parakeet))
        let required = try XCTUnwrap(FluidAudioModel(rawValue: parakeet)).requiredFiles
        for file in required { try write("x", to: folder.appendingPathComponent(file)) }
        XCTAssertTrue(files.isComplete(parakeet))
        XCTAssertEqual(files.completeModels(), [parakeet])

        // The library leaves the big file as "weight.bin.partial" when a download stops
        for file in required {
            let whole = folder.appendingPathComponent(file)
            try FileManager.default.moveItem(at: whole, to: whole.appendingPathExtension("partial"))
            XCTAssertFalse(files.isComplete(parakeet), file)
            try FileManager.default.moveItem(at: whole.appendingPathExtension("partial"), to: whole)
        }
        XCTAssertTrue(files.isComplete(parakeet))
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
        let notes = files.whisperBase.appendingPathComponent(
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

    func testRepairRemovesOnlyDamagedParakeetFiles() throws {
        let sha256 = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"   // "hello"
        let folder = files.modelFolder("parakeet-ultra")
        for (name, text) in [("good.bin", "hello"), ("cut.bin", "hellx"), ("unknown.bin", "mine")] {
            try write(text, to: folder.appendingPathComponent(name))
        }
        files.removeDamagedFiles(of: "parakeet-ultra", fingerprints: ["good.bin": sha256, "cut.bin": sha256, "gone.bin": sha256])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["good.bin", "unknown.bin"])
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
        XCTAssertEqual(SpeechModelList.names(offeredWhisper: ["base", "small"], onThisMac: ["small", "old-one"]),
                       ["parakeet-ultra", "base", "small", "old-one"])
    }

    func testRefreshingTheListKeepsDownloadsAndErrors() {
        let half = SpeechModelStatus.downloading(fractionCompleted: 0.5)
        XCTAssertEqual(SpeechModelList.status(previous: nil, isOnThisMac: true), .ready)
        XCTAssertEqual(SpeechModelList.status(previous: .ready, isOnThisMac: false), .notDownloaded)
        XCTAssertEqual(SpeechModelList.status(previous: half, isOnThisMac: true), half)
        XCTAssertEqual(SpeechModelList.status(previous: .error("x"), isOnThisMac: false), .error("x"))
        XCTAssertEqual(SpeechModelList.status(previous: .error("x"), isOnThisMac: true), .ready)
    }

    func testEachRowSaysWhereTheModelIs() {
        XCTAssertEqual(SpeechModelInfo(id: "a", status: .ready, sizeMB: 1).locationText, "On this Mac")
        XCTAssertEqual(SpeechModelInfo(id: "a", status: .notDownloaded, sizeMB: 1).locationText, "Needs downloading")
    }
}
