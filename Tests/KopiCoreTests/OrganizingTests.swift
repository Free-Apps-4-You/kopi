import Foundation
import GRDB
import Testing

@testable import KopiCore

@Suite("Recently deleted, folders and limits")
struct OrganizingStoreTests {
    @Test("Deleted cards survive a restart and come back whole, also several at once")
    func trashAcrossRestart() async throws {
        let workspace = try TempWorkspace()
        let asset = try await workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
        let image = try await workspace.store.insert(imageInsertion(asset: asset.reference)).itemID
        let text = try await workspace.store.insert(richTextInsertion("formatted words", label: "Named")).itemID
        _ = try await workspace.store.setPinned(true, for: text)
        let before = [try await workspace.store.detail(for: image), try await workspace.store.detail(for: text)]

        #expect(try await workspace.store.moveToTrash([image, text, ClipboardItemID()], now: .daysAgo(0.5)).count == 2)
        #expect(try await workspace.store.count() == 0)
        #expect(try await workspace.store.page(HistoryQuery(text: "formatted")).totalCount == 0)
        // A sweep of files nobody needs must not take those of a deleted card.
        #expect(try await workspace.store.sweepAssetDirectory() == 0)

        let reopened = try workspace.reopenStore()
        #expect(Set(try await reopened.trashedItems().map(\.id)) == [image, text])
        #expect(try await reopened.trashedItems().first { $0.id == text }?.summary.label == "Named")
        #expect(Set(try await reopened.restoreFromTrash([image, text])) == [image, text])
        #expect(try await reopened.detail(for: image) == before[0])
        #expect(try await reopened.detail(for: text) == before[1])
        #expect(try await reopened.page(HistoryQuery(text: "formatted")).itemIDs == [text])
        #expect(try await reopened.trashCount() == 0)
    }

    @Test("A file shared with another card outlives the deletion for good")
    func sharedFile() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let asset = try await workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
        let first = try await store.insert(imageInsertion(asset: asset.reference)).itemID
        let second = try await store.addToCollection(first).itemID
        try await store.moveToTrash([first])
        try await store.emptyTrash()
        #expect(await workspace.assetStore.contains(asset.reference))
        try await store.moveToTrash([second])
        #expect(await workspace.assetStore.contains(asset.reference))
        try await store.emptyTrash()
        #expect(await workspace.assetStore.contains(asset.reference) == false)
    }

    @Test("Deleted cards leave when their time is over, when history is cleared and when a session ends")
    func trashExpires() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let maintenance = HistoryMaintenance(store: store)
        func trash(_ text: String, _ days: Double) async throws {
            try await store.moveToTrash([try await store.insert(textInsertion(text)).itemID], now: .daysAgo(days))
        }
        try await trash("old", 8)
        try await trash("recent", 2)
        await maintenance.setRules(storageLimit: .unlimited, deletedCardRetention: .sevenDays)
        await maintenance.applyRules()
        #expect(try await store.trashedItems().map(\.summary.excerpt) == ["recent"])
        try await store.clearHistory()
        #expect(try await store.trashCount() == 0)

        try await trash("private", 0)
        _ = try await store.setRetention(.currentSession)
        _ = try await store.endSession()
        #expect(try await store.trashCount() == 0)
    }

    @Test("Folders hold collected cards, keep them when removed, and refuse a second name")
    func folders() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let work = try await store.saveFolder(ClipFolder(name: "  Work ", tint: .blue, symbol: "briefcase"))
        #expect(work.name == "Work")
        await #expect(throws: HistoryStoreError.folderExists("work")) { try await store.saveFolder(ClipFolder(name: "work")) }
        await #expect(throws: HistoryStoreError.emptyFolderName) { try await store.saveFolder(ClipFolder(name: "  ")) }
        let home = try await store.saveFolder(ClipFolder(name: "Home"))
        #expect(try await store.folders().map(\.name) == ["Work", "Home"])

        let collected = try await store.insert(textInsertion("snippet", destination: .collection)).itemID
        let ordinary = try await store.insert(textInsertion("copy")).itemID
        try await store.setFolder(work.id, for: [collected, ordinary])
        #expect(try await store.page(HistoryQuery(scope: .collection, folderID: work.id)).itemIDs == [collected])
        #expect(try await store.page(HistoryQuery(scope: .collection, folderID: home.id)).itemIDs.isEmpty)
        #expect(try await store.summary(for: ordinary)?.folderID == nil)

        // Deleted together with its folder, a card comes back without one.
        try await store.moveToTrash([collected])
        try await store.deleteFolder(work.id)
        try await store.restoreFromTrash([collected])
        #expect(try await store.summary(for: collected)?.folderID == nil)
        #expect(try await store.summary(for: collected)?.isCollection == true)
        // Changing a folder keeps its place.
        var renamed = home
        renamed.name = "House"
        try await store.saveFolder(renamed)
        #expect(try await store.folders().map(\.name) == ["House"])
    }

    @Test("The storage limit takes the oldest cards and never the kept or the newest ones")
    func storageLimit() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        func insert(_ name: String, days: Double, pinned: Bool = false, collected: Bool = false) async throws -> ClipboardItemID {
            let id = try await store.insert(textInsertion(name + String(repeating: "x", count: 1000), capturedAt: .daysAgo(days),
                                                          destination: collected ? .collection : .history)).itemID
            if pinned { _ = try await store.setPinned(true, for: id) }
            return id
        }
        let pinned = try await insert("p", days: 9, pinned: true), collected = try await insert("c", days: 8, collected: true)
        let oldest = try await insert("1", days: 5), older = try await insert("2", days: 4)
        let newer = try await insert("3", days: 3), newest = try await insert("4", days: 1)
        // What is kept for good does not count: four cards of the history fit.
        #expect(try await store.enforceStorageLimit(4_100).isEmpty)
        #expect(try await store.enforceStorageLimit(2_100) == [oldest, older])
        #expect(try await store.statistics().storedByteCount <= 4_100)
        // Even an impossible limit leaves what the user keeps, and the last copy.
        #expect(try await store.enforceStorageLimit(1) == [newer])
        for id in [pinned, collected, newest] { #expect(try await store.summary(for: id) != nil) }
    }

    @Test("Text read in an image finds its card, survives a new label and can be forgotten")
    func imageText() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        func image(_ size: Int, _ days: Double) async throws -> ClipboardItemID {
            let asset = try await workspace.assetStore.importData(pngData(width: size, height: size), kind: .image, fileExtension: "png")
            return try await store.insert(imageInsertion(asset: asset.reference, capturedAt: .daysAgo(days))).itemID
        }
        let invoice = try await image(8, 1), blank = try await image(9, 2), broken = try await image(10, 3)
        let seen = Recorder()
        let indexer = ImageTextIndexer(store: store, pause: .zero, mayWork: { true }) { url in
            await seen.add(url)
            switch await seen.count {
            case 1: return "Invoice 4711\nTotal: 12 €"
            case 2: return ""
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
        await indexer.setEnabled(true)
        await indexer.waitUntilIdle()
        #expect(await seen.count == 3)
        #expect(try await store.page(HistoryQuery(text: "invoice 4711")).itemIDs == [invoice])
        #expect(try await store.recognizedText(for: blank) == "")
        #expect(try await store.recognizedText(for: broken) == "")
        // Nothing is looked at twice, not even what could not be read.
        await indexer.wake()
        await indexer.waitUntilIdle()
        #expect(await seen.count == 3)
        _ = try await store.edit(.label("Receipt"), for: invoice)
        #expect(try await store.page(HistoryQuery(text: "4711")).itemIDs == [invoice])
        await indexer.setEnabled(false)
        try await store.removeRecognizedText()
        #expect(try await store.page(HistoryQuery(text: "4711")).itemIDs.isEmpty)
        #expect(try await store.page(HistoryQuery(text: "receipt")).itemIDs == [invoice])
    }

    @Test("Nothing is read while the Mac should rest")
    func imageTextWaits() async throws {
        let workspace = try TempWorkspace()
        let asset = try await workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
        _ = try await workspace.store.insert(imageInsertion(asset: asset.reference))
        let indexer = ImageTextIndexer(store: workspace.store, pause: .zero, mayWork: { false }) { _ in "text" }
        await indexer.setEnabled(true)
        await indexer.waitUntilIdle()
        #expect(try await workspace.store.nextUnreadImage() != nil)
    }

    @Test("A history written by version 0.6 is upgraded with its source applications")
    func upgradeFromVersionThree() async throws {
        let workspace = try TempWorkspace()
        var insertion = textInsertion("kept words")
        insertion.sourceApp = SourceAppInfo(bundleIdentifier: "com.example.Old", name: "Old")
        let id = try await workspace.store.insert(insertion).itemID
        try await DatabaseQueue(path: workspace.databasePath).write { db in
            // Back to what 0.6 left behind.
            for table in ["clip_trash_asset", "clip_trash", "clip_item_source"] { try db.execute(sql: "DROP TABLE \(table)") }
            for index in ["clip_item_folder", "clip_item_unread_image"] { try db.execute(sql: "DROP INDEX \(index)") }
            try db.execute(sql: "ALTER TABLE clip_item DROP COLUMN folder_id")
            try db.execute(sql: "ALTER TABLE clip_item DROP COLUMN recognized_text")
            try db.execute(sql: "DROP TABLE clip_folder")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v4'")
        }
        let upgraded = try workspace.reopenStore()
        #expect(try await upgraded.page(HistoryQuery(sourceAppBundleIdentifier: "com.example.Old")).itemIDs == [id])
        #expect(try await upgraded.page(HistoryQuery(text: "kept")).itemIDs == [id])
        #expect(try await upgraded.folders().isEmpty)
        #expect(try await upgraded.moveToTrash([id]).count == 1)
    }

    private actor Recorder {
        private(set) var count = 0
        func add(_ url: URL) { count += 1 }
    }
}

@Suite("Search conditions")
struct SearchSyntaxTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }

    private func parse(_ query: String) -> SearchSyntax {
        SearchSyntax(query, now: Date(timeIntervalSince1970: 1_798_000_000), calendar: calendar)
    }

    @Test("Conditions are taken out of the words")
    func conditions() {
        let search = parse(#"app:"Google Chrome" type:image quarterly  report pinned:true"#)
        #expect(search.text == "quarterly report")
        #expect(search.applications == ["Google Chrome"])
        #expect(search.kinds == [.image])
        #expect(search.isPinned == true)
        #expect(parse("is:collected type:text").kinds == [.text, .richText])
        #expect(parse("is:collected").isCollected == true)
    }

    @Test("Anything that is not a condition is searched for as typed", arguments: [
        "https://example.com/a", "note: call Ada", "type:banana", "before:soon", "before:2026-02-31", "app:", "a \"quoted: thing\"", "12:30", "pinned:maybe"
    ])
    func ordinaryText(query: String) {
        #expect(parse(query).text == query)
        #expect(!parse(query).hasConditions)
    }

    @Test("Days, months and years mean their beginning and end where the user is")
    func dates() throws {
        func date(_ text: String) throws -> Date {
            let formatter = ISO8601DateFormatter()
            return try #require(formatter.date(from: text))
        }
        #expect(parse("before:2026-12-01").until == (try date("2026-12-01T00:00:00+01:00")))
        #expect(parse("after:2026-07").from == (try date("2026-07-01T00:00:00+02:00")))
        let day = parse("on:2026-03-29")
        #expect(day.from == (try date("2026-03-29T00:00:00+01:00")))
        // The day the clocks change has 23 hours.
        #expect(day.until == (try date("2026-03-30T00:00:00+02:00")))
        #expect(parse("on:2025").until == (try date("2026-01-01T00:00:00+01:00")))
        let range = parse("after:2026-01-01 before:2026-02-01")
        #expect(range.from != nil && range.until != nil && range.text.isEmpty)
    }

    @Test("The store answers with cards that meet every condition")
    func store() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        func insert(_ text: String, app: String, days: Double) async throws -> ClipboardItemID {
            var insertion = textInsertion(text, capturedAt: .daysAgo(days))
            insertion.sourceApp = SourceAppInfo(bundleIdentifier: "com.example.\(app)", name: app)
            return try await store.insert(insertion).itemID
        }
        let old = try await insert("report one", app: "Safari", days: 400), new = try await insert("report two", app: "Safari", days: 0)
        let other = try await insert("report three", app: "Notes", days: 0)
        let link = try await store.insert(linkInsertion("https://example.com/report")).itemID
        _ = try await store.setPinned(true, for: old)
        func find(_ query: String) async throws -> Set<ClipboardItemID> { Set(try await store.page(HistoryQuery(text: query)).itemIDs) }
        #expect(try await find("report") == [old, new, other, link])
        #expect(try await find("report app:safari") == [old, new])
        #expect(try await find("app:com.example.notes") == [other])
        #expect(try await find("report type:link") == [link])
        #expect(try await find("pinned:true") == [old])
        #expect(try await find("report pinned:no app:saf") == [new])
        #expect(try await find("on:today app:Safari") == [new])
        // A condition the chosen tab rules out finds nothing, rather than everything.
        #expect(try await store.page(HistoryQuery(text: "type:link", filter: .text)).totalCount == 0)
        // Characters with a meaning in SQL are only characters here.
        #expect(try await find("app:%") == [])
        #expect(try await find("app:' OR 1=1") == [])
    }
}

@Suite("Texts, tables and templates")
struct TextToolTests {
    @Test("Tracking is taken out of links and nothing else changes", arguments: [
        ("https://example.com/a?utm_source=x&id=7&fbclid=abc#part", "https://example.com/a?id=7#part"),
        ("https://example.com/?utm_medium=mail", "https://example.com/"),
        ("See https://a.com/?gclid=1 and https://b.com/?q=a%20b&UTM_Campaign=z.", "See https://a.com/ and https://b.com/?q=a%20b."),
        ("https://example.com/?a=1&b", "https://example.com/?a=1&b"), ("utm_source=kept", "utm_source=kept")
    ])
    func tracking(text: String, expected: String) throws {
        #expect(try TextTransform.withoutTracking.apply(to: text) == expected)
    }

    @Test("Base64 works both ways, also in the form tokens use")
    func base64() throws {
        for text in ["", "a", "Grüße 👋", "line\nbreak"] {
            let encoded = try TextTransform.base64Encoded.apply(to: text)
            if !text.isEmpty { #expect(try TextTransform.base64Decoded.apply(to: encoded) == text) }
        }
        #expect(try TextTransform.base64Decoded.apply(to: "eyJhIjoiPz8_In0") == #"{"a":"???"}"#)
        #expect(throws: TextTransformError.notBase64) { try TextTransform.base64Decoded.apply(to: "not base64!") }
        #expect(throws: TextTransformError.notBase64) { try TextTransform.base64Decoded.apply(to: "////") }
    }

    @Test("Tables turn into CSV and Markdown")
    func tables() throws {
        #expect(try TextTransform.commaSeparated.apply(to: "Name\tSum\nAda, B.\t\"1\"\n") == "Name,Sum\n\"Ada, B.\",1")
        #expect(try TextTransform.commaSeparated.apply(to: "a\tsays \"hi\"") == "a,\"says \"\"hi\"\"\"")
        #expect(try TextTransform.markdownTable.apply(to: "a,b\n\"1|2\",\"x\ny\"\n3") == "| a | b |\n| --- | --- |\n| 1\\|2 | x y |\n| 3 |  |")
        #expect(throws: TextTransformError.notTable) { try TextTransform.commaSeparated.apply(to: "just a line") }
    }

    @Test("Templates ask for each name once and fill in the rest")
    func templates() throws {
        let template = try #require(SnippetTemplate("Hi {{name}}, on {{date:yyyy-MM-dd}} in {{ city : Berlin }}. Bye {{name}}! {{clipboard}}"))
        #expect(template.fields.map(\.name) == ["name", "city"])
        #expect(template.fields.last?.suggestion == "Berlin")
        #expect(template.usesClipboard)
        let now = Date(timeIntervalSince1970: 0)
        // What is filled in is never taken for another blank.
        let text = template.filled(with: ["name": "{{city}} 👩‍🚀"], clipboard: "{{name}}", now: now, timeZone: .gmt)
        #expect(text == "Hi {{city}} 👩‍🚀, on 1970-01-01 in Berlin. Bye {{city}} 👩‍🚀! {{name}}")
        for code in ["no blanks", "{{#each items}}", "{{}}", "{{ 1 + 1 }}", "{ {name} }", "{{" + String(repeating: "a", count: 60) + "}}"] {
            #expect(SnippetTemplate(code) == nil)
        }
        #expect(SnippetTemplate("{{date}}")?.fields.isEmpty == true)
    }

    @Test("Markdown becomes formatted text", arguments: [
        ("# Title #", "<h1>Title</h1>"), ("a **b** *c* `d<e>` ~~f~~", "<p>a <strong>b</strong> <em>c</em> <code>d&lt;e&gt;</code> <s>f</s></p>"),
        ("- one\n- two\n  - deep\n- three", "<ul><li>one</li><li>two<ul><li>deep</li></ul></li><li>three</li></ul>"),
        ("1. a\n2. b", "<ol><li>a</li><li>b</li></ol>"), ("- [ ] open\n- [x] done", "<ul><li>☐ open</li><li>☑ done</li></ul>"),
        ("> quoted\n> more", "<blockquote><p>quoted more</p></blockquote>"), ("```swift\nlet a = 1 < 2\n```", "<pre><code>let a = 1 &lt; 2</code></pre>"),
        ("| a | b |\n|---|:-:|\n| 1 | 2 |", "<table><tr><th>a</th><th align=\"center\">b</th></tr><tr><td>1</td><td align=\"center\">2</td></tr></table>"),
        ("[Kopi](https://example.com/?a=1&b=2)", "<p><a href=\"https://example.com/?a=1&amp;b=2\">Kopi</a></p>"),
        ("snake_case_name and 2 * 3 * 4", "<p>snake_case_name and 2 * 3 * 4</p>"), ("---", "<hr>"), ("**open", "<p>**open</p>"), ("***both***", "<p><strong><em>both</em></strong></p>")
    ])
    func markdown(source: String, expected: String) {
        #expect(MarkdownDocument.html(from: source).contains("<body>\(expected)</body>"))
    }

    @Test("Markdown cannot smuggle in markup, scripts or pictures from the network")
    func markdownIsSafe() {
        for source in ["<script>alert(1)</script>", "![x](https://example.com/track.png)", "[x](javascript:alert(1))", "<img src=x onerror=y>", "`<b>`", "[a](https://e.com/\"onload=\"x)"] {
            let html = MarkdownDocument.html(from: source)
            #expect(!html.contains("<script") && !html.contains("<img") && !html.contains("href=\"javascript") && !html.contains("\"onload"))
        }
        // Unfinished input, as it is while somebody types, never hangs or crashes.
        for source in ["[", "[a](", "![", "**", "`", "<", "- ", "|", "|\n|-", "```", "\\", "# ", "> > >", "1. ", "* * *", "_a_b_"] { _ = MarkdownDocument.html(from: source) }
    }

    @Test("Two texts are compared line by line")
    func comparison() {
        let result = TextComparison("a\nb\nc\nd", "a\nB\nc\nd\ne")
        #expect(result.lines.map(\.text) == ["a", "b", "B", "c", "d", "e"])
        #expect(result.lines.map(\.change) == [.same, .removed, .added, .same, .same, .added])
        #expect(TextComparison("same", "same").isIdentical)
        #expect(TextComparison("", "x").addedCount == 1)
        #expect(TextComparison(String(repeating: "x\n", count: 3000), "x").isCut)
    }

    @Test("Links from other applications can only show Kopi, never change anything")
    func links() throws {
        func link(_ text: String) throws -> KopiLink? { KopiLink(try #require(URL(string: text))) }
        #expect(try link("kopi://open") == .open)
        #expect(try link("kopi://search?text=hello%20world") == .search("hello world"))
        #expect(try link("kopi://search?q=a%0Ab") == .search("a b"))
        #expect(try link("kopi://search") == .open)
        #expect(try link("kopi://delete?id=1") == nil)
        #expect(try link("https://open") == nil)
        #expect(try link("kopi://search?text=" + String(repeating: "a", count: 900)) == .search(String(repeating: "a", count: 200)))
    }
}

@Suite("Choosing and queueing cards")
struct SelectionToolTests {
    private let ids = (0..<6).map { ClipboardItemID(rawValue: "\($0)") }

    @Test("Marks keep the order they were chosen in and only name visible cards")
    func marks() {
        var marks = CardMarks()
        marks.toggle(ids[3])
        marks.toggle(ids[1])
        #expect(marks.itemIDs == [ids[3], ids[1]])
        marks.extend(to: ids[4], from: nil, in: ids)
        #expect(marks.itemIDs == [ids[3], ids[1], ids[2], ids[4]])
        marks.toggle(ids[3])
        #expect(marks.count == 3)
        marks.keep(only: [ids[1], ids[5]])
        #expect(marks.itemIDs == [ids[1]])
        marks.clear()
        marks.extend(to: ids[2], from: ids[4], in: ids)
        #expect(marks.itemIDs == [ids[4], ids[3], ids[2]])
        marks.markAll(ids)
        #expect(marks.count == 6)
        marks.extend(to: ClipboardItemID(), from: nil, in: ids)
        #expect(marks.count == 6)
    }

    @Test("The queue hands out cards in turn and counts them")
    func queue() throws {
        var queue = PasteQueue()
        let nothing = queue.takeNext()
        #expect(!queue.isActive && nothing == nil)
        queue.append([ids[0], ids[1], ids[0]])
        let taken = queue.takeNext()
        let first = try #require(taken)
        #expect(first.itemID == ids[0] && queue.takenCount == 1 && queue.totalCount == 3)
        queue.putBack(first)
        #expect(queue.takenCount == 0 && queue.entries.count == 3)
        queue.removeCards([ids[0]])
        let last = queue.takeNext()
        #expect(last?.itemID == ids[1])
        #expect(queue.isEmpty)
        queue.append([ids[2]])
        #expect(queue.totalCount == 1)
        queue.collectsCopies = true
        queue.clear()
        #expect(!queue.isActive)
    }

    @Test("Several cards are copied as one, in their order")
    func copyTogether() async throws {
        let harness = try await CaptureHarness()
        let store = harness.workspace.store
        let one = try await store.insert(textInsertion("one")).itemID, link = try await store.insert(linkInsertion("https://example.com")).itemID
        #expect(try await harness.service.copyCards([link, one]).message == "Copied 2 cards together")
        #expect(harness.pasteboard.items.count == 1)
        #expect(harness.pasteboard.items[0].string(for: "public.utf8-plain-text") == "https://example.com\none")

        let asset = try await harness.workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
        let image = try await store.insert(imageInsertion(asset: asset.reference)).itemID
        let file = try harness.workspace.writeFile("a.txt", contents: "a"), gone = try harness.workspace.writeFile("b.txt", contents: "b")
        let files = try await store.insert(fileInsertion([file])).itemID, lost = try await store.insert(fileInsertion([gone])).itemID
        try FileManager.default.removeItem(at: gone)
        let mixed = try await harness.service.copyCards([one, image, files, lost])
        #expect(harness.pasteboard.items.count == 3)
        #expect(mixed.missingFileNames == ["b.txt"])
        // Kopi's own copy does not come back as a new card.
        await harness.service.start()
        let count = try await store.count()
        await harness.service.tick()
        #expect(try await store.count() == count)
    }

    @Test("Cards are exported as ordinary files and nothing is overwritten")
    func export() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let target = workspace.root.appendingPathComponent("Export", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: target.appendingPathComponent("a b.txt"))
        let asset = try await workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
        let lost = try workspace.writeFile("lost.txt", contents: "x")
        var ids = [try await store.insert(textInsertion("text", label: "a/b")).itemID, try await store.insert(textInsertion("other", label: "a:b")).itemID]
        ids.append(try await store.insert(richTextInsertion("rich")).itemID)
        ids.append(try await store.insert(linkInsertion("https://www.example.com/x")).itemID)
        ids.append(try await store.insert(imageInsertion(asset: asset.reference, label: "../../up")).itemID)
        ids.append(try await store.insert(fileInsertion([lost])).itemID)
        try FileManager.default.removeItem(at: lost)
        let report = await CardExport.write(ids, from: store, to: target)
        #expect(report.writtenCount == 5 && report.failedCount == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).sorted()
        #expect(names == ["a b 2.txt", "a b 3.txt", "a b.txt", "example.com.webloc", "rich.rtf", "up.png"].sorted(), "\(names)")
        #expect(try String(contentsOf: target.appendingPathComponent("a b.txt"), encoding: .utf8) == "mine")
    }

    @Test("A pause can end by itself, and settings survive being stored")
    func pauseAndSettings() throws {
        var settings = KopiSettings()
        let now = Date(timeIntervalSince1970: 1_000)
        settings.pauseCapture(for: 300, now: now)
        #expect(settings.isCapturePaused && !settings.pauseIsOver(at: now) && settings.pauseIsOver(at: now.addingTimeInterval(300)))
        settings.pasteQueueHotkey = HotkeyDefinition(keyCode: 12, modifiers: [.control], keyLabel: "Q")
        settings.radialOptions = RadialOptions(size: .large, segmentCount: 5, activationDistance: 900, cancelRadius: 0)
        #expect(settings.radialOptions.segmentCount == 4 && settings.radialOptions.activationDistance == 40 && settings.radialOptions.cancelRadius == 48)
        settings.storageLimit = .oneGigabyte
        let stored = try JSONDecoder().decode(KopiSettings.self, from: JSONEncoder().encode(settings))
        #expect(stored == settings)
        settings.pauseCapture(now: now)
        #expect(!settings.pauseIsOver(at: .distantFuture))
        settings.resumeCapture()
        #expect(!settings.isCapturePaused && settings.capturePausedUntil == nil)
        // Nobody is opted in to anything that types into other applications.
        #expect(!KopiSettings().pastesDirectly)
        #expect(try !JSONDecoder().decode(KopiSettings.self, from: Data("{}".utf8)).pastesDirectly)
    }

    @Test("A larger cancel zone keeps the wheel from selecting")
    func radialCancelZone() {
        #expect(RadialSelection.index(x: 0, y: 60, count: 8) == 0)
        #expect(RadialSelection.index(x: 0, y: 60, count: 8, cancelRadius: 80) == nil)
        #expect(RadialSelection.index(x: 0, y: 81, count: 4, cancelRadius: 80) == 0)
    }

    @Test("A picture is copied smaller or in another format")
    func imageConversion() async throws {
        let workspace = try TempWorkspace()
        let file = workspace.root.appendingPathComponent("a.png")
        try pngData(width: 64, height: 32).write(to: file)
        for (conversion, width, kind) in [(ImageConversion.png, 64, ClipboardRepresentationKind.png), (.jpeg, 64, .jpeg), (.half, 32, .png), (.quarter, 16, .png)] {
            let result = try await conversion.convert(imageAt: file)
            let output = workspace.root.appendingPathComponent("out.\(conversion.rawValue)")
            try result.data.write(to: output)
            #expect(result.kind == kind)
            #expect(try ThumbnailRenderer.render(url: output, maxPixelSize: 500).cgImage.width == width)
        }
    }
}
