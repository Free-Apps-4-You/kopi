import Foundation
import Testing

@testable import Kopi
@testable import KopiCore

/// Defects found by a QA pass over version 0.7, each with the input that showed it.
@Suite("QA findings in text tools")
struct QATextFindingsTests {
    private func body(_ markdown: String) -> String {
        let html = MarkdownDocument.html(from: markdown)
        return String(html[html.range(of: "<body>")!.upperBound...].dropLast("</body></html>".count))
    }

    @Test("Only marks after a space close a Markdown heading", arguments: [
        ("# Learning C#", "<h1>Learning C#</h1>"), ("## Closed ##", "<h2>Closed</h2>"), ("### F# and C# ###", "<h3>F# and C#</h3>"), ("# #", "<h1></h1>")
    ])
    func headings(source: String, expected: String) { #expect(body(source) == expected) }

    @Test("A Markdown list goes on after empty lines, keeps its first number and its wrapped lines", arguments: [
        ("1. one\n\n2. two\n\n3. three", "<ol><li>one</li><li>two</li><li>three</li></ol>"),
        ("3. three\n4. four", "<ol start=\"3\"><li>three</li><li>four</li></ol>"),
        ("- one\n  goes on\n- two\n\nAfter", "<ul><li>one goes on</li><li>two</li></ul><p>After</p>"),
        ("- a\n\n- - -\n\n- b", "<ul><li>a</li></ul><hr><ul><li>b</li></ul>"),
        ("- a\n\n  - deeper\n\n1. other", "<ul><li>a<ul><li>deeper</li></ul></li></ul><ol><li>other</li></ol>"),
        ("- a\n```\ncode\n```", "<ul><li>a</li></ul><pre><code>code</code></pre>")
    ])
    func lists(source: String, expected: String) { #expect(body(source) == expected) }

    @Test("An address in Markdown may contain parentheses")
    func parentheses() {
        #expect(body("[Kopi](https://en.wikipedia.org/wiki/Kopi_(drink)) is coffee")
            == "<p><a href=\"https://en.wikipedia.org/wiki/Kopi_(drink)\">Kopi</a> is coffee</p>")
        #expect(body("([a](https://a.example/ \"A (b)\"))") == "<p>(<a href=\"https://a.example/\">a</a>)</p>")
        // Never closed, it is no link by that name, only an address in the text.
        #expect(body("[a](https://a.example/(b") == "<p>[a](<a href=\"https://a.example/(b\">https://a.example/(b</a></p>")
    }

    @Test("An escaped bar stays in the cell of a Markdown table")
    func escapedBars() throws {
        #expect(body("| a \\| b | c |\n| --- | --- |\n| 1 | 2 \\| |")
            == "<table><tr><th>a | b</th><th>c</th></tr><tr><td>1</td><td>2 |</td></tr></table>")
        // What Kopi writes, it can read.
        let table = try TextTransform.markdownTable.apply(to: "x|y\tz\n1\t2")
        #expect(body(table) == "<table><tr><th>x|y</th><th>z</th></tr><tr><td>1</td><td>2</td></tr></table>")
    }

    @Test("Marks without an end, and marks within marks, do not hold Markdown up")
    func unmatchedMarks() {
        let clock = ContinuousClock()
        let time = clock.measure {
            for mark in ["[", "**a ", "`", "<", "_b ", "![", "[a](", "*", ">"] { _ = MarkdownDocument.html(from: String(repeating: mark, count: 3_000)) }
            _ = MarkdownDocument.html(from: String(repeating: "[", count: 2_000) + "a" + String(repeating: "](b)", count: 2_000))
        }
        // Looking for the end anew from every mark took minutes.
        #expect(time < .seconds(10), "took \(time)")
    }

    @Test("Cleaning a link leaves the sentence around it alone", arguments: [
        ("See (https://example.com/a?utm_source=x). Then https://example.com/b?utm_source=y, ok", "See (https://example.com/a). Then https://example.com/b, ok"),
        ("[a](https://example.com/?fbclid=1)", "[a](https://example.com/)"),
        ("https://en.wikipedia.org/wiki/Kopi_(drink)?utm_medium=z", "https://en.wikipedia.org/wiki/Kopi_(drink)"),
        ("https://youtu.be/abc?si=xyz&t=42", "https://youtu.be/abc?t=42"),
        ("https://x.com/a/status/1?s=20&t=abc", "https://x.com/a/status/1"),
        ("https://shop.example/?si=1&s=2&t=3", "https://shop.example/?si=1&s=2&t=3"),
        ("Really https://example.com/?q=1&utm_term=2?", "Really https://example.com/?q=1?")
    ])
    func tracking(source: String, expected: String) throws { #expect(try TextTransform.withoutTracking.apply(to: source) == expected) }

    @Test("The separator of a table is the one its rows agree on")
    func separators() throws {
        #expect(try TextTransform.commaSeparated.apply(to: "name;price\ntea;1,50") == "name,price\ntea,\"1,50\"")
        #expect(try TextTransform.commaSeparated.apply(to: "a\tb\n1,5\t2") == "a,b\n\"1,5\",2")
        #expect(try TextTransform.commaSeparated.apply(to: "a,b\n1\t,2") == "a,b\n1\t,2")
        #expect(throws: TextTransformError.notTable) { try TextTransform.commaSeparated.apply(to: "no table here") }
        let long = "n;v\n" + (0..<5_000).map { "\($0);\($0),5" }.joined(separator: "\n")
        #expect(try TextTransform.commaSeparated.apply(to: long).split(separator: "\n").last == "4999,\"4999,5\"")
    }

    @Test("Long texts are compared where they differ")
    func comparison() {
        let base = (0..<5_000).map { "line \($0)" }
        let changed = TextComparison(base.joined(separator: "\n"), (base + ["EXTRA"]).joined(separator: "\n"))
        #expect(!changed.isIdentical && !changed.isCut)
        #expect(changed.addedCount == 1 && changed.removedCount == 0)
        #expect(changed.lines.count == 5_001)
        #expect(changed.rows() == [.equalLines(count: 4_997, first: 0)] + changed.lines.suffix(4).map { .line($0) })

        var middle = base
        middle[2_500] = "other"
        let one = TextComparison(base.joined(separator: "\n"), middle.joined(separator: "\n"))
        #expect(one.addedCount == 1 && one.removedCount == 1 && !one.isCut)
        #expect(one.rows().count == 10)
        #expect(Set(one.rows().map(\.id)).count == 10)

        let unrelated = TextComparison(base.joined(separator: "\n"), base.reversed().joined(separator: "\n"))
        #expect(unrelated.isCut && !unrelated.isIdentical)
        #expect(TextComparison("a\nb", "a\nb").rows() == [.equalLines(count: 2, first: 0)])
    }
}

@Suite("QA findings in the store")
struct QAStoreFindingsTests {
    @Test("Kept cards larger than the storage limit do not cost the history")
    func limitWithLargeKeptCards() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let large = try await store.insert(textInsertion(String(repeating: "p", count: 5_000), capturedAt: .daysAgo(1)))
        _ = try await store.setPinned(true, for: large.itemID)
        for index in 0..<20 { try await store.insert(textInsertion("small \(index)", capturedAt: Date(timeIntervalSinceNow: Double(index) - 100))) }
        let deleted = try await store.insert(textInsertion("deleted")).itemID
        try await store.moveToTrash([deleted])
        #expect(try await store.enforceStorageLimit(8_000).isEmpty)
        #expect(try await store.count() == 21)
        #expect(try await store.trashCount() == 1)
    }

    @Test("Deleted cards make way before the history does, the oldest first and only as many as needed")
    func limitTakesDeletedCardsFirst() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        var ids: [ClipboardItemID] = []
        for index in 0..<6 { ids.append(try await store.insert(textInsertion("\(index)" + String(repeating: "x", count: 10_000), capturedAt: .daysAgo(Double(9 - index)))).itemID) }
        for id in ids[2...4] { try await store.moveToTrash([id], now: .daysAgo(id == ids[2] ? 2 : 1)) }
        let size = try await store.statistics().storedByteCount
        #expect(try await store.enforceStorageLimit(size - 100).isEmpty)
        #expect(Set(try await store.trashedItems().map(\.id)) == [ids[3], ids[4]])
        #expect(try await store.count() == 3)
        // Only when none are left does the history give way, and never its newest card.
        #expect(try await store.enforceStorageLimit(15_000) == [ids[0], ids[1]])
        #expect(try await store.trashCount() == 0)
    }

    @Test("A card that shares its file with a kept one is not removed for nothing")
    func limitAndSharedFiles() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let asset = try await workspace.assetStore.importData(pngData(width: 60, height: 60), kind: .image, fileExtension: "png")
        let image = try await store.insert(imageInsertion(asset: asset.reference, capturedAt: .daysAgo(3))).itemID
        _ = try await store.addToCollection(image)
        try await store.insert(textInsertion("newest"))
        #expect(try await store.enforceStorageLimit(1).isEmpty)
        #expect(try await store.summary(for: image) != nil)
    }

    @Test("A card brought back stays, even when its time was over")
    func restoredCardsStay() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        _ = try await store.setRetention(.sevenDays)
        let old = try await store.insert(textInsertion("old", capturedAt: .daysAgo(6.9))).itemID
        let recent = try await store.insert(textInsertion("recent", capturedAt: .daysAgo(1))).itemID
        try await store.moveToTrash([old, recent])
        let restored = Date()
        #expect(try await store.restoreFromTrash([old, recent], now: restored) == [old, recent])
        _ = try await store.runCleanup(now: restored.addingTimeInterval(2 * 24 * 60 * 60))
        #expect(try await store.count() == 2)
        // One that had time left keeps its place.
        #expect(try await store.summary(for: recent)?.lastCopiedAt.timeIntervalSinceNow ?? 0 < -20 * 60 * 60)

        // A card of an earlier session belongs to this one once it is brought back.
        try await store.moveToTrash([recent])
        _ = try await store.beginSession()
        try await store.restoreFromTrash([recent])
        _ = try await store.setRetention(.currentSession)
        #expect(try await store.summary(for: recent) != nil)
    }

    @Test("A collected image is found by the text that was read in it")
    func collectedImageText() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let asset = try await workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
        let image = try await store.insert(imageInsertion(asset: asset.reference)).itemID
        try await store.setRecognizedText("Invoice 4711", for: image)
        let copy = try await store.addToCollection(image).itemID
        #expect(try await store.page(HistoryQuery(text: "invoice", scope: .collection)).itemIDs == [copy])
        #expect(try await store.recognizedText(for: copy) == "Invoice 4711")
    }

    @Test("Applications are found by their names in every language", arguments: ["app:Заметки", "app:заметки", "app:ЗАМ", "app:com.apple.notes", "from:Заметки"])
    func applicationNames(query: String) async throws {
        let workspace = try TempWorkspace()
        func insert(_ text: String, _ identifier: String, _ name: String) async throws -> ClipboardItemID {
            var insertion = textInsertion(text)
            insertion.sourceApp = SourceAppInfo(bundleIdentifier: identifier, name: name)
            return try await workspace.store.insert(insertion).itemID
        }
        let note = try await insert("a", "com.apple.Notes", "Заметки"), cafe = try await insert("b", "com.example.cafe", "Café")
        #expect(try await workspace.store.page(HistoryQuery(text: query)).itemIDs == [note])
        #expect(try await workspace.store.page(HistoryQuery(text: "app:CAFE")).itemIDs == [cafe])
        #expect(try await workspace.store.page(HistoryQuery(text: "app:nobody")).totalCount == 0)
    }
}
