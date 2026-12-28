import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Review findings in storage")
struct ReviewStorageTests {
    private func image(_ workspace: TempWorkspace, _ size: Int = 8) async throws -> ClipboardItemID {
        let asset = try await workspace.assetStore.importData(pngData(width: size, height: size), kind: .image, fileExtension: "png")
        return try await workspace.store.insert(imageInsertion(asset: asset.reference)).itemID
    }

    @Test("Removing files looks their users up instead of reading through all of the history")
    func indexes() async throws {
        let workspace = try TempWorkspace()
        let plans = try await workspace.store.pool.read { db in
            try ["UPDATE clip_representation SET asset_id = NULL WHERE asset_id = 'x'", "UPDATE clip_file SET snapshot_asset_id = NULL WHERE snapshot_asset_id = 'x'",
                 "SELECT id FROM clip_item INDEXED BY clip_item_unread_image WHERE kind = 'image' AND recognized_text IS NULL ORDER BY last_copied_at DESC LIMIT 1"].map { sql in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(sql)").map { $0["detail"] as String }.joined(separator: "; ")
            }
        }
        for plan in plans { #expect(plan.contains("INDEX") && !plan.contains("TEMP"), "\(plan)") }
    }

    @Test("What is cleared cannot be read in the file any more, and the file shrinks")
    func clearedForGood() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        _ = try await store.beginSession()
        for index in 0..<300 { try await store.insert(textInsertion("SECRET-TOKEN-\(index) " + String(repeating: "filler \(index) ", count: 400))) }
        let image = try await image(workspace)
        try await store.setRecognizedText("SECRET-TOKEN in a picture", for: image)
        let size = { (try? FileManager.default.attributesOfItem(atPath: workspace.databasePath)[.size] as? Int) ?? 0 }
        _ = try await store.endSession()
        let before = size()
        _ = try await store.beginSession()
        _ = try await store.clearHistory()
        for suffix in ["", "-wal"] {
            let bytes = (try? Data(contentsOf: URL(fileURLWithPath: workspace.databasePath + suffix))) ?? Data()
            for needle in ["SECRET-TOKEN", "secret-token"] { #expect(bytes.range(of: Data(needle.utf8)) == nil, "\(needle) in \(suffix)") }
        }
        #expect(size() * 4 < before)
        // It still works afterwards.
        try await store.insert(textInsertion("after"))
        #expect(try await store.page(HistoryQuery(text: "after")).totalCount == 1)
    }

    /// Overwrites the beginning of one of the tables the search index consists of.
    private func damageSearchIndex(_ part: String, of store: HistoryStore) async throws {
        _ = try await store.endSession()
        let place = try await store.pool.read { db in
            try (Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE name = ?", arguments: ["clip_item_search_\(part)"]) ?? 0, Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0)
        }
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: store.path))
        try file.seek(toOffset: UInt64((place.0 - 1) * place.1))
        try file.write(contentsOf: Data(repeating: 0xA7, count: place.1))
        try file.close()
    }

    private func isSound(_ store: HistoryStore) async throws -> Bool { try await store.pool.read { db in try String.fetchAll(db, sql: "PRAGMA integrity_check") } == ["ok"] }

    static let searchIndexParts = ["data", "content", "docsize", "idx", "config"]

    @Test("A damaged search index is built anew, and nothing that was copied is lost over it", arguments: searchIndexParts)
    func damagedSearchIndex(part: String) async throws {
        let workspace = try TempWorkspace()
        let path = workspace.root.appendingPathComponent("damaged.sqlite").path
        do {
            let store = try HistoryStore(path: path, assetStore: workspace.assetStore)
            for index in 0..<200 { try await store.insert(textInsertion("card \(index) of the history, with some words")) }
            try await store.insert(textInsertion("before the damage"))
            try await damageSearchIndex(part, of: store)
        }
        let damaged = try HistoryStore(path: path, assetStore: workspace.assetStore)
        #expect(try await damaged.count() == 201)
        try await damaged.insert(textInsertion("after the damage"))
        #expect(try await damaged.page(HistoryQuery(text: "the damage")).totalCount == 2)
        #expect(try await damaged.count() == 202)
        #expect(try await isSound(damaged))
        // A backup copies every page of the file, so none of the damage may be left.
        let backup = workspace.root.appendingPathComponent("a.kopibackup")
        #expect(try await damaged.writeBackup(to: backup).cards == 202)
    }

    @Test("A session ends the history of the last one also when the search index is damaged", arguments: ["data", "config"])
    func damagedSearchIndexAtStart(part: String) async throws {
        let workspace = try TempWorkspace()
        let path = workspace.root.appendingPathComponent("damaged.sqlite").path
        do {
            let store = try HistoryStore(path: path, assetStore: workspace.assetStore)
            _ = try await store.beginSession()
            for index in 0..<200 { try await store.insert(textInsertion("card \(index) of the history, with some words")) }
            let kept = try await store.insert(textInsertion("kept")).itemID
            _ = try await store.setPinned(true, for: kept)
            try await damageSearchIndex(part, of: store)
            let queue = try DatabaseQueue(path: path)
            try await queue.write { db in try db.execute(sql: "INSERT OR REPLACE INTO kopi_metadata(key, value) VALUES ('retention', 'currentSession')") }
        }
        let store = try HistoryStore(path: path, assetStore: workspace.assetStore)
        #expect(try await store.beginSession().cleanup.removedItemCount == 200)
        #expect(try await store.count() == 1)
        #expect(try await store.page(HistoryQuery(text: "kept")).totalCount == 1)
        #expect(try await isSound(store))
    }

    @Test("An update keeps the cards of a history whose search index is damaged", arguments: searchIndexParts)
    func damagedSearchIndexAtUpdate(part: String) async throws {
        let workspace = try TempWorkspace()
        let path = workspace.root.appendingPathComponent("damaged.sqlite").path
        do {
            let store = try HistoryStore(path: path, assetStore: workspace.assetStore)
            for index in 0..<200 { try await store.insert(textInsertion("card \(index) of the \u{201C}history\u{201D}, with some words")) }
            let pinned = try await store.insert(textInsertion("before the damage")).itemID
            _ = try await store.setPinned(true, for: pinned)
            // As version 0.7 had written it, which folded the quotation marks in another way.
            try await store.pool.write { db in
                try db.execute(sql: "UPDATE clip_item SET search_text_folded = search_text")
                try db.execute(sql: "DROP INDEX clip_representation_asset; DROP INDEX clip_file_snapshot; DELETE FROM grdb_migrations WHERE identifier = 'v5'")
            }
            try await damageSearchIndex(part, of: store)
        }
        let opened = try HistoryStore.openRecovering(path: path, assetStore: workspace.assetStore)
        #expect(opened.damagedFile == nil && !opened.store.hasDamagedHistoryAside)
        #expect(try await opened.store.count() == 201)
        #expect(try await opened.store.count(scope: .pinned) == 1)
        #expect(try await opened.store.page(HistoryQuery(text: "\"history\"")).totalCount == 200)
        try await opened.store.insert(textInsertion("after the damage"))
        #expect(try await opened.store.page(HistoryQuery(text: "the damage")).totalCount == 2)
        #expect(try await isSound(opened.store))
        #expect(try HistoryStore.openRecovering(path: path, assetStore: workspace.assetStore).damagedFile == nil)
    }

    @Test("Hashing a large file does not take as much memory as the file")
    func hashingMemory() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kopi-tests-large-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 600_000_000)
        try handle.close()
        func footprint() -> Int {
            var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
            return Int(info.phys_footprint)
        }
        let before = footprint()
        _ = try ContentHasher.sha256Hex(fileAt: url)
        #expect(footprint() - before < 200_000_000)
    }

    @Test("Kept files are handed out under their whole name")
    func longNames() async throws {
        let harness = try await CaptureHarness()
        let store = harness.workspace.store
        // The second is short to read, but every character of it takes nine bytes.
        for name in ["Quarterly financial report for the third quarter of 2026 (final, approved).pdf", String(repeating: "한국어보고서", count: 4).decomposedStringWithCanonicalMapping + ".pdf"] {
            let original = try harness.workspace.writeFile(name, contents: "x")
            let id = try await store.insert(fileInsertion([original])).itemID
            _ = try await store.setPinned(true, for: id)
            try FileManager.default.removeItem(at: original)
            let url = try #require(try await harness.service.writeRequest(for: id).flavours.first?.string.flatMap(URL.init(string:)))
            #expect(url.lastPathComponent.precomposedStringWithCanonicalMapping == name.precomposedStringWithCanonicalMapping)
        }
        #expect("a👩‍👩‍👧b".limited(toBytes: 5) == "a" && "abc".limited(toBytes: 3) == "abc")
    }

    @Test("What a link leads to is kept, not the link")
    func symbolicLinks() async throws {
        let workspace = try TempWorkspace()
        let target = try workspace.writeFile("target.txt", contents: "content"), link = workspace.root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let id = try await workspace.store.insert(fileInsertion([link])).itemID
        _ = try await workspace.store.setPinned(true, for: id)
        try FileManager.default.removeItem(at: target)
        let snapshot = try #require(await workspace.store.detail(for: id)?.fileSnapshots.first)
        #expect(try await workspace.assetStore.readData(for: snapshot) == Data("content".utf8))
    }

    @Test("Of two equal files in a card each keeps its copy when one of them changes")
    func equalFiles() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let first = try workspace.writeFile("a.txt", contents: "same"), second = try workspace.writeFile("b.txt", contents: "same")
        let id = try await store.insert(fileInsertion([first, second])).itemID
        _ = try await store.setPinned(true, for: id)
        _ = try await store.unpin(for: id)
        try Data("changed".utf8).write(to: first)
        try FileManager.default.removeItem(at: second)
        _ = try await store.setPinned(true, for: id)
        let files = try #require(await store.detail(for: id)).fileReferences
        for (file, content) in zip(files, ["changed", "same"]) {
            let snapshot = try #require(file.snapshot)
            #expect(try await workspace.assetStore.readData(for: snapshot) == Data(content.utf8))
        }
    }

    @Test("Images are read when reading was interrupted, put off or switched off and on again")
    func readingImages() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        var ids: [ClipboardItemID] = []
        for size in 8..<11 { ids.append(try await image(workspace, size)) }
        let allowed = Switch(false)
        let slow = ImageTextIndexer(store: store, pause: .zero, mayWork: { allowed.isOn }) { _ in
            // The system's recognition cannot be cancelled either.
            await Task.detached { try? await Task.sleep(for: .milliseconds(60)) }.value
            return "Invoice 4711"
        }
        await slow.setEnabled(true)
        await slow.waitUntilIdle()
        #expect(try await store.nextUnreadImage() != nil)
        allowed.isOn = true
        await slow.wake()
        try await Task.sleep(for: .milliseconds(20))
        // Quitting now: the image that is being read counts as unread at the next launch.
        await slow.setEnabled(false)
        #expect(try await store.imageBeingRead() == nil)
        #expect(try await store.nextUnreadImage()?.itemID == ids[2])
        await slow.setEnabled(true)
        await slow.waitUntilIdle()
        #expect(try await store.page(HistoryQuery(text: "4711")).totalCount == 3)
    }

    @Test("An image that brought Kopi down is passed over at the next launch")
    func imageThatCrashes() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let good = try await image(workspace, 8), bad = try await image(workspace, 9)
        try await store.setImageBeingRead(bad)
        let indexer = ImageTextIndexer(store: store, pause: .zero, mayWork: { true }) { _ in "text" }
        await indexer.setEnabled(true)
        await indexer.waitUntilIdle()
        #expect(try await store.recognizedText(for: bad) == "")
        #expect(try await store.recognizedText(for: good) == "text")
    }

    @Test("Text read in deleted images is forgotten as well")
    func recognisedTextInTheTrash() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let id = try await image(workspace)
        _ = try await store.edit(.label("Receipt"), for: id)
        try await store.setRecognizedText("Invoice 4711", for: id)
        let text = try await store.insert(textInsertion("4711 as text")).itemID
        try await store.moveToTrash([id, text])
        try await store.removeRecognizedText()
        #expect(try await store.restoreFromTrash([id, text]).count == 2)
        #expect(try await store.page(HistoryQuery(text: "4711")).itemIDs == [text])
        #expect(try await store.page(HistoryQuery(text: "receipt")).itemIDs == [id])
    }

    @Test("Searching sees through ligatures, invisible marks and encoded addresses")
    func searchedText() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let ligature = try await store.insert(textInsertion("an e\u{FB03}cient way")).itemID
        let hyphens = try await store.insert(textInsertion("Donau\u{AD}dampf\u{200B}schiff")).itemID
        let link = try await store.insert(linkInsertion("https://de.wikipedia.org/wiki/M%C3%BCnchen")).itemID
        #expect(try await store.page(HistoryQuery(text: "efficient")).itemIDs == [ligature])
        #expect(try await store.page(HistoryQuery(text: "donaudampfschiff")).itemIDs == [hyphens])
        #expect(try await store.page(HistoryQuery(text: "münchen")).itemIDs == [link])
    }

    @Test("An older history is brought up to date")
    func migration() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let link = try await store.insert(linkInsertion("https://de.wikipedia.org/wiki/M%C3%BCnchen")).itemID
        let text = try await store.insert(textInsertion("an e\u{FB03}cient way")).itemID
        // What version 0.7 had written.
        try await store.pool.write { db in
            try db.execute(sql: "UPDATE clip_item SET search_text = ?, search_text_folded = ? WHERE id = ?", arguments: ["https://de.wikipedia.org/wiki/M%C3%BCnchen", "https://de.wikipedia.org/wiki/m%c3%bcnchen", link.rawValue])
            try db.execute(sql: "UPDATE clip_item SET search_text_folded = ? WHERE id = ?", arguments: ["an e\u{FB03}cient way", text.rawValue])
            try db.execute(sql: "DROP INDEX clip_representation_asset; DROP INDEX clip_file_snapshot; DELETE FROM grdb_migrations WHERE identifier = 'v5'")
        }
        let updated = try workspace.reopenStore()
        #expect(try await updated.page(HistoryQuery(text: "münchen")).itemIDs == [link])
        #expect(try await updated.page(HistoryQuery(text: "efficient")).itemIDs == [text])
    }

    @Test("Exported files are called like the files, and missing ones are reported")
    func export() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let target = workspace.root.appendingPathComponent("out", isDirectory: true), files = workspace.root.appendingPathComponent("files", isDirectory: true)
        for folder in [target, files] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let long = "Quarterly financial report for the European region, consolidated and audited version"
        let names = [".env", ".gitignore", "\(long) - part 1.pdf", "\(long) - part 2.pdf", "archive.tar.gz", "two  spaces.txt", "no extension"]
        var ids: [ClipboardItemID] = []
        for name in names {
            try Data(name.utf8).write(to: files.appendingPathComponent(name))
            ids.append(try await store.insert(fileInsertion([files.appendingPathComponent(name)])).itemID)
        }
        #expect(await CardExport.write(ids, from: store, to: target).writtenCount == names.count)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == names.sorted())
        // Another one never takes its place.
        _ = await CardExport.write([ids[0], ids[4]], from: store, to: target)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: target.path)).isSuperset(of: [".env 2", "archive.tar 2.gz"]))
        let kept = try workspace.writeFile("kept.txt", contents: "1"), lost = try workspace.writeFile("lost.txt", contents: "2")
        let both = try await store.insert(fileInsertion([kept, lost])).itemID
        try FileManager.default.removeItem(at: lost)
        #expect(await CardExport.write([both], from: store, to: target).failedCount == 1)
    }

    @Test("A converted picture keeps its size in points", arguments: ImageConversion.allCases)
    func resolution(conversion: ImageConversion) async throws {
        let workspace = try TempWorkspace()
        let file = workspace.root.appendingPathComponent("retina.png")
        let picture = try #require(CGImageSourceCreateWithData(pngData(width: 200, height: 100) as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, picture, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let result = try await conversion.convert(imageAt: file)
        let properties = CGImageSourceCreateWithData(result.data as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        #expect(abs((properties?[kCGImagePropertyDPIWidth] as? Double ?? 72) - 144) < 1)
    }

    @Test("Changing a rule tells first how many cards it would cost")
    func expiringCards() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        _ = try await store.setRetention(.forever)
        let old = try await store.insert(textInsertion("old", capturedAt: .daysAgo(40))).itemID
        try await store.insert(textInsertion("older", capturedAt: .daysAgo(80)))
        try await store.insert(textInsertion("new"))
        for (retention, count) in [(HistoryRetention.thirtyDays, 2), (.ninetyDays, 0), (.forever, 0)] { #expect(try await store.cardCount(expiredUnder: retention) == count) }
        _ = try await store.setPinned(true, for: old)
        #expect(try await store.cardCount(expiredUnder: .thirtyDays) == 1)
        _ = try await store.beginSession()
        #expect(try await store.cardCount(expiredUnder: .currentSession) == 2)
        #expect(try await store.exceedsStorageLimit(5))
        #expect(try await !store.exceedsStorageLimit(1_000))
    }

    @Test("A card larger than the storage limit does not cost the rest of the history", arguments: [false, true])
    func oneHugeCard(isNewest: Bool) async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let start = Date(timeIntervalSinceNow: -100)
        var small: [ClipboardItemID] = []
        for index in 0..<10 { small.append(try await store.insert(textInsertion("small \(index)", capturedAt: start.addingTimeInterval(Double(index)))).itemID) }
        let huge = try await store.insert(textInsertion(String(repeating: "x", count: 5_000), capturedAt: start.addingTimeInterval(50))).itemID
        if !isNewest { small.append(try await store.insert(textInsertion("copied after it", capturedAt: start.addingTimeInterval(60))).itemID) }
        #expect(try await store.exceedsStorageLimit(1_000) == !isNewest)
        #expect(try await store.enforceStorageLimit(1_000) == (isNewest ? [] : [huge]))
        #expect(try await Set(store.page(HistoryQuery()).itemIDs) == Set(small + (isNewest ? [huge] : [])))
        // Below the limit the oldest go first, as always.
        #expect(try await store.enforceStorageLimit(isNewest ? 50 : 70).first == small[0])
    }

    @Test("A card deleted before the rules of the search changed is found once it is back")
    func searchTextOfTrash() async throws {
        let workspace = try TempWorkspace()
        let id = try await workspace.store.insert(textInsertion("it\u{2019}s ready")).itemID
        let queue = try DatabaseQueue(path: workspace.databasePath)
        try await queue.write { db in try db.execute(sql: "UPDATE clip_item SET search_text_folded = lower(search_text)") }
        try queue.close()
        try await workspace.store.moveToTrash([id])
        try await workspace.store.restoreFromTrash([id])
        #expect(try await workspace.store.page(HistoryQuery(text: "it's")).itemIDs == [id])
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ isOn: Bool) { stored = isOn }
    var isOn: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
