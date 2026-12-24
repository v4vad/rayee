import XCTest
import SQLite3
@testable import Rayee

final class HistoryManagerTests: XCTestCase {
    private var folder: URL!
    private var dbPath: URL { folder.appendingPathComponent("history.db") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("HistoryManagerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func waitForRows(_ history: HistoryManager, _ count: Int) {
        let loaded = expectation(for: NSPredicate { _, _ in history.transcriptions.count == count }, evaluatedWith: nil)
        wait(for: [loaded], timeout: 5)
    }

    /// A database written by v0.10.4, with one dictation the old AI clean-up changed.
    private func makeOldDatabase() {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE transcriptions (id TEXT PRIMARY KEY, text TEXT NOT NULL, timestamp REAL NOT NULL,
                model TEXT NOT NULL, original_text TEXT, transformations_applied TEXT);
            INSERT INTO transcriptions VALUES
                ('\(UUID().uuidString)', 'Hello there.', 1000, 'small', 'um hello there', 'smart_dictation');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
    }

    func testOldCleanedUpDictationsKeepTheirOriginal() {
        makeOldDatabase()
        let history = HistoryManager(dbPath: dbPath)
        waitForRows(history, 1)
        XCTAssertEqual(history.transcriptions.first?.text, "Hello there.")
        XCTAssertEqual(history.transcriptions.first?.originalText, "um hello there")
        XCTAssertEqual(history.transcriptions.first?.wasTransformed, true)
    }

    func testNewDictationsSaveNextToOldOnes() {
        makeOldDatabase()
        let history = HistoryManager(dbPath: dbPath)
        waitForRows(history, 1)
        history.saveTranscription(text: "New one.", model: "small")
        waitForRows(history, 2)

        let reopened = HistoryManager(dbPath: dbPath)
        waitForRows(reopened, 2)
        XCTAssertEqual(reopened.transcriptions.map(\.text), ["New one.", "Hello there."])
        XCTAssertEqual(reopened.transcriptions.map(\.wasTransformed), [false, true])
    }

    // MARK: - The newest dictation

    func testTheNewestIsFoundAfterARestartAndWhileSearching() {
        let history = HistoryManager(dbPath: dbPath)
        XCTAssertNil(history.newest)
        history.saveTranscription(text: "Apples.", model: "small")
        history.saveTranscription(text: "Pears.", model: "small")
        XCTAssertEqual(history.newest?.text, "Pears.")

        let reopened = HistoryManager(dbPath: dbPath)
        XCTAssertEqual(reopened.newest?.text, "Pears.")
        reopened.performSearch(query: "Apples")
        waitForRows(reopened, 1)
        XCTAssertEqual(reopened.newest?.text, "Pears.")
        reopened.saveTranscription(text: "Plums.", model: "small")
        XCTAssertEqual(reopened.newest?.text, "Plums.")
        XCTAssertEqual(reopened.transcriptions.map(\.text), ["Apples."])
    }

    // MARK: - Correcting a word

    func testCorrectingADictationSavesItAndKeepsTheOriginal() throws {
        makeOldDatabase()
        let history = HistoryManager(dbPath: dbPath)
        waitForRows(history, 1)
        history.saveTranscription(text: "Say hello.", model: "small")
        let old = try XCTUnwrap(history.transcriptions.last)

        history.correct(old, with: WordCorrections(["hello": "Goodbye"]))
        XCTAssertEqual(history.transcriptions.map(\.text), ["Say hello.", "Goodbye there."], "only that dictation")
        XCTAssertEqual(history.transcriptions.last?.originalText, "um hello there")
        history.correct(try XCTUnwrap(history.newest), with: WordCorrections(["hello": "hi"]))
        XCTAssertEqual(history.newest?.text, "Say hi.")

        let reopened = HistoryManager(dbPath: dbPath)
        waitForRows(reopened, 2)
        XCTAssertEqual(reopened.transcriptions, history.transcriptions)
    }

    // MARK: - Deleting and undo

    func testUndoBringsBackEverythingAboutADictation() throws {
        makeOldDatabase()
        let history = HistoryManager(dbPath: dbPath)
        waitForRows(history, 1)
        history.saveTranscription(text: "New one.", model: "small")
        let before = history.transcriptions

        history.deleteTranscriptions(ids: Set(before.map(\.id)))
        XCTAssertNil(history.newest)
        XCTAssertEqual(HistoryManager(dbPath: dbPath).newest, nil, "deleted from the file at once")
        history.undoDelete()
        waitForRows(history, 2)
        XCTAssertEqual(history.transcriptions.map(\.id), before.map(\.id))
        XCTAssertEqual(history.transcriptions.last?.originalText, "um hello there")
        XCTAssertEqual(history.newest?.text, "New one.")
        XCTAssertTrue(history.recentlyDeleted.isEmpty)
    }

    func testAForgottenDeletionStaysDeleted() {
        let history = HistoryManager(dbPath: dbPath)
        history.saveTranscription(text: "Gone.", model: "small")
        history.deleteTranscriptions(ids: [history.newest!.id])
        history.forgetDeleted()
        history.undoDelete()
        XCTAssertNil(history.newest)
    }

    func testClearingEverythingCannotBeUndone() {
        let history = HistoryManager(dbPath: dbPath)
        history.saveTranscription(text: "One.", model: "small")
        history.saveTranscription(text: "Two.", model: "small")
        history.deleteTranscriptions(ids: [history.newest!.id])
        history.clearAllHistory()
        history.undoDelete()
        XCTAssertNil(history.newest)
        XCTAssertTrue(history.transcriptions.isEmpty)
    }

    func testPagesFollowOnAfterADeletionWithoutGapsOrRepeats() {
        let writer = HistoryManager(dbPath: dbPath)
        for n in 1...120 { writer.saveTranscription(text: "Number \(n).", model: "small") }
        let history = HistoryManager(dbPath: dbPath)
        waitForRows(history, 50)
        history.deleteTranscriptions(ids: [history.transcriptions[10].id])
        waitForRows(history, 99)
        history.loadNextPage()
        waitForRows(history, 119)
        XCTAssertEqual(Set(history.transcriptions.map(\.id)).count, 119)
        XCTAssertFalse(history.hasMorePages)
    }
}
