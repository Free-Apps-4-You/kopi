import Foundation
import GRDB

/// A card that was just deleted and can still be brought back exactly as it was.
///
/// Its stored files are kept until it is restored or the deletion is final; one of the
/// two must happen. A process that ends first leaves them to the sweep at launch.
public struct DeletedClipboardItem: Sendable {
    public let itemID: ClipboardItemID
    let tables: [(name: String, rows: [[String: DatabaseValue]])]
    let assetPaths: [String]
    let assetIDs: [AssetID]
}

extension HistoryStore {
    /// Deletes one card and hands back what undoing the deletion needs, or `nil` when the
    /// card was already gone.
    public func deleteKeepingUndo(_ itemID: ClipboardItemID) async throws -> DeletedClipboardItem? {
        // Only the files are looked up. Loading the whole card fails when part of it is
        // missing, and a damaged card is one the user must be able to delete.
        let assets = try await pool.read { db in Array(try Self.assetsByID(db, itemID: itemID).values) }
        let paths = assets.map(\.relativePath)
        paths.forEach(assetStore.retain)
        do {
            let tables = try await pool.write { db -> [(name: String, rows: [[String: DatabaseValue]])] in
                func rows(_ table: String, _ condition: String) throws -> [[String: DatabaseValue]] {
                    try Row.fetchAll(db, sql: "SELECT * FROM \(table) WHERE \(condition)", arguments: [itemID.rawValue])
                        .map { Dictionary($0.map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first }) }
                }
                // In the order a restore inserts them, so every reference finds its target.
                let tables = [
                    ("clip_item", try rows("clip_item", "id = ?")),
                    ("clip_asset", try rows("clip_asset", "id IN (SELECT asset_id FROM clip_asset_reference WHERE item_id = ?)")),
                    ("clip_asset_reference", try rows("clip_asset_reference", "item_id = ?")),
                    ("clip_representation", try rows("clip_representation", "item_id = ?")),
                    ("clip_file", try rows("clip_file", "item_id = ?"))
                ]
                _ = try Self.deleteItems(db, itemIDs: [itemID])
                return tables.map { (name: $0.0, rows: $0.1) }
            }
            guard tables.first?.rows.isEmpty == false else {
                paths.forEach(assetStore.release)
                return nil
            }
            return DeletedClipboardItem(itemID: itemID, tables: tables, assetPaths: paths, assetIDs: assets.map(\.id))
        } catch {
            paths.forEach(assetStore.release)
            throw error
        }
    }

    /// Puts a deleted card back where it was, with its label, pin, shelf and age.
    public func restore(_ deleted: DeletedClipboardItem) async throws {
        try await pool.write { db in
            for table in deleted.tables {
                for row in table.rows {
                    let columns = row.keys.sorted()
                    // An asset may still be stored for another card with the same content.
                    try db.execute(
                        sql: """
                        INSERT OR IGNORE INTO \(table.name)(\(columns.joined(separator: ", ")))
                        VALUES (\(databaseQuestionMarks(count: columns.count)))
                        """,
                        arguments: StatementArguments(columns.map { row[$0] })
                    )
                }
            }
            if let row = try Row.fetchOne(db, sql: "SELECT row_id, search_text_folded FROM clip_item WHERE id = ?", arguments: [deleted.itemID.rawValue]) {
                try Self.indexSearchText(db, rowID: row["row_id"], foldedText: row["search_text_folded"])
            }
        }
        deleted.assetPaths.forEach(assetStore.release)
    }

    /// Gives up the chance to undo a deletion and removes the files it kept.
    public func finishDeletion(_ deleted: DeletedClipboardItem) async {
        deleted.assetPaths.forEach(assetStore.release)
        await removeOrphanedFiles(deleted.assetPaths, assetIDs: deleted.assetIDs)
    }
}
