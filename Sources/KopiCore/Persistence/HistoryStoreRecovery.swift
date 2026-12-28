import Foundation
import GRDB
import SQLiteShim

extension HistoryStore {
    private static let damagedMarker = "damaged"

    /// Opens the history, setting a database file that SQLite cannot read aside instead of
    /// refusing to start.
    ///
    /// Nothing is deleted: the damaged file keeps its content under a new name beside the
    /// new, empty history, so it can still be recovered by other means. If only the index for
    /// searching is damaged, that is made anew and the history stays: an update that touches the
    /// index would otherwise take away cards that had been on show all the time.
    public static func openRecovering(
        path: String,
        assetStore: AssetStore,
        now: Date = Date()
    ) throws -> (store: HistoryStore, damagedFile: URL?) {
        do {
            return (try HistoryStore(path: path, assetStore: assetStore), nil)
        } catch let error as DatabaseError where [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode) {
            if (try? rebuildSearchIndex(at: path)) != nil, let store = try? HistoryStore(path: path, assetStore: assetStore) { return (store, nil) }
            let original = URL(fileURLWithPath: path)
            let name = "\(original.deletingPathExtension().lastPathComponent)-\(damagedMarker)-\(Int(now.timeIntervalSince1970)).\(original.pathExtension)"
            let damaged = original.deletingLastPathComponent().appendingPathComponent(name)
            // The write-ahead log belongs to the file and moves along with it.
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
                try FileManager.default.moveItem(atPath: path + suffix, toPath: damaged.path + suffix)
            }
            return (try HistoryStore(path: path, assetStore: assetStore), damaged)
        }
    }

    /// Runs `work`, and once more after building the search index anew if SQLite finds that part of
    /// the file damaged.
    ///
    /// Everything else can be fine then: the cards were on show as ever, but no search was answered
    /// and nothing new could be saved, without anybody being told.
    func repairingSearchIndex<Value: Sendable>(_ work: @Sendable () async throws -> Value) async throws -> Value {
        do {
            return try await work()
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT {
            // Another task may have repaired it while this one was failing. Then it only has to be tried again.
            if !hasRebuiltSearchIndex {
                hasRebuiltSearchIndex = true
                guard (try? await rebuildSearchIndex()) != nil else { throw error }
            }
            return try await work()
        }
    }

    /// Changes the history, with the search index repaired on the way if that is damaged.
    func write<Value: Sendable>(_ change: @escaping @Sendable (Database) throws -> Value) async throws -> Value {
        try await repairingSearchIndex { try await self.pool.write(change) }
    }

    /// Fills a new search index from the cards.
    func rebuildSearchIndex() async throws {
        try await pool.write { db in try Self.replaceSearchIndex(db) }
        // The pages of the damaged one belong to nothing any more, and go with this.
        try? await pool.vacuum()
    }

    /// The same for a file that no store could be opened with.
    private static func rebuildSearchIndex(at path: String) throws {
        let database = try DatabaseQueue(path: path)
        try database.write { db in try replaceSearchIndex(db) }
        try? database.vacuum()
        try database.close()
    }

    /// Deleting or renaming a damaged index means reading it, which SQLite refuses for some kinds of
    /// damage, and before macOS 26 for most. So it is taken out of the list of tables instead, where
    /// nobody has to look at it.
    private static func replaceSearchIndex(_ db: Database) throws {
        let connection = db.sqliteConnection, protection = kopi_sqlite3_schema_protection(connection, -1)
        _ = kopi_sqlite3_schema_protection(connection, 0)
        defer { if protection == 1 { _ = kopi_sqlite3_schema_protection(connection, 1) } }
        try db.execute(sql: "PRAGMA writable_schema = ON")
        try db.execute(sql: "DELETE FROM sqlite_master WHERE name = 'clip_item_search' OR name GLOB 'clip_item_search_*'")
        try db.execute(sql: "PRAGMA writable_schema = RESET")
        try db.execute(sql: "CREATE VIRTUAL TABLE clip_item_search USING fts5(search_text, tokenize='trigram')")
        try db.execute(sql: "INSERT INTO clip_item_search(rowid, search_text) SELECT row_id, search_text_folded FROM clip_item")
    }

    /// Whether a history that was set aside is still there. Its images and pinned files
    /// look like leftovers to the current history, so nothing may be swept meanwhile.
    public nonisolated var hasDamagedHistoryAside: Bool {
        let url = URL(fileURLWithPath: path)
        let prefix = "\(url.deletingPathExtension().lastPathComponent)-\(Self.damagedMarker)-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        return names.contains { $0.hasPrefix(prefix) }
    }
}
