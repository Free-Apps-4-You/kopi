import Foundation
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Searching for several words")
struct SearchTermsTests {
    @Test("Words, passages in quotes and conditions are told apart", arguments: [
        ("invoice april", ["invoice", "april"]), ("  a   a b ", ["a", "b"]), ("\"see you soon\" ada", ["see you soon", "ada"]), ("\"still typ", ["still typ"]),
        ("\"name\": \"Ada\"", ["\"name\":", "Ada"]), ("5\" pipe", ["5\"", "pipe"]), ("\"", ["\""]), ("", []), ("app:Safari not:draft two words", ["two", "words"]),
        ("https://example.com/a?b=c", ["https://example.com/a?b=c"]),
        ("one two three four five six seven eight nine ten eleven twelve thirteen", ["one two three four five six seven eight nine ten eleven twelve thirteen"])
    ])
    func terms(query: String, expected: [String]) { #expect(SearchSyntax(query).terms == expected) }

    @Test("Cards are found by words in any order, the passage as typed first")
    func anyOrder() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        func insert(_ text: String, _ days: Double) async throws -> ClipboardItemID { try await store.insert(textInsertion(text, capturedAt: .daysAgo(days))).itemID }
        func find(_ query: String) async throws -> [ClipboardItemID] { try await store.page(HistoryQuery(text: query)).itemIDs }
        let passage = try await insert("The April Invoice is here", 5), apart = try await insert("Invoice for Ada, due in April", 3)
        let draft = try await insert("invoice draft of april", 2)
        _ = try await insert("april only", 1)
        #expect(try await find("april invoice") == [passage, draft, apart])
        #expect(try await find("\"april invoice\"") == [passage])
        #expect(try await find("invoice april not:draft") == [apart, passage])
        #expect(try await find("invoice not:\"due in\"") == [draft, passage])
        // Words too short for the index count as well.
        #expect(try await find("invoice is") == [passage])
        #expect(try await find("in ada") == [apart])
        #expect(try await find("not:of invoice") == [apart, passage])
        #expect(try await find("ÁPRIL invoice DUE") == [apart])
        #expect(try await find("not:april").isEmpty)
    }

    @Test("Folders narrow a search down")
    func folders() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let work = try await store.saveFolder(ClipFolder(name: "Büro Work"))
        let inside = try await store.insert(textInsertion("reply one", destination: .collection)).itemID
        try await store.insert(textInsertion("reply two", destination: .collection))
        try await store.setFolder(work.id, for: [inside])
        for query in ["folder:work", "folder:\"buro work\" reply", "reply folder:WORK"] { #expect(try await store.page(HistoryQuery(text: query)).itemIDs == [inside]) }
        #expect(try await store.page(HistoryQuery(text: "folder:nowhere")).totalCount == 0)
    }

    @Test("Pages of a ranked search neither repeat nor skip a card")
    func pages() async throws {
        let workspace = try TempWorkspace()
        for index in 0..<30 { try await workspace.store.insert(textInsertion(index.isMultiple(of: 3) ? "blue car \(index)" : "car \(index) in blue", capturedAt: .daysAgo(Double(index)))) }
        var ids: [ClipboardItemID] = []
        for offset in stride(from: 0, to: 30, by: 7) { ids += try await workspace.store.page(HistoryQuery(text: "blue car", page: HistoryPage(offset: offset, limit: 7))).itemIDs }
        #expect(ids.count == 30 && Set(ids).count == 30)
    }

    @Test("Every word that was found is marked, and the same words find passwords")
    @MainActor func marks() throws {
        let marked = try #require(SearchHighlight.marked("Invoice for April", query: "april invoice"))
        #expect(marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) } == ["Invoice", "April"])
        #expect(SearchHighlight.marked("Invoice", query: "april") == nil)
        #expect(SearchSyntax.matches("Bank Zürich", terms: ["zurich", "BANK"]) && !SearchSyntax.matches("Bank", terms: ["bank", "x"]))
    }
}
