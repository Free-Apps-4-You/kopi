import Foundation
import GRDB

/// A deleted card that can still be brought back exactly as it was.
public struct DeletedClipboardItem: Sendable, Hashable, Identifiable {
    public let summary: ClipboardItemSummary
    public let deletedAt: Date

    public init(summary: ClipboardItemSummary, deletedAt: Date) {
        self.summary = summary
        self.deletedAt = deletedAt
    }

    public var id: ClipboardItemID { summary.id }
}

/// Recently deleted cards.
///
/// A deleted card leaves the tables every other question reads and is kept as one record
/// with everything it consisted of. Its files stay while the record refers to them.
extension HistoryStore {
    /// Deletes cards so that they can be brought back. Cards that are gone already are left out
    /// of the answer.
    @discardableResult
    public func moveToTrash(_ itemIDs: [ClipboardItemID], now: Date = Date()) async throws -> [DeletedClipboardItem] {
        let result = try await pool.write { db -> ([DeletedClipboardItem], AssetGarbageCollection) in
            var deleted: [DeletedClipboardItem] = []
            for itemID in itemIDs {
                guard let summary = try Self.summaryRow(db, id: itemID)?.summary() else { continue }
                // Copied as rows, not as a card: loading a card fails when part of it is
                // missing, and a damaged card is one the user must be able to delete.
                let rows = try StoredRow.all(of: itemID.rawValue, in: db)
                try db.execute(
                    sql: "INSERT OR REPLACE INTO clip_trash(item_id, deleted_at, summary, content) VALUES (?, ?, ?, ?)",
                    arguments: [itemID.rawValue, now.timeIntervalSinceReferenceDate,
                                try JSONEncoder().encode(summary), try StoredRow.encode(rows)]
                )
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO clip_trash_asset(item_id, asset_id)
                    SELECT item_id, asset_id FROM clip_asset_reference WHERE item_id = ?
                    """,
                    arguments: [itemID.rawValue]
                )
                deleted.append(DeletedClipboardItem(summary: summary, deletedAt: now))
            }
            return (deleted, try Self.deleteItems(db, itemIDs: deleted.map(\.id)))
        }
        await removeAssetFiles(result.1)
        return result.0
    }

    /// Puts deleted cards back where they were, with their label, pin, shelf and age.
    /// Reports the cards that could be restored.
    ///
    /// A card whose time is over, or would be within a day, starts a new period: whoever brings a
    /// card back does not expect the next round of upkeep to remove it for good.
    @discardableResult
    public func restoreFromTrash(_ itemIDs: [ClipboardItemID], now: Date = Date()) async throws -> [ClipboardItemID] {
        try await pool.write { db in
            let cutoff = try Self.retentionValue(db).expirationCutoff(now: now)?.addingTimeInterval(24 * 60 * 60)
            let session = try Self.currentSessionID(db)
            var restored: [ClipboardItemID] = []
            for itemID in itemIDs {
                guard let content = try Data.fetchOne(db, sql: "SELECT content FROM clip_trash WHERE item_id = ?", arguments: [itemID.rawValue]) else { continue }
                for var row in try StoredRow.decode(content) {
                    if row.table == "clip_item" {
                        // The folder may have been removed since.
                        if case .text(let folder)? = row.values["folder_id"],
                           try !Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM clip_folder WHERE id = ?)", arguments: [folder])! {
                            row.values["folder_id"] = .null
                        }
                    }
                    try row.insert(db)
                }
                try db.execute(sql: "DELETE FROM clip_trash WHERE item_id = ?", arguments: [itemID.rawValue])
                try Self.settle(db, itemID: itemID.rawValue, session: session, cutoff: cutoff, renewedAt: now)
                if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM clip_item WHERE id = ?)", arguments: [itemID.rawValue]) == true { restored.append(itemID) }
            }
            return restored
        }
    }

    /// Deleted cards that can be brought back, the last one first.
    public func trashedItems(limit: Int = 200) async throws -> [DeletedClipboardItem] {
        try await pool.read { db in
            try Row.fetchAll(db, sql: "SELECT summary, deleted_at FROM clip_trash ORDER BY deleted_at DESC LIMIT ?", arguments: [limit]).compactMap { row in
                guard let summary = try? JSONDecoder().decode(ClipboardItemSummary.self, from: row["summary"] as Data) else { return nil }
                return DeletedClipboardItem(summary: summary, deletedAt: Date(timeIntervalSinceReferenceDate: row["deleted_at"]))
            }
        }
    }

    /// Takes what was read in images out of the deleted ones too, so it does not come back with them.
    static func removeRecognizedTextFromTrash(_ db: Database) throws {
        for itemID in try String.fetchAll(db, sql: "SELECT item_id FROM clip_trash") {
            guard let content = try Data.fetchOne(db, sql: "SELECT content FROM clip_trash WHERE item_id = ?", arguments: [itemID]) else { continue }
            var rows = try StoredRow.decode(content)
            guard let index = rows.firstIndex(where: { $0.table == "clip_item" }), case .text("image")? = rows[index].values["kind"],
                  case .text? = rows[index].values["recognized_text"] else { continue }
            func text(_ column: String) -> String? { if case .text(let value)? = rows[index].values[column] { value } else { nil } }
            let names = text("file_names_json").flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
            let searchText = ClipboardSearchText.searchText(text: nil, url: nil, label: text("label"), fileNames: names)
            rows[index].values["recognized_text"] = .null
            rows[index].values["search_text"] = .text(searchText)
            rows[index].values["search_text_folded"] = .text(ClipboardSearchText.folded(searchText))
            try db.execute(sql: "UPDATE clip_trash SET content = ? WHERE item_id = ?", arguments: [try StoredRow.encode(rows), itemID])
        }
    }

    public func trashCount() async throws -> Int {
        try await pool.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clip_trash") ?? 0 }
    }

    /// Removes deleted cards for good, along with the files only they still used.
    public func removeFromTrash(_ itemIDs: [ClipboardItemID]) async throws {
        let garbage = try await pool.write { db -> AssetGarbageCollection in
            for itemID in itemIDs {
                try db.execute(sql: "DELETE FROM clip_trash WHERE item_id = ?", arguments: [itemID.rawValue])
            }
            return try Self.collectUnreferencedAssets(db)
        }
        await removeAssetFiles(garbage)
    }

    /// Removes cards for good that were deleted before `cutoff`, or all of them.
    public func emptyTrash(deletedBefore cutoff: Date? = nil) async throws {
        let garbage = try await pool.write { db -> AssetGarbageCollection in
            try Self.emptyTrash(db, deletedBefore: cutoff)
            return try Self.collectUnreferencedAssets(db)
        }
        await removeAssetFiles(garbage)
    }

    static func emptyTrash(_ db: Database, deletedBefore cutoff: Date? = nil) throws {
        if let cutoff {
            try db.execute(sql: "DELETE FROM clip_trash WHERE deleted_at < ?", arguments: [cutoff.timeIntervalSinceReferenceDate])
        } else {
            try db.execute(sql: "DELETE FROM clip_trash")
        }
    }
}

/// One database row, independent of the columns the table has by the time it is restored.
struct StoredRow: Codable {
    /// Everything a card consists of, in the order it is put back, so that every reference finds
    /// its target. The assets themselves never leave their table.
    private static let itemTables: [(table: String, key: String)] = [
        ("clip_item", "id"), ("clip_item_source", "item_id"), ("clip_asset_reference", "item_id"),
        ("clip_representation", "item_id"), ("clip_file", "item_id")
    ]

    static func all(of itemID: String, in db: Database) throws -> [StoredRow] {
        try itemTables.flatMap { table, key in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table) WHERE \(key) = ?", arguments: [itemID]).map { StoredRow(table: table, row: $0) }
        }
    }

    enum Value: Codable {
        case null
        case integer(Int64)
        case real(Double)
        case text(String)
        case blob(Data)

        init(_ value: DatabaseValue) {
            switch value.storage {
            case .null: self = .null
            case .int64(let value): self = .integer(value)
            case .double(let value): self = .real(value)
            case .string(let value): self = .text(value)
            case .blob(let value): self = .blob(value)
            }
        }

        var databaseValue: DatabaseValue {
            switch self {
            case .null: .null
            case .integer(let value): value.databaseValue
            case .real(let value): value.databaseValue
            case .text(let value): value.databaseValue
            case .blob(let value): value.databaseValue
            }
        }
    }

    var table: String
    var values: [String: Value]

    init(table: String, row: Row) {
        self.table = table
        values = Dictionary(row.map { ($0.0, Value($0.1)) }, uniquingKeysWith: { first, _ in first })
    }

    func insert(_ db: Database) throws {
        let known = Set(try db.columns(in: table).map(\.name))
        let columns = values.keys.filter(known.contains).sorted()
        try db.execute(
            sql: """
            INSERT OR IGNORE INTO \(table)(\(columns.joined(separator: ", ")))
            VALUES (\(databaseQuestionMarks(count: columns.count)))
            """,
            arguments: StatementArguments(columns.map { values[$0]?.databaseValue ?? .null })
        )
    }

    static func encode(_ rows: [StoredRow]) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(rows)
    }

    static func decode(_ data: Data) throws -> [StoredRow] {
        try PropertyListDecoder().decode([StoredRow].self, from: data)
    }
}
