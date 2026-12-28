import Foundation
import GRDB

/// What a backup holds, or what came back from one.
public struct HistoryBackupReport: Sendable, Hashable {
    public var cards = 0
    /// Cards of the backup the history has already.
    public var alreadyThere = 0
    /// Pictures and files that could not be read. A card without its picture is left out.
    public var missingFiles = 0

    public init(cards: Int = 0, alreadyThere: Int = 0, missingFiles: Int = 0) {
        self.cards = cards
        self.alreadyThere = alreadyThere
        self.missingFiles = missingFiles
    }
}

public enum HistoryBackupError: Error, Sendable, Equatable {
    case notABackup
    /// It was written by a version that keeps more than this one understands.
    case newerVersion
}

/// Backups of the history.
///
/// A backup is a folder Finder shows as one file: a copy of the database, and the pictures and
/// files its cards need under the names they have in Kopi. Bringing one back only ever adds
/// cards. Nothing that is there now is changed or removed by it.
extension HistoryStore {
    public static let backupFileExtension = "kopibackup"
    private static let backupDatabaseName = "Kopi.sqlite"
    private static let backupAssetsName = "Assets"

    /// Writes all cards and folders, or only those of the collection. Deleted cards are not part of
    /// it. What was at `destination` is replaced once the new backup is complete.
    @discardableResult
    public func writeBackup(to destination: URL, onlyCollection: Bool = false) async throws -> HistoryBackupReport {
        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: folder) }
        let package = folder.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        try files.createDirectory(at: package, withIntermediateDirectories: true)

        // Nothing that is deleted while this goes on takes its files along.
        let held = try await pool.read { db in try String.fetchAll(db, sql: "SELECT relative_path FROM clip_asset") }
        held.forEach(assetStore.retain)
        defer { held.forEach(assetStore.release) }
        // One moment of the history, however much is copied meanwhile.
        let database = package.appendingPathComponent(Self.backupDatabaseName)
        try await pool.vacuum(into: database.path)
        let copy = try DatabaseQueue(path: database.path)
        var report = HistoryBackupReport()
        let paths = try await copy.write { db -> [String] in
            try db.execute(sql: "DELETE FROM clip_trash")
            if onlyCollection { try db.execute(sql: "DELETE FROM clip_item WHERE is_collection = 0") }
            // The words for the search are made again from the cards.
            try db.execute(sql: "DELETE FROM clip_item_search")
            try db.execute(sql: "DELETE FROM clip_asset WHERE id NOT IN (SELECT asset_id FROM clip_asset_reference)")
            return try String.fetchAll(db, sql: "SELECT relative_path FROM clip_asset")
        }
        report.cards = try await copy.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clip_item") ?? 0 }
        // What was taken out is not left behind in the file either.
        try await copy.vacuum()
        try copy.close()

        let assets = package.appendingPathComponent(Self.backupAssetsName, isDirectory: true)
        for path in paths {
            let target = assets.appendingPathComponent(path)
            do {
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                // On the same disk this takes no time and no room.
                try files.copyItem(at: assetStore.fileURL(forRelativePath: path), to: target)
            } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
                throw error
            } catch {
                report.missingFiles += 1
            }
            try Task.checkCancellation()
        }
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: package)
        } else {
            try files.moveItem(at: package, to: destination)
        }
        return report
    }

    /// Adds the cards of a backup that are not there any more, with their labels, pins, folders and
    /// dates. Those whose time would be over start a new period, as cards from the trash do.
    @discardableResult
    public func restoreBackup(from package: URL, now: Date = Date()) async throws -> HistoryBackupReport {
        let files = FileManager.default
        let original = package.appendingPathComponent(Self.backupDatabaseName)
        guard files.fileExists(atPath: original.path) else { throw HistoryBackupError.notABackup }
        // An older backup has to be brought up to date first. That happens to a copy, so the backup
        // itself is as good as before afterwards.
        let folder = files.temporaryDirectory.appendingPathComponent("kopi-restore-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let database = folder.appendingPathComponent(Self.backupDatabaseName)
        try files.copyItem(at: original, to: database)
        let backup = try await Self.openBackup(at: database)
        defer { try? backup.close() }

        let entries = try await backup.read { db in try BackupEntry.all(db) }
        // Compared with the history as it was before. A backup may well hold two cards of the same
        // content, one of them with a label or a pin, and both of them come back.
        let missing = try await pool.read { db in try entries.filter { try !$0.exists(in: db) } }
        var report = HistoryBackupReport(alreadyThere: entries.count - missing.count)
        let folders = try await backup.read { db in try StoredRow.folders(db) }
        try await pool.write { db in for folder in folders { _ = try folder.addingFolder(to: db) } }
        for start in stride(from: 0, to: missing.count, by: 50) {
            let cards = try await backup.read { db in try missing[start..<min(start + 50, missing.count)].map { try BackupCard(db, id: $0.id) } }
            var ready: [(card: BackupCard, date: Date)] = [], leased: [String] = []
            for (offset, var card) in cards.enumerated() {
                for asset in card.assets {
                    do {
                        try await assetStore.adopt(asset, from: package.appendingPathComponent(Self.backupAssetsName, isDirectory: true))
                        leased.append(asset.relativePath)
                    } catch let error as AssetStoreError {
                        if case .insufficientSpace = error {
                            leased.forEach(assetStore.release)
                            throw error
                        }
                        report.missingFiles += 1
                        card.remove(asset)
                    }
                }
                // Cards that are renewed keep their order.
                if card.hasContent { ready.append((card, now.addingTimeInterval(Double(start + offset - missing.count) / 1_000))) }
            }
            defer { leased.forEach(assetStore.release) }
            let added = ready
            try await pool.write { db in
                let cutoff = try Self.retentionValue(db).expirationCutoff(now: now)?.addingTimeInterval(24 * 60 * 60)
                let session = try Self.currentSessionID(db)
                for (card, date) in added {
                    try card.insert(into: db)
                    try db.execute(sql: "DELETE FROM clip_trash WHERE item_id = ?", arguments: [card.id])
                    try Self.settle(db, itemID: card.id, session: session, cutoff: cutoff, renewedAt: date)
                }
            }
            report.cards += added.count
            try Task.checkCancellation()
        }
        // Files of cards that turned out to be in the trash, for instance.
        let garbage = try await pool.write { db in try Self.collectUnreferencedAssets(db) }
        await removeAssetFiles(garbage)
        return report
    }

    private static func openBackup(at url: URL) async throws -> DatabaseQueue {
        do {
            let queue = try DatabaseQueue(path: url.path)
            guard try await queue.read({ db in try db.tableExists("clip_item") && db.tableExists("kopi_metadata") }) else { throw HistoryBackupError.notABackup }
            guard try await !queue.read({ db in try HistoryStoreSchema.isNewer(db) }) else { throw HistoryBackupError.newerVersion }
            try HistoryStoreSchema.migrate(queue)
            return queue
        } catch is DatabaseError {
            throw HistoryBackupError.notABackup
        }
    }

    /// Makes a card that was just put back searchable, part of this session, and safe from the next
    /// round of upkeep.
    static func settle(_ db: Database, itemID: String, session: SessionID?, cutoff: Date?, renewedAt date: Date) throws {
        guard let row = try Row.fetchOne(db, sql: "SELECT row_id, search_text FROM clip_item WHERE id = ?", arguments: [itemID]) else { return }
        // Folded anew: the card may have been put away by a version with other rules for that.
        let folded = ClipboardSearchText.folded(row["search_text"])
        try indexSearchText(db, rowID: row["row_id"], foldedText: folded)
        try db.execute(sql: "UPDATE clip_item SET search_text_folded = ?, session_id = COALESCE(?, session_id) WHERE id = ?", arguments: [folded, session?.rawValue, itemID])
        guard let cutoff else { return }
        try db.execute(
            sql: "UPDATE clip_item SET last_copied_at = ? WHERE id = ? AND is_pinned = 0 AND is_collection = 0 AND last_copied_at < ?",
            arguments: [date.timeIntervalSinceReferenceDate, itemID, cutoff.timeIntervalSinceReferenceDate]
        )
    }
}

private extension StoredRow {
    static func folders(_ db: Database) throws -> [StoredRow] {
        try Row.fetchAll(db, sql: "SELECT * FROM clip_folder ORDER BY position").map { StoredRow(table: "clip_folder", row: $0) }
    }

    /// Adds a folder behind the others, unless there is one of the same name, which is the same
    /// folder then. Answers which one it is.
    func addingFolder(to db: Database) throws -> String? {
        guard case .text(let id)? = values["id"], case .text(let name)? = values["name"] else { return nil }
        if let known = try String.fetchOne(db, sql: "SELECT id FROM clip_folder WHERE id = ? OR name = ? COLLATE NOCASE ORDER BY id = ? DESC LIMIT 1", arguments: [id, name, id]) { return known }
        var folder = self
        folder.values["position"] = .integer(try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM clip_folder") ?? 0)
        try folder.insert(db)
        return id
    }
}

/// What it takes to find out whether a card of a backup is still there.
private struct BackupEntry {
    let id: String
    private let fingerprint: String
    private let isCollected: Bool
    private let isPinned: Bool
    private let label: String?

    static func all(_ db: Database) throws -> [BackupEntry] {
        try Row.fetchAll(db, sql: "SELECT id, fingerprint, is_collection, is_pinned, label FROM clip_item ORDER BY last_copied_at, row_id").map { row in
            BackupEntry(id: row["id"], fingerprint: row["fingerprint"], isCollected: row["is_collection"], isPinned: row["is_pinned"], label: row["label"])
        }
    }

    /// The same card, or one on the same shelf with the same content and nothing less to it: a pin
    /// or a label is what the card was kept for.
    func exists(in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM clip_item WHERE id = :id OR (fingerprint = :fingerprint AND is_collection = :collected
                AND is_pinned >= :pinned AND (:label IS NULL OR label = :label)))
            """, arguments: ["id": id, "fingerprint": fingerprint, "collected": isCollected, "pinned": isPinned, "label": label]) ?? false
    }
}

/// One card of a backup with everything it refers to.
private struct BackupCard {
    let id: String
    private var rows: [StoredRow]
    private var assetRows: [StoredRow]
    private let folder: StoredRow?
    private(set) var assets: [AssetReference]

    init(_ db: Database, id: String) throws {
        self.id = id
        rows = try StoredRow.all(of: id, in: db)
        folder = try Row.fetchOne(db, sql: "SELECT f.* FROM clip_folder f JOIN clip_item i ON i.folder_id = f.id WHERE i.id = ?", arguments: [id])
            .map { StoredRow(table: "clip_folder", row: $0) }
        let found = try Row.fetchAll(db, sql: "SELECT * FROM clip_asset WHERE id IN (SELECT asset_id FROM clip_asset_reference WHERE item_id = ?)", arguments: [id])
        assetRows = found.map { StoredRow(table: "clip_asset", row: $0) }
        assets = found.compactMap { row in
            guard let kind = AssetKind(rawValue: row["kind"]) else { return nil }
            return AssetReference(id: AssetID(rawValue: row["id"]), kind: kind, relativePath: row["relative_path"], byteCount: row["byte_count"],
                                  contentHash: row["content_hash"], createdAt: Date(timeIntervalSinceReferenceDate: row["created_at"]), originalPath: row["original_path"])
        }
    }

    /// Leaves out a file that is missing. The card of a copied file still says where the file was.
    mutating func remove(_ asset: AssetReference) {
        let assetID = asset.id.rawValue
        func refers(_ row: StoredRow, _ column: String) -> Bool { if case .text(assetID)? = row.values[column] { true } else { false } }
        assets.removeAll { $0.id == asset.id }
        assetRows.removeAll { refers($0, "id") }
        rows.removeAll { ($0.table == "clip_asset_reference" || $0.table == "clip_representation") && refers($0, "asset_id") }
        for index in rows.indices where rows[index].table == "clip_file" && refers(rows[index], "snapshot_asset_id") { rows[index].values["snapshot_asset_id"] = .null }
    }

    /// Whether anything is left that could be copied.
    var hasContent: Bool { rows.contains { $0.table == "clip_representation" || $0.table == "clip_file" } }

    func insert(into db: Database) throws {
        let folderID = try folder?.addingFolder(to: db).map(StoredRow.Value.text) ?? .null
        for row in assetRows { try row.insert(db) }
        for var row in rows {
            if row.table == "clip_item" {
                row.values["folder_id"] = folderID
                // Counted anew by every database.
                row.values["row_id"] = nil
            }
            try row.insert(db)
        }
    }
}
