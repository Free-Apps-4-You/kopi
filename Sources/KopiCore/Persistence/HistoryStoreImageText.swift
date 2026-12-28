import Foundation
import GRDB

/// Text that was read in images, so a screenshot is found by what it shows.
extension HistoryStore {
    /// An image nobody has read yet, the newest first.
    public struct UnreadImage: Sendable, Hashable {
        public let itemID: ClipboardItemID
        public let fileURL: URL
    }

    public func nextUnreadImage(excluding skipped: Set<ClipboardItemID> = []) async throws -> UnreadImage? {
        let assetStore = self.assetStore
        return try await pool.read { db in
            let ids = try String.fetchAll(db, sql: """
                SELECT id FROM clip_item INDEXED BY clip_item_unread_image WHERE kind = 'image' AND recognized_text IS NULL
                ORDER BY last_copied_at DESC LIMIT ?
                """, arguments: [skipped.count + 1])
            guard let id = ids.first(where: { !skipped.contains(ClipboardItemID(rawValue: $0)) }) else { return nil }
            let path = try String.fetchOne(db, sql: """
                SELECT a.relative_path FROM clip_representation r JOIN clip_asset a ON a.id = r.asset_id
                WHERE r.item_id = ? ORDER BY r.position LIMIT 1
                """, arguments: [id])
            guard let path else { return UnreadImage(itemID: ClipboardItemID(rawValue: id), fileURL: URL(fileURLWithPath: "/dev/null")) }
            return UnreadImage(itemID: ClipboardItemID(rawValue: id), fileURL: assetStore.rootDirectory.appendingPathComponent(path))
        }
    }

    /// Remembers what was read in an image and makes the card findable by it. An empty text
    /// says that there is nothing to read, so the image is not looked at again.
    public func setRecognizedText(_ text: String, for itemID: ClipboardItemID) async throws {
        try await pool.write { db in
            guard let row = try Self.summaryRow(db, id: itemID), row.itemKind == .image else { return }
            let kept = String(text.prefix(ClipboardSearchText.indexedCharacterLimit))
            let searchText = ClipboardSearchText.searchText(text: nil, url: nil, label: row.label, fileNames: row.fileNames, recognizedText: kept)
            let folded = ClipboardSearchText.folded(searchText)
            try db.execute(
                sql: "UPDATE clip_item SET recognized_text = ?, search_text = ?, search_text_folded = ? WHERE id = ?",
                arguments: [kept, searchText, folded, itemID.rawValue]
            )
            try Self.indexSearchText(db, rowID: row.rowID, foldedText: folded)
        }
    }

    /// Forgets everything read in images, for somebody who does not want them searched.
    public func removeRecognizedText() async throws {
        try await pool.write { db in
            let rows = try ClipItemSummaryRow.fetchAll(db, sql: ClipItemSummaryRow.summarySelect + " WHERE i.kind = 'image' AND i.recognized_text IS NOT NULL")
            for row in rows {
                let searchText = ClipboardSearchText.searchText(text: nil, url: nil, label: row.label, fileNames: row.fileNames)
                let folded = ClipboardSearchText.folded(searchText)
                try db.execute(sql: "UPDATE clip_item SET recognized_text = NULL, search_text = ?, search_text_folded = ? WHERE row_id = ?",
                               arguments: [searchText, folded, row.rowID])
                try Self.indexSearchText(db, rowID: row.rowID, foldedText: folded)
            }
            try Self.removeRecognizedTextFromTrash(db)
        }
    }

    /// The image that is being read right now, or was when Kopi ended without finishing it.
    func imageBeingRead() async throws -> ClipboardItemID? {
        try await pool.read { db in try Self.metadataValue(db, key: .imageBeingRead).map { ClipboardItemID(rawValue: $0) } }
    }

    func setImageBeingRead(_ itemID: ClipboardItemID?) async throws {
        try await pool.write { db in
            if let itemID { try Self.setMetadataValue(db, key: .imageBeingRead, value: itemID.rawValue) }
            else { try Self.removeMetadataValue(db, key: .imageBeingRead) }
        }
    }

    public func recognizedText(for itemID: ClipboardItemID) async throws -> String? {
        try await pool.read { db in
            try String.fetchOne(db, sql: "SELECT recognized_text FROM clip_item WHERE id = ?", arguments: [itemID.rawValue])
        }
    }
}
