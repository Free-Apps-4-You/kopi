import Foundation
import GRDB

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
            // Another task may have repaired it while this one was failing; that does no harm.
            guard (try? await rebuildSearchIndex()) != nil else { throw error }
            return try await work()
        }
    }

    /// Fills a new search index from the cards. A damaged one often cannot even be deleted, because
    /// that means reading it, and is put out of the way under another name then.
    func rebuildSearchIndex() async throws {
        do {
            try await pool.write { db in try Self.replaceSearchIndex(db, isReadable: true) }
        } catch {
            try await pool.write { db in try Self.replaceSearchIndex(db, isReadable: false) }
        }
    }

    /// The same for a file that no store could be opened with.
    private static func rebuildSearchIndex(at path: String) throws {
        let database = try DatabaseQueue(path: path)
        do {
            try database.write { db in try replaceSearchIndex(db, isReadable: true) }
        } catch {
            try database.write { db in try replaceSearchIndex(db, isReadable: false) }
        }
        try database.close()
    }

    private static func replaceSearchIndex(_ db: Database, isReadable: Bool) throws {
        try db.execute(sql: isReadable ? "DROP TABLE clip_item_search"
                       : "ALTER TABLE clip_item_search RENAME TO clip_item_search_damaged_\(Int(Date().timeIntervalSince1970))")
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
