import Foundation
import GRDB

/// Keeps the room the history takes within bounds.
extension HistoryStore {
    /// Pinned and collected cards are kept for good, so they never count towards the limit:
    /// nothing that is removed could make up for them. A file they share with a card of the
    /// history is theirs.
    private static let sharedWithKeptCard = """
    EXISTS (SELECT 1 FROM clip_asset_reference k JOIN clip_item p ON p.id = k.item_id
            WHERE k.asset_id = a.id AND (p.is_pinned = 1 OR p.is_collection = 1))
    """

    /// What a card of the history, `i`, takes up that would be free without it.
    private static let cardSize = """
    ((SELECT COALESCE(SUM(r.byte_count), 0) FROM clip_representation r WHERE r.item_id = i.id AND r.asset_id IS NULL)
        + (SELECT COALESCE(SUM(a.byte_count), 0) FROM clip_asset a
           WHERE a.id IN (SELECT asset_id FROM clip_asset_reference WHERE item_id = i.id) AND NOT \(sharedWithKeptCard)))
    """

    /// Room for the history under a limit. The newest card always stays, so one that is larger than
    /// the limit by itself is not held against the others: without them there would not be room for
    /// it either.
    private static func allowance(_ db: Database, limit: Int) throws -> Int {
        let newest = try Int.fetchOne(db, sql: """
            SELECT \(cardSize) FROM clip_item i WHERE i.is_pinned = 0 AND i.is_collection = 0 ORDER BY i.last_copied_at DESC, i.row_id DESC LIMIT 1
            """) ?? 0
        return newest > limit ? limit + newest : limit
    }

    /// Removes deleted cards, and then the oldest cards of the history, until the rest of both
    /// fits into `byteCount`. Reports the cards of the history that went. Pinned and collected
    /// cards, and the newest card, always stay.
    ///
    /// A card that is larger than the limit goes before all others. It could not stay in the end, and
    /// everything older would have been given up for nothing.
    @discardableResult
    public func enforceStorageLimit(_ byteCount: Int) async throws -> [ClipboardItemID] {
        let result = try await pool.write { db -> ([ClipboardItemID], AssetGarbageCollection) in
            var garbage = AssetGarbageCollection()
            var removed: [ClipboardItemID] = []
            // Cards may share a file, so what a removal frees is only known afterwards.
            let allowance = try Self.allowance(db, limit: byteCount)
            while case let excess = try Self.removableByteCount(db) - allowance, excess > 0 {
                let deleted = Self.batch(freeing: excess, of: try Row.fetchAll(db, sql: """
                    SELECT id, size FROM (
                        SELECT t.item_id AS id, t.deleted_at, LENGTH(t.content) + (SELECT COALESCE(SUM(a.byte_count), 0)
                            FROM clip_trash_asset l JOIN clip_asset a ON a.id = l.asset_id WHERE l.item_id = t.item_id) AS size
                        FROM clip_trash t
                    ) ORDER BY size > ? DESC, deleted_at LIMIT 500
                    """, arguments: [byteCount]))
                if !deleted.isEmpty {
                    for id in deleted { try db.execute(sql: "DELETE FROM clip_trash WHERE item_id = ?", arguments: [id.rawValue]) }
                    garbage.add(try Self.collectUnreferencedAssets(db))
                    continue
                }
                // A card that would free nothing is not worth losing.
                let oldest = Self.batch(freeing: excess, of: try Row.fetchAll(db, sql: """
                    SELECT id, size FROM (
                        SELECT i.id, i.last_copied_at, i.row_id, \(Self.cardSize) AS size
                        FROM clip_item i
                        WHERE i.is_pinned = 0 AND i.is_collection = 0
                            AND i.row_id != (SELECT row_id FROM clip_item WHERE is_pinned = 0 AND is_collection = 0
                                             ORDER BY last_copied_at DESC, row_id DESC LIMIT 1)
                    ) WHERE size > 0 ORDER BY size > ? DESC, last_copied_at, row_id LIMIT 500
                    """, arguments: [byteCount]))
                guard !oldest.isEmpty else { break }
                garbage.add(try Self.deleteItems(db, itemIDs: oldest))
                removed += oldest
            }
            return (removed, garbage)
        }
        await removeAssetFiles(result.1)
        return result.0
    }

    /// Whether a storage limit would remove cards right now.
    public func exceedsStorageLimit(_ byteCount: Int) async throws -> Bool {
        try await pool.read { db in try Self.removableByteCount(db) > Self.allowance(db, limit: byteCount) }
    }

    /// The first of `candidates` whose sizes add up to `excess`.
    private static func batch(freeing excess: Int, of candidates: [Row]) -> [ClipboardItemID] {
        var freed = 0
        var batch: [ClipboardItemID] = []
        for row in candidates where freed < excess {
            batch.append(ClipboardItemID(rawValue: row["id"]))
            freed += row["size"] as Int
        }
        return batch
    }

    /// Bytes the storage limit is about: the history and what was deleted from it.
    static func removableByteCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT (SELECT COALESCE(SUM(a.byte_count), 0) FROM clip_asset a WHERE NOT \(sharedWithKeptCard))
                + (SELECT COALESCE(SUM(r.byte_count), 0) FROM clip_representation r JOIN clip_item i ON i.id = r.item_id
                   WHERE r.asset_id IS NULL AND i.is_pinned = 0 AND i.is_collection = 0)
                + (SELECT COALESCE(SUM(LENGTH(content)), 0) FROM clip_trash)
            """) ?? 0
    }

    /// Bytes of everything stored: files, and the text and formatting kept in the database.
    static func storedByteCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT (SELECT COALESCE(SUM(byte_count), 0) FROM clip_asset)
                + (SELECT COALESCE(SUM(byte_count), 0) FROM clip_representation WHERE asset_id IS NULL)
                + (SELECT COALESCE(SUM(LENGTH(content)), 0) FROM clip_trash)
            """) ?? 0
    }
}

extension HistoryStore.AssetGarbageCollection {
    mutating func add(_ other: Self) {
        assetIDs += other.assetIDs
        relativePaths += other.relativePaths
    }
}
