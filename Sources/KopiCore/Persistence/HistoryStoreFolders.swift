import Foundation
import GRDB

/// Folders of the collection.
extension HistoryStore {
    public func folders() async throws -> [ClipFolder] {
        try await pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, color, symbol FROM clip_folder ORDER BY position, name").map { row in
                ClipFolder(id: ClipFolderID(rawValue: row["id"]), name: row["name"],
                           tint: ClipFolder.Tint(rawValue: row["color"]) ?? .teal, symbol: row["symbol"])
            }
        }
    }

    /// Stores a new folder at the end, or changes the one with the same identity.
    @discardableResult
    public func saveFolder(_ folder: ClipFolder) async throws -> ClipFolder {
        var stored = folder
        stored.name = folder.normalizedName
        guard !stored.name.isEmpty else { throw HistoryStoreError.emptyFolderName }
        let saved = stored
        try await pool.write { db in
            let twin = try String.fetchAll(db, sql: "SELECT name FROM clip_folder WHERE id != ?", arguments: [saved.id.rawValue])
            guard !twin.contains(where: { $0.localizedCaseInsensitiveCompare(saved.name) == .orderedSame }) else {
                throw HistoryStoreError.folderExists(saved.name)
            }
            try db.execute(
                sql: """
                INSERT INTO clip_folder(id, name, color, symbol, position)
                VALUES (?, ?, ?, ?, (SELECT COALESCE(MAX(position), -1) + 1 FROM clip_folder))
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, color = excluded.color, symbol = excluded.symbol
                """,
                arguments: [saved.id.rawValue, saved.name, saved.tint.rawValue, saved.symbol]
            )
        }
        return saved
    }

    /// Removes a folder. Its cards stay on the shelf.
    public func deleteFolder(_ folderID: ClipFolderID) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM clip_folder WHERE id = ?", arguments: [folderID.rawValue])
        }
    }

    /// Puts collected cards into a folder, or takes them out of theirs.
    public func setFolder(_ folderID: ClipFolderID?, for itemIDs: [ClipboardItemID]) async throws {
        try await pool.write { db in
            for itemID in itemIDs {
                try db.execute(sql: "UPDATE clip_item SET folder_id = ? WHERE id = ? AND is_collection = 1",
                               arguments: [folderID?.rawValue, itemID.rawValue])
            }
        }
    }
}
