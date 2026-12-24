//
//  HistoryManager.swift
//  Rayee
//
//  Manages transcription history storage using SQLite.
//  Stores all past transcriptions locally so they persist between app launches.
//

import Foundation
import SQLite3

// SQLite destructor constant - tells SQLite to copy strings immediately
// because Swift strings are temporary and may be deallocated
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// Manages reading and writing transcription history to a local database
// Use it from the main thread; pages are read in the background.
class HistoryManager: ObservableObject {
    // Singleton instance - one shared history manager for the whole app
    static let shared = HistoryManager()

    // Published so views can react to history changes
    @Published var transcriptions: [TranscriptionRecord] = []

    /// The newest dictation of all, whatever the list is showing (it may be filtered by a search)
    @Published private(set) var newest: TranscriptionRecord?

    /// Dictations just deleted, which can still be brought back. They are only kept here, in memory
    @Published private(set) var recentlyDeleted: [TranscriptionRecord] = []

    // SQLite database connection
    private var db: OpaquePointer?

    // Path to the database file
    private let dbPath: URL

    // Pagination
    private let pageSize = 50
    @Published var hasMorePages = true
    @Published var isLoadingMore = false
    private var currentSearchQuery = ""
    // Goes up whenever the list is reset, so a page that finishes late can tell it is out of date (main thread only)
    private var generation = 0
    @Published var totalCount: Int = 0

    /// ~/.rayee/history.db, or a throwaway file in unit tests so they never open the user's history
    private static var defaultPath: URL {
        if Config.isRunningTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("rayee-tests-\(UUID().uuidString)/history.db")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".rayee/history.db")
    }

    init(dbPath: URL = HistoryManager.defaultPath) {
        self.dbPath = dbPath

        // Create the folder if it doesn't exist
        try? FileManager.default.createDirectory(
            at: dbPath.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Open database connection, create table, and run migrations
        openDatabase()
        createTable()
        migrateAddTransformColumns()

        newest = fetchNewest()
        loadNextPage()
        refreshTotalCount()
    }

    deinit {
        // Close database connection when the manager is destroyed
        sqlite3_close(db)
    }

    // MARK: - Public Methods

    /// Save a new transcription to history
    /// - Parameters:
    ///   - text: The transcribed text
    ///   - model: The ID of the speech model that wrote it
    func saveTranscription(text: String, model: String) {
        let record = TranscriptionRecord(text: text, modelUsed: model)
        guard insert(record) else { return }
        // Only prepend to in-memory array when not searching
        if currentSearchQuery.isEmpty { transcriptions.insert(record, at: 0) }
        totalCount += 1
        newest = fetchNewest()
    }

    /// Search transcriptions by querying the database directly
    /// - Parameter query: The search text to look for (empty string returns all)
    func performSearch(query: String) {
        generation += 1
        currentSearchQuery = query
        isLoadingMore = false
        hasMorePages = true
        transcriptions.removeAll()
        loadNextPage()
        refreshTotalCount()
    }

    /// Deletes dictations from the database at once. Until `forgetDeleted`, `undoDelete` brings them back.
    func deleteTranscriptions(ids: Set<UUID>) {
        for record in transcriptions where ids.contains(record.id) {
            guard run("DELETE FROM transcriptions WHERE id = ?;", bind: {
                sqlite3_bind_text($0, 1, record.id.uuidString, -1, SQLITE_TRANSIENT)
            }) else { continue }
            recentlyDeleted.append(record)
            transcriptions.removeAll { $0.id == record.id }
            totalCount -= 1
        }
        newest = fetchNewest()
        if isLoadingMore {
            reload()   // The page being read now may start in the wrong place
        } else {
            loadNextPage()   // The list may have become too short to scroll to the next page
        }
    }

    /// Puts words right in the saved text of one dictation. The original text of old dictations stays as it is.
    func correct(_ record: TranscriptionRecord, with corrections: WordCorrections) {
        let text = corrections.apply(to: record.text)
        guard text != record.text, run("UPDATE transcriptions SET text = ? WHERE id = ?;", bind: {
            sqlite3_bind_text($0, 1, text, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text($0, 2, record.id.uuidString, -1, SQLITE_TRANSIENT)
        }) else { return }
        if let index = transcriptions.firstIndex(where: { $0.id == record.id }) {
            transcriptions[index] = TranscriptionRecord(
                id: record.id, text: text, timestamp: record.timestamp, modelUsed: record.modelUsed,
                originalText: record.originalText, transformationsApplied: record.transformationsApplied)
        }
        newest = fetchNewest()
        if isLoadingMore { reload() }   // The page being read now may still have the old text
    }

    /// Puts the dictations deleted last back where they were.
    func undoDelete() {
        let restored = recentlyDeleted.filter(insert)
        recentlyDeleted.removeAll { record in restored.contains { $0.id == record.id } }
        totalCount += restored.count
        newest = fetchNewest()
        reload(adding: restored.count)
    }

    /// From now on the deleted dictations are gone for good.
    func forgetDeleted() {
        if !recentlyDeleted.isEmpty { recentlyDeleted = [] }
    }

    /// Delete all transcription history
    func clearAllHistory() {
        guard run("DELETE FROM transcriptions;") else { return }
        generation += 1
        isLoadingMore = false
        transcriptions.removeAll()
        hasMorePages = false
        currentSearchQuery = ""
        totalCount = 0
        newest = nil
        recentlyDeleted = []
    }

    /// Get the total count of transcriptions in history
    var count: Int {
        return totalCount
    }

    // MARK: - Private Methods

    /// Runs one statement that returns no rows. Returns whether it worked.
    private func run(_ sql: String, bind: (OpaquePointer?) -> Void = { _ in }) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        bind(statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            print("History database error: \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        return true
    }

    private func insert(_ record: TranscriptionRecord) -> Bool {
        run("""
            INSERT INTO transcriptions (id, text, timestamp, model, original_text, transformations_applied)
            VALUES (?, ?, ?, ?, ?, ?);
            """) { statement in
            sqlite3_bind_text(statement, 1, record.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(statement, 2, record.text, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(statement, 3, record.timestamp.timeIntervalSince1970)
            sqlite3_bind_text(statement, 4, record.modelUsed, -1, SQLITE_TRANSIENT)
            // Binding nil stores NULL
            sqlite3_bind_text(statement, 5, record.originalText, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(statement, 6, record.transformationsApplied, -1, SQLITE_TRANSIENT)
        }
    }

    private func fetchNewest() -> TranscriptionRecord? {
        fetch(query: "", limit: 1, offset: 0).first
    }

    /// Reads dictations, newest first. An empty query means all of them.
    private func fetch(query: String, limit: Int, offset: Int) -> [TranscriptionRecord] {
        let sql = """
            SELECT id, text, timestamp, model, original_text, transformations_applied
            FROM transcriptions \(query.isEmpty ? "" : "WHERE text LIKE ?")
            ORDER BY timestamp DESC, rowid DESC LIMIT ? OFFSET ?;
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        var next: Int32 = 1
        if !query.isEmpty {
            sqlite3_bind_text(statement, next, "%\(query)%", -1, SQLITE_TRANSIENT)
            next += 1
        }
        sqlite3_bind_int(statement, next, Int32(limit))
        sqlite3_bind_int(statement, next + 1, Int32(offset))

        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
        var records: [TranscriptionRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = text(0).flatMap(UUID.init(uuidString:)) else { continue }
            records.append(TranscriptionRecord(
                id: id,
                text: text(1) ?? "",
                timestamp: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                modelUsed: text(3) ?? "",
                originalText: text(4),
                transformationsApplied: text(5)))
        }
        return records
    }

    /// Open connection to the SQLite database
    private func openDatabase() {
        // Use SQLITE_OPEN_FULLMUTEX for thread-safe access from background queues
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(dbPath.path, &db, flags, nil) != SQLITE_OK {
            print("Failed to open database at \(dbPath.path)")
        }

        // Enable WAL mode for thread safety (allows background reads while main thread writes)
        var walStatement: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA journal_mode=WAL;", -1, &walStatement, nil) == SQLITE_OK {
            sqlite3_step(walStatement)
        }
        sqlite3_finalize(walStatement)
    }

    /// Create the transcriptions table if it doesn't exist
    private func createTable() {
        let createTableSQL = """
            CREATE TABLE IF NOT EXISTS transcriptions (
                id TEXT PRIMARY KEY,
                text TEXT NOT NULL,
                timestamp REAL NOT NULL,
                model TEXT NOT NULL
            );
            """

        var statement: OpaquePointer?

        if sqlite3_prepare_v2(db, createTableSQL, -1, &statement, nil) == SQLITE_OK {
            if sqlite3_step(statement) != SQLITE_DONE {
                print("Failed to create table: \(String(cString: sqlite3_errmsg(db)))")
            }
        }

        sqlite3_finalize(statement)

        // Index on time so pages don't have to sort the whole table
        sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_transcriptions_timestamp ON transcriptions(timestamp);", nil, nil, nil)
    }

    /// Columns for dictations cleaned up by Smart Dictation (removed after v0.10.4).
    /// Nothing writes them now; History still shows the originals of old dictations.
    private func migrateAddTransformColumns() {
        // SQLite ALTER TABLE ADD COLUMN is safe to run even if column exists would fail,
        // so we attempt and ignore errors (column already exists)
        let columns = [
            "ALTER TABLE transcriptions ADD COLUMN original_text TEXT;",
            "ALTER TABLE transcriptions ADD COLUMN transformations_applied TEXT;",
        ]

        for sql in columns {
            var statement: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK {
                sqlite3_step(statement)
            }
            sqlite3_finalize(statement)
        }
    }

    /// Load the next page of transcriptions from the database
    func loadNextPage() {
        guard !isLoadingMore, hasMorePages else { return }
        read(limit: pageSize, offset: transcriptions.count) { [self] records in
            // A dictation saved meanwhile moves the rest down by one; don't show any twice
            let shown = Set(transcriptions.map(\.id))
            transcriptions.append(contentsOf: records.filter { !shown.contains($0.id) })
        }
    }

    /// Reads everything shown so far again, without emptying the list first
    private func reload(adding extra: Int = 0) {
        generation += 1
        read(limit: max(pageSize, transcriptions.count + extra), offset: 0) { [self] in transcriptions = $0 }
    }

    /// Reads in the background and hands over the result, unless the list was reset meanwhile
    private func read(limit: Int, offset: Int, show: @escaping ([TranscriptionRecord]) -> Void) {
        isLoadingMore = true
        let query = currentSearchQuery
        let startedGeneration = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let records = self.fetch(query: query, limit: limit, offset: offset)
            DispatchQueue.main.async {
                guard self.generation == startedGeneration else { return }
                show(records)
                self.hasMorePages = records.count == limit
                self.isLoadingMore = false
            }
        }
    }

    /// Refresh the total count of transcriptions from the database
    private func refreshTotalCount() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let countSQL = "SELECT COUNT(*) FROM transcriptions;"
            var statement: OpaquePointer?

            if sqlite3_prepare_v2(self.db, countSQL, -1, &statement, nil) == SQLITE_OK {
                if sqlite3_step(statement) == SQLITE_ROW {
                    let count = Int(sqlite3_column_int(statement, 0))
                    DispatchQueue.main.async {
                        self.totalCount = count
                    }
                }
            }
            sqlite3_finalize(statement)
        }
    }
}
