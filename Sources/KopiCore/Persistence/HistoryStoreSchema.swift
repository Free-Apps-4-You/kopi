import Foundation
import GRDB

/// Database schema of the history store.
enum HistoryStoreSchema {
    static func migrate(_ writer: any DatabaseWriter) throws {
        try migrator().migrate(writer)
    }

    /// Steps that version 0.2 and a build before it took under names of their own. A history that began
    /// with one of them still lists them, which does not make it one of the future.
    private static let earlySteps: Set<String> = ["v3_copily_metadata", "v4_kopi_metadata"]

    /// Whether a later version of Kopi has worked on this database.
    static func isNewer(_ db: Database) throws -> Bool {
        let migrator = migrator()
        return try !migrator.appliedIdentifiers(db).subtracting(migrator.migrations).subtracting(earlySteps).isEmpty
    }

    private static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: schemaV1)
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: schemaV2)
        }
        migrator.registerMigration("v3") { db in
            try refoldSearchText(db)
            try db.execute(sql: schemaV3)
        }
        migrator.registerMigration("v4") { db in
            try db.execute(sql: schemaV4)
        }
        migrator.registerMigration("v5") { db in
            try db.execute(sql: schemaV5)
            // The rules of folding changed, and the addresses of links are searched in readable form.
            for row in try Row.fetchAll(db, sql: "SELECT row_id, search_text, primary_url FROM clip_item WHERE kind = 'link' AND instr(primary_url, '%') > 0") {
                guard let address: String = row["primary_url"], let readable = address.removingPercentEncoding, readable != address else { continue }
                try db.execute(sql: "UPDATE clip_item SET search_text = ? WHERE row_id = ?", arguments: [(row["search_text"] as String) + "\n" + readable, row["row_id"] as Int64])
            }
            try refoldSearchText(db)
        }
        return migrator
    }

    /// `clip_item.row_id` is an autoincrementing rowid that never changes, so the
    /// FTS5 index can address items by rowid while `clip_item.id` stays the stable
    /// public identifier.
    private static let schemaV1 = """
    CREATE TABLE kopi_metadata(
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL
    );

    CREATE TABLE clip_item(
        row_id INTEGER PRIMARY KEY AUTOINCREMENT,
        id TEXT NOT NULL UNIQUE,
        kind TEXT NOT NULL,
        label TEXT,
        excerpt TEXT NOT NULL,
        search_text TEXT NOT NULL,
        search_text_folded TEXT NOT NULL,
        fingerprint TEXT NOT NULL,
        primary_url TEXT,
        file_names_json TEXT NOT NULL DEFAULT '[]',
        source_app_bundle_id TEXT,
        source_app_name TEXT,
        source_app_process_id INTEGER,
        is_pinned INTEGER NOT NULL DEFAULT 0,
        pinned_at REAL,
        is_edited INTEGER NOT NULL DEFAULT 0,
        session_id TEXT NOT NULL,
        created_at REAL NOT NULL,
        last_copied_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE INDEX clip_item_fingerprint ON clip_item(fingerprint);
    CREATE INDEX clip_item_last_copied ON clip_item(last_copied_at DESC);
    CREATE INDEX clip_item_pinned ON clip_item(is_pinned, pinned_at DESC);

    CREATE TABLE clip_asset(
        id TEXT PRIMARY KEY NOT NULL,
        kind TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        byte_count INTEGER NOT NULL,
        content_hash TEXT NOT NULL,
        original_path TEXT,
        created_at REAL NOT NULL
    );

    CREATE TABLE clip_representation(
        item_id TEXT NOT NULL REFERENCES clip_item(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        kind TEXT NOT NULL,
        content_hash TEXT NOT NULL,
        byte_count INTEGER NOT NULL,
        inline_text TEXT,
        inline_data BLOB,
        asset_id TEXT REFERENCES clip_asset(id) ON DELETE SET NULL,
        PRIMARY KEY (item_id, position)
    );

    CREATE TABLE clip_file(
        item_id TEXT NOT NULL REFERENCES clip_item(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        path TEXT NOT NULL,
        display_name TEXT NOT NULL,
        byte_size INTEGER,
        is_directory INTEGER NOT NULL DEFAULT 0,
        snapshot_asset_id TEXT REFERENCES clip_asset(id) ON DELETE SET NULL,
        PRIMARY KEY (item_id, position)
    );

    CREATE TABLE clip_asset_reference(
        asset_id TEXT NOT NULL REFERENCES clip_asset(id) ON DELETE CASCADE,
        item_id TEXT NOT NULL REFERENCES clip_item(id) ON DELETE CASCADE,
        role TEXT NOT NULL,
        PRIMARY KEY (asset_id, item_id, role)
    );

    CREATE INDEX clip_asset_reference_item ON clip_asset_reference(item_id);

    CREATE VIRTUAL TABLE clip_item_search USING fts5(search_text, tokenize='trigram');
    """

    /// The collection shelf: cards marked here are kept out of retention and
    /// Clear History, the way pinned cards are.
    private static let schemaV2 = """
    ALTER TABLE clip_item ADD COLUMN is_collection INTEGER NOT NULL DEFAULT 0;
    CREATE INDEX clip_item_collection ON clip_item(is_collection, last_copied_at DESC);
    """

    /// Indexes for the questions the panel asks on every reload. Without them SQLite
    /// reads past each card's stored text to reach the columns behind it, so a history
    /// of large copies made every reload slower.
    private static let schemaV3 = """
    CREATE INDEX clip_item_kind ON clip_item(kind, is_collection, last_copied_at DESC);
    CREATE INDEX clip_item_source_app ON clip_item(source_app_bundle_id, source_app_name);
    CREATE INDEX clip_asset_path ON clip_asset(relative_path);
    """

    /// - `clip_item_source`: every application a card was copied from. The card itself names
    ///   the last one; filtering by any of them finds it.
    /// - `clip_folder`: named folders of the collection.
    /// - `recognized_text`: what was read in an image, `NULL` until somebody looked.
    /// - `clip_trash`: deleted cards that can still be brought back. They are kept apart from
    ///   the cards, so no other question has to know about them, and hold on to their files
    ///   through `clip_trash_asset`.
    private static let schemaV4 = """
    CREATE TABLE clip_item_source(
        item_id TEXT NOT NULL REFERENCES clip_item(id) ON DELETE CASCADE,
        bundle_id TEXT NOT NULL,
        name TEXT,
        last_copied_at REAL NOT NULL,
        PRIMARY KEY (item_id, bundle_id)
    ) WITHOUT ROWID;
    CREATE INDEX clip_item_source_bundle ON clip_item_source(bundle_id, name);
    INSERT INTO clip_item_source(item_id, bundle_id, name, last_copied_at)
        SELECT id, source_app_bundle_id, source_app_name, last_copied_at FROM clip_item
        WHERE source_app_bundle_id IS NOT NULL AND source_app_bundle_id != '';

    CREATE TABLE clip_folder(
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        color TEXT NOT NULL,
        symbol TEXT NOT NULL,
        position INTEGER NOT NULL
    );
    ALTER TABLE clip_item ADD COLUMN folder_id TEXT REFERENCES clip_folder(id) ON DELETE SET NULL;
    CREATE INDEX clip_item_folder ON clip_item(folder_id, last_copied_at DESC) WHERE folder_id IS NOT NULL;

    ALTER TABLE clip_item ADD COLUMN recognized_text TEXT;
    CREATE INDEX clip_item_unread_image ON clip_item(last_copied_at DESC) WHERE kind = 'image' AND recognized_text IS NULL;

    CREATE TABLE clip_trash(
        item_id TEXT PRIMARY KEY NOT NULL,
        deleted_at REAL NOT NULL,
        summary BLOB NOT NULL,
        content BLOB NOT NULL
    );
    CREATE INDEX clip_trash_deleted ON clip_trash(deleted_at DESC);
    CREATE TABLE clip_trash_asset(
        item_id TEXT NOT NULL REFERENCES clip_trash(item_id) ON DELETE CASCADE,
        asset_id TEXT NOT NULL REFERENCES clip_asset(id),
        PRIMARY KEY (item_id, asset_id)
    ) WITHOUT ROWID;
    CREATE INDEX clip_trash_asset_asset ON clip_trash_asset(asset_id);
    """

    /// Indexes for what refers to an asset. SQLite looks for references itself whenever an asset is
    /// removed, and read through all of the stored content for every single one. Emptying the trash
    /// took seconds, during which nothing that was copied could be saved.
    private static let schemaV5 = """
    CREATE INDEX clip_representation_asset ON clip_representation(asset_id);
    CREATE INDEX clip_file_snapshot ON clip_file(snapshot_asset_id);
    """

    /// Stored search text follows the folding rules of ``ClipboardSearchText``, so cards
    /// saved before accents were folded are found by the same queries as new ones.
    private static func refoldSearchText(_ db: Database) throws {
        for rowID in try Int64.fetchAll(db, sql: "SELECT row_id FROM clip_item") {
            guard let text = try String.fetchOne(db, sql: "SELECT search_text FROM clip_item WHERE row_id = ?", arguments: [rowID]) else { continue }
            let folded = ClipboardSearchText.folded(text)
            let stored = try String.fetchOne(db, sql: "SELECT search_text_folded FROM clip_item WHERE row_id = ?", arguments: [rowID])
            // Compared by bytes: Swift treats differently composed text as equal.
            guard stored.map({ !$0.utf8.elementsEqual(folded.utf8) }) ?? true else { continue }
            try db.execute(sql: "UPDATE clip_item SET search_text_folded = ? WHERE row_id = ?", arguments: [folded, rowID])
            try HistoryStore.indexSearchText(db, rowID: rowID, foldedText: folded)
        }
    }
}

/// Keys of the `kopi_metadata` table.
enum MetadataKey: String {
    case sessionID = "session_id"
    case sessionStartedAt = "session_started_at"
    case cleanShutdown = "clean_shutdown"
    case retention = "retention"
    case ownCopyItemID = "own_copy_item_id"
    case ownCopyChangeCount = "own_copy_change_count"
    case imageBeingRead = "image_being_read"
    case imageFilesRepaired = "image_files_repaired"
}

/// Role of an asset reference, so an asset can be shared by representations and
/// by pinned file snapshots at the same time.
enum AssetReferenceRole: String {
    case representation
    case fileSnapshot = "file_snapshot"
}
