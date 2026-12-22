import Foundation
import GRDB

/// Keeps the room stored cards take within bounds.
extension HistoryStore {
    /// Removes the oldest cards until the rest fits into `byteCount`, and reports which. Cards
    /// deleted before go first. Pinned and collected cards, and the newest card, always stay.
    @discardableResult
    public func enforceStorageLimit(_ byteCount: Int) async throws -> [ClipboardItemID] {
        let result = try await pool.write { db -> ([ClipboardItemID], AssetGarbageCollection) in
            guard try Self.storedByteCount(db) > byteCount else { return ([], AssetGarbageCollection()) }
            try Self.emptyTrash(db)
            var garbage = try Self.collectUnreferencedAssets(db)
            var removed: [ClipboardItemID] = []
            // Cards may share a file, so what a removal frees is only known afterwards.
            while true {
                let excess = try Self.storedByteCount(db) - byteCount
                guard excess > 0 else { break }
                let candidates = try Row.fetchAll(db, sql: """
                    SELECT i.id, (SELECT COALESCE(SUM(r.byte_count), 0) FROM clip_representation r WHERE r.item_id = i.id) AS size
                    FROM clip_item i
                    WHERE i.is_pinned = 0 AND i.is_collection = 0
                        AND i.row_id != (SELECT row_id FROM clip_item ORDER BY last_copied_at DESC, row_id DESC LIMIT 1)
                    ORDER BY i.last_copied_at, i.row_id LIMIT 500
                    """)
                var freed = 0
                var batch: [ClipboardItemID] = []
                for row in candidates where freed < excess {
                    batch.append(ClipboardItemID(rawValue: row["id"]))
                    freed += row["size"] as Int
                }
                guard !batch.isEmpty else { break }
                let collected = try Self.deleteItems(db, itemIDs: batch)
                garbage.assetIDs += collected.assetIDs
                garbage.relativePaths += collected.relativePaths
                removed += batch
            }
            return (removed, garbage)
        }
        await removeAssetFiles(result.1)
        return result.0
    }

    /// Bytes of everything stored: files, and the text and formatting kept in the database.
    static func storedByteCount(_ db: Database) throws -> Int {
        let images = ClipboardRepresentationKind.allCases.filter(\.isImage).map { "'\($0.rawValue)'" }.joined(separator: ", ")
        let files = try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(byte_count), 0) FROM clip_asset") ?? 0
        let texts = try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(byte_count), 0) FROM clip_representation WHERE kind NOT IN (\(images))") ?? 0
        return files + texts
    }
}
