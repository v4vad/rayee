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
}
