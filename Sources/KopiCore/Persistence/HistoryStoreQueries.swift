import Foundation
import GRDB

/// Store layer helpers. Everything here is internal to the module: the public
/// surface of ``HistoryStore`` only exchanges domain snapshots.
extension HistoryStore {
    // MARK: - Metadata

    static func bootstrapMetadata(_ db: Database) throws {
        let isNewDatabase = try metadataValue(db, key: .sessionID) == nil
        if isNewDatabase {
            try setMetadataValue(db, key: .sessionID, value: SessionID().rawValue)
            // Nothing can be left over from a session that never ran.
            try setMetadataValue(db, key: .cleanShutdown, value: "1")
        }
        if try metadataValue(db, key: .retention) == nil {
            try setMetadataValue(db, key: .retention, value: HistoryRetention.default.rawValue)
        }
        if try metadataValue(db, key: .sessionStartedAt) == nil {
            try setMetadataValue(db, key: .sessionStartedAt, value: String(Date().timeIntervalSince1970))
        }
    }

    static func metadataValue(_ db: Database, key: MetadataKey) throws -> String? {
        try String.fetchOne(db, sql: "SELECT value FROM kopi_metadata WHERE key = ?", arguments: [key.rawValue])
    }

    static func setMetadataValue(_ db: Database, key: MetadataKey, value: String) throws {
        try db.execute(
            sql: "INSERT INTO kopi_metadata(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            arguments: [key.rawValue, value]
        )
    }

    static func removeMetadataValue(_ db: Database, key: MetadataKey) throws {
        try db.execute(sql: "DELETE FROM kopi_metadata WHERE key = ?", arguments: [key.rawValue])
    }

    static func currentSessionID(_ db: Database) throws -> SessionID? {
        try metadataValue(db, key: .sessionID).map { SessionID(rawValue: $0) }
    }

    static func retentionValue(_ db: Database) throws -> HistoryRetention {
        guard let raw = try metadataValue(db, key: .retention), let retention = HistoryRetention(rawValue: raw) else {
            return .default
        }
        return retention
    }

    static func ownCopyState(_ db: Database) throws -> OwnCopyState? {
        guard let itemID = try metadataValue(db, key: .ownCopyItemID),
              let changeCount = try metadataValue(db, key: .ownCopyChangeCount).flatMap(Int.init)
        else {
            return nil
        }
        return OwnCopyState(itemID: ClipboardItemID(rawValue: itemID), changeCount: changeCount)
    }

    static func setOwnCopy(_ db: Database, state: OwnCopyState) throws {
        try setMetadataValue(db, key: .ownCopyItemID, value: state.itemID.rawValue)
        try setMetadataValue(db, key: .ownCopyChangeCount, value: String(state.changeCount))
    }

    static func clearOwnCopy(_ db: Database) throws {
        try removeMetadataValue(db, key: .ownCopyItemID)
        try removeMetadataValue(db, key: .ownCopyChangeCount)
    }

    static func recordOwnCopyIfNeeded(_ db: Database, origin: CopyOrigin) throws {
        guard let itemID = origin.sourceItemID else { return }
        try setOwnCopy(db, state: OwnCopyState(itemID: itemID, changeCount: origin.changeCount))
    }

    static func clearOwnCopyIfDeleted(_ db: Database, itemIDs: [ClipboardItemID]) throws {
        guard let state = try ownCopyState(db), itemIDs.contains(state.itemID) else { return }
        try clearOwnCopy(db)
    }

    // MARK: - Item rows

    static func summaryRow(_ db: Database, id: ClipboardItemID) throws -> ClipItemSummaryRow? {
        try ClipItemSummaryRow.fetchOne(
            db,
            sql: ClipItemSummaryRow.summarySelect + " WHERE i.id = ?",
            arguments: [id.rawValue]
        )
    }

    static func itemIDs(_ db: Database, where condition: String, arguments: StatementArguments = []) throws -> [ClipboardItemID] {
        try String.fetchAll(db, sql: "SELECT id FROM clip_item WHERE \(condition)", arguments: arguments)
            .map { ClipboardItemID(rawValue: $0) }
    }

    static func encodeFileNames(_ names: [String]) -> String {
        guard !names.isEmpty, let data = try? JSONEncoder().encode(names), let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    /// Keeps the trigram index in step with the stored search text. Always called
    /// inside the same transaction as the content change.
    static func indexSearchText(_ db: Database, rowID: Int64, foldedText: String) throws {
        try db.execute(sql: "DELETE FROM clip_item_search WHERE rowid = ?", arguments: [rowID])
        try db.execute(sql: "INSERT INTO clip_item_search(rowid, search_text) VALUES (?, ?)", arguments: [rowID, foldedText])
    }

    static func assetsByID(_ db: Database, itemID: ClipboardItemID) throws -> [String: AssetReference] {
        let rows = try ClipAssetRow.fetchAll(
            db,
            sql: "SELECT a.* FROM clip_asset a JOIN clip_asset_reference r ON r.asset_id = a.id WHERE r.item_id = ?",
            arguments: [itemID.rawValue]
        )
        return Dictionary(rows.map { ($0.id, $0.reference) }, uniquingKeysWith: { first, _ in first })
    }

    static func representations(_ db: Database, itemID: ClipboardItemID) throws -> [ClipboardRepresentation] {
        let assets = try assetsByID(db, itemID: itemID)
        return try ClipRepresentationRow.fetchAll(
            db,
            sql: "SELECT * FROM clip_representation WHERE item_id = ? ORDER BY position",
            arguments: [itemID.rawValue]
        ).map { try $0.representation(assets: assets) }
    }

    static func fileReferences(_ db: Database, itemID: ClipboardItemID) throws -> [FileReference] {
        let assets = try assetsByID(db, itemID: itemID)
        return try ClipFileRow.fetchAll(
            db,
            sql: "SELECT * FROM clip_file WHERE item_id = ? ORDER BY position",
            arguments: [itemID.rawValue]
        ).map { $0.fileReference(snapshots: assets) }
    }

    static func fetchDetail(_ db: Database, itemID: ClipboardItemID) throws -> ClipboardItemDetail? {
        guard let row = try summaryRow(db, id: itemID) else { return nil }
        let searchText = try String.fetchOne(
            db,
            sql: "SELECT search_text FROM clip_item WHERE id = ?",
            arguments: [itemID.rawValue]
        ) ?? ""
        let assets = try assetsByID(db, itemID: itemID)
        let representations = try ClipRepresentationRow.fetchAll(
            db,
            sql: "SELECT * FROM clip_representation WHERE item_id = ? ORDER BY position",
            arguments: [itemID.rawValue]
        ).map { try $0.representation(assets: assets) }
        let files = try ClipFileRow.fetchAll(
            db,
            sql: "SELECT * FROM clip_file WHERE item_id = ? ORDER BY position",
            arguments: [itemID.rawValue]
        ).map { $0.fileReference(snapshots: assets) }
        return ClipboardItemDetail(
            summary: row.summary(),
            searchText: searchText,
            representations: representations,
            assets: assets.values.sorted { $0.id.rawValue < $1.id.rawValue },
            fileReferences: files
        )
    }

    // MARK: - Paging and searching

    private static let rankedMatchLimit = 2_000

    static func fetchPage(_ db: Database, query: HistoryQuery) throws -> HistoryPageResult {
        let limit = min(max(query.page.limit, 1), 500)
        let offset = max(query.page.offset, 0)
        var join = ""
        var conditions: [String] = []
        var arguments: [String: (any DatabaseValueConvertible)?] = [:]
        var mode: HistorySearchMode = .listing

        switch query.scope {
        case .allClipboard:
            break
        case .pinned:
            conditions.append("i.is_pinned = 1")
        case .collection:
            conditions.append("i.is_collection = 1")
        }
        if !query.includesCollection { conditions.append("i.is_collection = 0") }
        let search = SearchSyntax(query.text)
        if !query.kinds.isEmpty || !search.kinds.isEmpty {
            let wanted = query.kinds.isEmpty ? search.kinds : (search.kinds.isEmpty ? query.kinds : query.kinds.intersection(search.kinds))
            let kinds = wanted.map(\.rawValue).sorted()
            let placeholders = kinds.enumerated().map { ":kind\($0.offset)" }.joined(separator: ", ")
            conditions.append("i.kind IN (\(placeholders))")
            for (index, kind) in kinds.enumerated() {
                arguments["kind\(index)"] = kind
            }
        }

        if let identifier = query.sourceAppBundleIdentifier {
            if SourceAppInfo.canonicalBundleIdentifier(identifier) == SourceAppInfo.kopiBundleIdentifier {
                let identifiers = SourceAppInfo.kopiBundleIdentifiers
                let placeholders = identifiers.indices.map { ":app\($0)" }.joined(separator: ", ")
                conditions.append("i.id IN (SELECT item_id FROM clip_item_source WHERE bundle_id IN (\(placeholders)))")
                for (index, identifier) in identifiers.enumerated() { arguments["app\(index)"] = identifier }
            } else {
                conditions.append("i.id IN (SELECT item_id FROM clip_item_source WHERE bundle_id = :sourceApp)")
                arguments["sourceApp"] = identifier
            }
        }
        if let folderID = query.folderID {
            conditions.append("i.folder_id = :folder")
            arguments["folder"] = folderID.rawValue
        }
        if !search.applications.isEmpty {
            let identifiers = try applications(db, named: search.applications)
            let placeholders = identifiers.indices.map { ":named\($0)" }.joined(separator: ", ")
            conditions.append("i.id IN (SELECT item_id FROM clip_item_source WHERE bundle_id IN (\(placeholders)))")
            for (index, identifier) in identifiers.enumerated() { arguments["named\(index)"] = identifier }
        }
        if !search.folders.isEmpty {
            let wanted = search.folders.map(ClipboardSearchText.folded)
            let folders = try Row.fetchAll(db, sql: "SELECT id, name FROM clip_folder").filter { row in
                let name = ClipboardSearchText.folded(row["name"])
                return wanted.contains(where: name.contains)
            }.map { $0["id"] as String }
            conditions.append("i.folder_id IN (\(folders.indices.map { ":folder\($0)" }.joined(separator: ", ")))")
            for (index, folder) in folders.enumerated() { arguments["folder\(index)"] = folder }
        }
        if let isPinned = search.isPinned { conditions.append("i.is_pinned = \(isPinned ? 1 : 0)") }
        if let isCollected = search.isCollected { conditions.append("i.is_collection = \(isCollected ? 1 : 0)") }
        if let from = search.from {
            conditions.append("i.last_copied_at >= :from")
            arguments["from"] = from.timeIntervalSinceReferenceDate
        }
        if let until = search.until {
            conditions.append("i.last_copied_at < :until")
            arguments["until"] = until.timeIntervalSinceReferenceDate
        }

        if !search.terms.isEmpty {
            if let pattern = ClipboardSearchText.fullTextPattern(forAll: search.terms) {
                mode = .fullTextIndex
                join = " JOIN clip_item_search ON clip_item_search.rowid = i.row_id"
                conditions.append("clip_item_search MATCH :pattern")
                arguments["pattern"] = pattern
            } else {
                mode = .scan
            }
            // The index knows nothing shorter than three characters.
            for (index, term) in search.terms.filter({ !ClipboardSearchText.usesFullTextIndex($0) }).enumerated() {
                conditions.append("instr(i.search_text_folded, :needle\(index)) > 0")
                arguments["needle\(index)"] = ClipboardSearchText.scanNeedle(for: term)
            }
        }
        for (index, term) in search.excluded.enumerated() {
            if let pattern = ClipboardSearchText.fullTextPattern(for: term) {
                conditions.append("i.row_id NOT IN (SELECT rowid FROM clip_item_search WHERE clip_item_search MATCH :excluded\(index))")
                arguments["excluded\(index)"] = pattern
            } else {
                conditions.append("instr(i.search_text_folded, :excluded\(index)) = 0")
                arguments["excluded\(index)"] = ClipboardSearchText.scanNeedle(for: term)
            }
        }

        let whereClause = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
        let totalCount = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM clip_item i\(join)\(whereClause)",
            arguments: StatementArguments(arguments)
        ) ?? 0
        var orderClause = Self.orderClause(for: query.sort)
        // Cards with the words next to each other, as they were typed, come first. Every text that
        // was found has to be looked at for that, so not when there are very many.
        if search.terms.count > 1, totalCount <= rankedMatchLimit {
            orderClause = "(instr(i.search_text_folded, :passage) = 0), " + orderClause
            arguments["passage"] = ClipboardSearchText.folded(search.terms.joined(separator: " "))
        }
        let rows = try ClipItemSummaryRow.fetchAll(
            db,
            sql: "\(ClipItemSummaryRow.summarySelect)\(join)\(whereClause) ORDER BY \(orderClause) LIMIT \(limit) OFFSET \(offset)",
            arguments: StatementArguments(arguments)
        )
        return HistoryPageResult(
            items: rows.map { $0.summary() },
            totalCount: totalCount,
            page: HistoryPage(offset: offset, limit: limit),
            searchMode: mode
        )
    }

    /// Bundle identifiers of the applications a search names. Compared here and not by SQLite, which
    /// only knows upper and lower case, and no accents, of the English alphabet.
    private static func applications(_ db: Database, named names: [String]) throws -> [String] {
        let wanted = names.map(ClipboardSearchText.folded)
        let rows = try Row.fetchAll(db, sql: "SELECT DISTINCT bundle_id, name FROM clip_item_source")
        return Set(rows.compactMap { row -> String? in
            let identifier: String = row["bundle_id"]
            let name = ClipboardSearchText.folded(row["name"] ?? "")
            return wanted.contains { name.contains($0) || identifier.lowercased() == $0 } ? identifier : nil
        }).sorted()
    }

    static func orderClause(for sort: HistorySort) -> String {
        switch sort {
        case .recentlyCopied: "i.last_copied_at DESC, i.row_id DESC"
        case .recentlyPinned: "i.is_pinned DESC, i.pinned_at DESC, i.last_copied_at DESC, i.row_id DESC"
        }
    }

    // MARK: - Inserting

    /// Stores one insertion inside the caller's transaction.
    ///
    /// This is the single path both capture and the collection use, so a card is
    /// always written the same way whichever way it was created. Collapsing matches
    /// unedited content of the same fingerprint; a collection insertion only matches
    /// collected cards, and an ordinary capture only history cards.
    static func insertItem(_ db: Database, _ insertion: ClipboardItemInsertion) throws -> HistoryInsertionResult {
        let fingerprint = insertion.fingerprint

        if !insertion.carriesNoContent,
           let existing = try collapseCandidate(db, fingerprint: fingerprint, destination: insertion.destination, label: insertion.label) {
            if insertion.origin.isExternal {
                try db.execute(
                    // Copying something again makes it part of the current session too.
                    sql: """
                    UPDATE clip_item SET session_id = COALESCE(?, session_id), last_copied_at = ?, updated_at = ? WHERE row_id = ?
                    """,
                    arguments: [
                        try currentSessionID(db)?.rawValue,
                        insertion.capturedAt.timeIntervalSinceReferenceDate,
                        insertion.capturedAt.timeIntervalSinceReferenceDate,
                        existing.rowID
                    ]
                )
                try recordSource(db, insertion.sourceApp, of: ClipboardItemID(rawValue: existing.id), at: insertion.capturedAt)
            }
            try recordOwnCopyIfNeeded(db, origin: insertion.origin)
            let refreshed = try summaryRow(db, id: ClipboardItemID(rawValue: existing.id)) ?? existing
            return .collapsed(refreshed.summary())
        }

        let sessionID = try currentSessionID(db) ?? SessionID()
        let searchText = insertion.composedSearchText
        let folded = ClipboardSearchText.folded(searchText)
        try db.execute(
            sql: """
            INSERT INTO clip_item(
                id, kind, label, excerpt, search_text, search_text_folded, fingerprint, primary_url,
                file_names_json, source_app_bundle_id, source_app_name, source_app_process_id,
                is_pinned, pinned_at, is_edited, is_collection, session_id, created_at, last_copied_at, updated_at, recognized_text
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, NULL, 0, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                insertion.id.rawValue,
                insertion.kind.rawValue,
                insertion.label,
                insertion.excerpt,
                searchText,
                folded,
                fingerprint.rawValue,
                insertion.url?.absoluteString,
                encodeFileNames(insertion.fileReferences.map(\.displayName)),
                insertion.sourceApp?.bundleIdentifier,
                insertion.sourceApp?.name,
                insertion.sourceApp?.processIdentifier.map { Int($0) },
                insertion.destination.isCollection ? 1 : 0,
                sessionID.rawValue,
                insertion.capturedAt.timeIntervalSinceReferenceDate,
                insertion.capturedAt.timeIntervalSinceReferenceDate,
                insertion.capturedAt.timeIntervalSinceReferenceDate,
                insertion.recognizedText
            ]
        )
        let rowID = db.lastInsertedRowID
        try indexSearchText(db, rowID: rowID, foldedText: folded)
        try recordSource(db, insertion.sourceApp, of: insertion.id, at: insertion.capturedAt)
        try writeChildren(
            db,
            itemID: insertion.id,
            representations: insertion.representations,
            fileReferences: insertion.fileReferences
        )
        try recordOwnCopyIfNeeded(db, origin: insertion.origin)

        guard let row = try summaryRow(db, id: insertion.id) else {
            throw HistoryStoreError.invalidInsertion("insert did not persist \(insertion.id)")
        }
        return .inserted(row.summary())
    }

    /// Remembers that a card was copied from an application, and shows it as the card's source.
    /// The same text is often copied in more than one, and filtering by either has to find it.
    static func recordSource(_ db: Database, _ app: SourceAppInfo?, of itemID: ClipboardItemID, at date: Date) throws {
        guard let app, let identifier = app.bundleIdentifier, !identifier.isEmpty else { return }
        try db.execute(
            sql: """
            INSERT INTO clip_item_source(item_id, bundle_id, name, last_copied_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(item_id, bundle_id) DO UPDATE SET name = COALESCE(excluded.name, name), last_copied_at = excluded.last_copied_at
            """,
            arguments: [itemID.rawValue, identifier, app.name, date.timeIntervalSinceReferenceDate]
        )
        try db.execute(
            sql: "UPDATE clip_item SET source_app_bundle_id = ?, source_app_name = ?, source_app_process_id = ? WHERE id = ?",
            arguments: [identifier, app.name, app.processIdentifier.map { Int($0) }, itemID.rawValue]
        )
    }

    /// The card an insertion of this content collapses onto: the newest unedited card
    /// of the same fingerprint. The shelf and history are kept apart: a collection
    /// insertion only considers cards already on the shelf, and an ordinary copy only
    /// history cards, so a fresh copy always shows up among the recent ones, which is all
    /// the radial picker offers. An explicitly supplied label
    /// must also match, so a labeled manual addition cannot silently lose its label or
    /// rename another collected card.
    static func collapseCandidate(
        _ db: Database,
        fingerprint: ContentFingerprint,
        destination: CaptureDestination,
        label: String? = nil
    ) throws -> ClipItemSummaryRow? {
        // Named, because SQLite may otherwise walk through the whole history by date for the
        // sake of the ordering below, on every single copy.
        var sql = ClipItemSummaryRow.summarySelect + " INDEXED BY clip_item_fingerprint WHERE i.fingerprint = ? AND i.is_edited = 0"
        var arguments: StatementArguments = [fingerprint.rawValue]
        if let label {
            sql += " AND i.label = ?"
            arguments += [label]
        }
        sql += " AND i.is_collection = \(destination.isCollection ? 1 : 0)"
        sql += " ORDER BY i.last_copied_at DESC, i.row_id DESC LIMIT 1"
        return try ClipItemSummaryRow.fetchOne(db, sql: sql, arguments: arguments)
    }

    // MARK: - Writing children

    static func writeChildren(
        _ db: Database,
        itemID: ClipboardItemID,
        representations: [ClipboardRepresentation],
        fileReferences: [FileReference]
    ) throws {
        for (position, representation) in representations.enumerated() {
            var inlineText: String?
            var inlineData: Data?
            var assetID: String?
            switch representation.payload {
            case .text(let value):
                inlineText = value
            case .data(let bytes):
                inlineData = bytes
            case .asset(let reference):
                assetID = reference.id.rawValue
                try registerAsset(db, reference, itemID: itemID, role: .representation)
            }
            try db.execute(
                sql: """
                INSERT INTO clip_representation(item_id, position, kind, content_hash, byte_count, inline_text, inline_data, asset_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    itemID.rawValue,
                    position,
                    representation.kind.rawValue,
                    representation.contentHash,
                    representation.byteCount,
                    inlineText,
                    inlineData,
                    assetID
                ]
            )
        }
        for (position, file) in fileReferences.enumerated() {
            if let snapshot = file.snapshot {
                try registerAsset(db, snapshot, itemID: itemID, role: .fileSnapshot)
            }
            try db.execute(
                sql: """
                INSERT INTO clip_file(item_id, position, path, display_name, byte_size, is_directory, snapshot_asset_id)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    itemID.rawValue,
                    position,
                    file.path,
                    file.displayName,
                    file.byteSize,
                    file.isDirectory,
                    file.snapshot?.id.rawValue
                ]
            )
        }
    }

    /// Records an asset and that a card uses it. Content stored before under another name
    /// moves to the file just written, which is known to be complete.
    static func registerAsset(_ db: Database, _ asset: AssetReference, itemID: ClipboardItemID, role: AssetReferenceRole) throws {
        try db.execute(
            sql: """
            INSERT INTO clip_asset(id, kind, relative_path, byte_count, content_hash, original_path, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET relative_path = excluded.relative_path WHERE kind = excluded.kind
            """,
            arguments: [
                asset.id.rawValue,
                asset.kind.rawValue,
                asset.relativePath,
                asset.byteCount,
                asset.contentHash,
                asset.originalPath,
                asset.createdAt.timeIntervalSinceReferenceDate
            ]
        )
        try db.execute(
            sql: "INSERT OR IGNORE INTO clip_asset_reference(asset_id, item_id, role) VALUES (?, ?, ?)",
            arguments: [asset.id.rawValue, itemID.rawValue, role.rawValue]
        )
    }

    /// Whether a link's plain text is its address rather than a title of its own. Links
    /// edited by earlier versions may hold their label instead, which was never meant to
    /// be what pasting them produces.
    static func plainTextFollowsAddress(_ text: String?, of row: ClipItemSummaryRow) -> Bool {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return true }
        return text == row.primaryURL || text == row.label
    }

    /// The flavours an edited card is copied as. A link's title is what rich-text
    /// applications show; plain text always stays the content itself.
    static func rebuiltRepresentations(
        kind: ClipboardItemKind,
        text: String,
        url: URL?,
        linkTitle: String? = nil,
        richText: RichTextDocument?
    ) -> [ClipboardRepresentation] {
        switch kind {
        case .text:
            return [ClipboardRepresentation(kind: .plainText, payload: .text(text))]
        case .richText:
            let document = richText ?? RichTextDocument(plainText: text)
            let plain = document.plainText.isEmpty ? text : document.plainText
            return [
                ClipboardRepresentation(kind: .plainText, payload: .text(plain)),
                ClipboardRepresentation(kind: .html, payload: .text(document.html())),
                ClipboardRepresentation(kind: .rtf, payload: .data(document.rtf()))
            ]
        case .link:
            guard let url else {
                return [ClipboardRepresentation(kind: .plainText, payload: .text(text))]
            }
            let plain = text.isEmpty ? url.absoluteString : text
            let document = richText ?? RichTextDocument(runs: [RichTextDocument.Run(text: linkTitle ?? plain, linkURL: url)])
            return [
                ClipboardRepresentation(kind: .plainText, payload: .text(plain)),
                ClipboardRepresentation(kind: .link, payload: .text(url.absoluteString)),
                ClipboardRepresentation(kind: .html, payload: .text(document.html())),
                ClipboardRepresentation(kind: .rtf, payload: .data(document.rtf()))
            ]
        case .image, .files:
            return []
        }
    }

    // MARK: - Deleting and retention

    private static let deletionBatchSize = 500

    static func deleteItems(_ db: Database, itemIDs: [ClipboardItemID]) throws -> AssetGarbageCollection {
        guard !itemIDs.isEmpty else { return AssetGarbageCollection() }
        // In batches, so clearing a very long history cannot run into SQLite's limit on
        // the number of arguments of one statement.
        for start in stride(from: 0, to: itemIDs.count, by: deletionBatchSize) {
            let ids = itemIDs[start..<min(start + deletionBatchSize, itemIDs.count)].map(\.rawValue)
            let placeholders = databaseQuestionMarks(count: ids.count)
            try db.execute(
                sql: "DELETE FROM clip_item_search WHERE rowid IN (SELECT row_id FROM clip_item WHERE id IN (\(placeholders)))",
                arguments: StatementArguments(ids)
            )
            try db.execute(sql: "DELETE FROM clip_item WHERE id IN (\(placeholders))", arguments: StatementArguments(ids))
        }
        try clearOwnCopyIfDeleted(db, itemIDs: itemIDs)
        return try collectUnreferencedAssets(db)
    }

    /// Assets that no card references any more, not even a deleted one that can still be
    /// brought back. A pinned card protects its assets by referencing them, so nothing here
    /// can belong to one.
    static func collectUnreferencedAssets(_ db: Database) throws -> AssetGarbageCollection {
        let doomed = try ClipAssetRow.fetchAll(
            db,
            sql: """
            SELECT * FROM clip_asset
            WHERE NOT EXISTS (SELECT 1 FROM clip_asset_reference r WHERE r.asset_id = clip_asset.id)
                AND NOT EXISTS (SELECT 1 FROM clip_trash_asset t WHERE t.asset_id = clip_asset.id)
            """
        )
        guard !doomed.isEmpty else { return AssetGarbageCollection() }
        for asset in doomed {
            try db.execute(sql: "DELETE FROM clip_asset WHERE id = ?", arguments: [asset.id])
        }
        return AssetGarbageCollection(
            assetIDs: doomed.map { AssetID(rawValue: $0.id) },
            relativePaths: doomed.map(\.relativePath)
        )
    }

    /// Applies retention. Pinned and collected cards are never considered.
    static func cleanup(
        _ db: Database,
        trigger: HistoryCleanupTrigger,
        retention: HistoryRetention,
        now: Date,
        sessionID: SessionID?
    ) throws -> (HistoryCleanupReport, AssetGarbageCollection) {
        let unprotected = "is_pinned = 0 AND is_collection = 0"
        let itemIDs: [ClipboardItemID]
        if retention.isSessionScoped {
            if let sessionID {
                itemIDs = try Self.itemIDs(db, where: "\(unprotected) AND session_id <> ?", arguments: [sessionID.rawValue])
            } else {
                itemIDs = try Self.itemIDs(db, where: unprotected)
            }
        } else if let cutoff = retention.expirationCutoff(now: now) {
            itemIDs = try Self.itemIDs(db, where: "\(unprotected) AND last_copied_at < ?", arguments: [cutoff.timeIntervalSinceReferenceDate])
        } else {
            itemIDs = []
        }
        // History that ends with the session does not live on among the deleted cards.
        if retention.isSessionScoped, trigger == .startup || trigger == .sessionEnd { try emptyTrash(db) }
        var garbage = try deleteItems(db, itemIDs: itemIDs)
        if itemIDs.isEmpty, retention.isSessionScoped { garbage = try collectUnreferencedAssets(db) }
        let report = HistoryCleanupReport(
            trigger: trigger,
            retention: retention,
            cutoff: retention.expirationCutoff(now: now),
            removedItemIDs: itemIDs,
            removedAssetIDs: garbage.assetIDs
        )
        return (report, garbage)
    }
}

extension ClipboardItemInsertion {
    /// Text indexed for search: content, URL, label and file names.
    var composedSearchText: String {
        ClipboardSearchText.searchText(
            text: text,
            url: url,
            label: label,
            fileNames: fileReferences.map(\.displayName),
            recognizedText: recognizedText
        )
    }

    /// Card excerpt.
    var excerpt: String {
        let names = fileReferences.map(\.displayName)
        let source = text ?? url?.absoluteString ?? (names.isEmpty ? (label ?? "") : names.joined(separator: ", "))
        return ClipboardSearchText.excerpt(from: source)
    }

    var validationError: HistoryStoreError? {
        switch kind {
        case .text:
            guard text != nil || representations.contains(where: { $0.kind == .plainText }) else {
                return .invalidInsertion("a text card needs text or a plain-text representation")
            }
        case .richText, .image:
            guard !representations.isEmpty else {
                return .invalidInsertion("a \(kind.rawValue) card needs at least one representation")
            }
        case .link:
            guard url != nil || representations.contains(where: { $0.kind == .link }) else {
                return .invalidInsertion("a link card needs a URL")
            }
        case .files:
            guard !fileReferences.isEmpty else {
                return .invalidInsertion("a files card needs at least one file reference")
            }
        }
        if let id = origin.sourceItemID, origin.changeCount < 0 {
            return .invalidInsertion("own copy \(id) has a negative pasteboard change count")
        }
        return nil
    }
}
