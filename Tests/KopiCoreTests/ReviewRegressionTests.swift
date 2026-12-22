import Foundation
import Testing

@testable import KopiCore

/// One test for every finding of the review of 22 December 2026 that lies in the core. The
/// others are in ``ReviewUITests``.
@Suite("Review findings in the core")
struct ReviewRegressionTests {
    private func confidential(_ text: String) -> PasteboardItemSnapshot {
        PasteboardItemSnapshot(flavours: [flavour(.plainText, text), PasteboardFlavour(type: ConfidentialPasteboardMarker.concealed, data: Data())])
    }

    @Test("A confidential copy is not saved by collecting it either, unless the user allows such copies")
    func confidentialImport() async throws {
        let harness = try await CaptureHarness()
        harness.pasteboard.copy([confidential("hunter2")])
        await #expect(throws: ClipboardServiceError.confidentialContent) { try await harness.service.captureClipboard(into: .collection) }
        await #expect(throws: ClipboardServiceError.confidentialContent) { try await harness.service.readSnapshotForUser() }
        #expect(await harness.service.currentText() == nil)
        #expect(try await harness.workspace.store.count() == 0)
        // Refused without looking at it.
        #expect(harness.pasteboard.snapshotReadCount == 0)

        await harness.service.setSkipsConfidentialCopies(false)
        #expect(try await harness.service.captureClipboard(into: .collection).didCreateItem)
        await harness.service.setSkipsConfidentialCopies(true)
        harness.pasteboard.copyText("an ordinary copy")
        #expect(try await harness.service.captureClipboard(into: .collection).didCreateItem)
    }

    @Test("A password that lands on the clipboard while an ordinary copy is read is not saved")
    func confidentialDuringRead() async throws {
        let harness = try await CaptureHarness()
        harness.pasteboard.copyText("ordinary")
        harness.pasteboard.changeDuringNextRead(to: [confidential("hunter2")])
        await #expect(throws: ClipboardServiceError.confidentialContent) { try await harness.service.captureClipboard(into: .collection) }
        #expect(try await harness.workspace.store.count() == 0)
    }

    @Test("Copying files says which of them are gone")
    func missingFiles() async throws {
        let harness = try await CaptureHarness()
        let store = harness.workspace.store
        let kept = try harness.workspace.writeFile("kept.txt", contents: "1"), moved = try harness.workspace.writeFile("moved.txt", contents: "2")
        let other = try harness.workspace.writeFile("other.txt", contents: "3")
        let id = try await store.insert(fileInsertion([kept, moved, other])).itemID
        #expect(try await harness.service.copyCard(id).message == "Copied to clipboard")
        try FileManager.default.removeItem(at: moved)
        let partial = try await harness.service.copyCard(id)
        #expect(!partial.isComplete)
        #expect(partial.copiedFileCount == 2)
        #expect(partial.message == "Copied 2 of 3 files. “moved.txt” was moved or deleted")
        try FileManager.default.removeItem(at: other)
        #expect(try await harness.service.copyCard(id).message == "Copied 1 of 3 files. 2 were moved or deleted")
        try FileManager.default.removeItem(at: kept)
        await #expect(throws: ClipboardServiceError.originalMissing(id)) { try await harness.service.copyCard(id) }
    }

    @Test("A changed note is asked for until its text arrives")
    func unavailableNoteBody() async throws {
        let runner = FakeNotesRunner.sample()
        let client = NotesAutomationClient(runner: runner, permission: FixedPermissionChecker(.authorized))
        try await client.connect()
        let id = NotesFixtures.noteID(2), folders: Set = [NotesFixtures.folderID]
        await runner.setSummary(NotesFixtures.summary(2, date: NotesFixtures.baseDate.addingTimeInterval(900)))
        await runner.setContents([
            NotesFixtures.noteID(1): NotesFixtures.content(1), id: NotesFixtures.content(2, text: "New version"), NotesFixtures.noteID(3): NotesFixtures.content(3)
        ])
        await runner.setUnreadable([id])
        _ = try await client.refresh()
        #expect(try await client.searchNotes("New version", in: folders).isEmpty)
        await runner.setUnreadable([])
        _ = try await client.refresh()
        #expect(try await client.searchNotes("New version", in: folders).map(\.id) == [id])
        #expect(try await client.searchNotes("Body 2", in: folders).isEmpty)
        // Once read, it is left alone again.
        let reads = await runner.callCount("contents")
        _ = try await client.refresh()
        #expect(await runner.callCount("contents") == reads)
    }

    @Test("A note that is locked while it is being read gives nothing away")
    func lockedDuringRead() async throws {
        let runner = FakeNotesRunner.sample()
        let client = NotesAutomationClient(runner: runner, permission: FixedPermissionChecker(.authorized))
        try await client.connect()
        let id = NotesFixtures.noteID(1)
        let reads = await runner.callCount("contents")
        await runner.holdContentReads()
        async let note = client.notes(withIDs: [id])
        while await runner.callCount("contents") == reads { await Task.yield() }
        await runner.setSummary(NotesFixtures.summary(1, isProtected: true))
        // Locked notes are not read, so this does not wait for the read that is held.
        _ = try await client.refresh()
        await runner.releaseContentReads()
        let read = try #require(await note.first)
        #expect(read.metadata.isProtected)
        #expect(read.plainText.isEmpty && read.bodyHTML.isEmpty)
    }

    @Test("A card copied in two applications is found by either, and shows the last one")
    func severalSources() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        func copy(_ app: String, daysAgo: Double) async throws -> HistoryInsertionResult {
            var insertion = textInsertion("same words", capturedAt: .daysAgo(daysAgo))
            insertion.sourceApp = SourceAppInfo(bundleIdentifier: "com.example.\(app)", name: app)
            return try await store.insert(insertion)
        }
        let id = try await copy("First", daysAgo: 2).itemID
        #expect(try await copy("Second", daysAgo: 1).itemID == id)
        for app in ["First", "Second"] {
            #expect(try await store.page(HistoryQuery(sourceAppBundleIdentifier: "com.example.\(app)")).itemIDs == [id])
        }
        #expect(try await store.page(HistoryQuery(sourceAppBundleIdentifier: "com.example.Third")).itemIDs.isEmpty)
        #expect(try await store.summary(for: id)?.sourceApp?.name == "Second")
        #expect(try await store.sourceApplications().map(\.name) == ["First", "Second"])
        // Collecting without a source keeps what is known, and deleting forgets it.
        _ = try await store.insert(textInsertion("same words"))
        #expect(try await store.summary(for: id)?.sourceApp?.name == "Second")
        try await store.delete(id)
        #expect(try await store.sourceApplications().isEmpty)
    }

    @Test("A host with a port is an address, not a scheme", arguments: [
        ("example.com:8443/docs", "https://example.com:8443/docs"), ("localhost:3000", "https://localhost:3000"),
        ("192.168.1.4:8080?x=1", "https://192.168.1.4:8080?x=1"), ("http://example.com:80/a", "http://example.com:80/a"),
        ("tel:5551234", "tel:5551234"), ("mailto:ada@example.com", "mailto:ada@example.com"), ("example.com", "https://example.com"),
        ("com.example.app:item", "com.example.app:item"), ("example.com:99999", "example.com:99999")
    ])
    func linksWithPorts(typed: String, expected: String) {
        #expect(LinkInput.normalizedURL(from: typed)?.absoluteString == expected)
    }

    @Test("The cells of a table stay apart as plain text", arguments: [
        ("<table><tr><td>12</td><td>34</td></tr></table>", "12\t34"),
        ("<table>\n <thead>\n  <tr>\n   <th>A</th>\n   <th>B</th>\n  </tr>\n </thead>\n <tr><td>1<td>2\n <tr><td>3</table>", "A\tB\n1\t2\n3"),
        ("<table><tr><td><p>12</p></td><td><p>34</p><p>56</p></td></tr></table>", "12\t34\n56"),
        ("<table><tr><td></td><td>x</td><td></td></tr></table>", "\tx"),
        ("<p>Before</p><table><tr><td>1</td><td>2</td></tr></table><p>After words</p>", "Before\n1\t2\nAfter words"),
        ("Total<table><caption>My sums</caption><tr><td>1</td></tr></table>", "Total\nMy sums\n1"),
        ("<table><tr><td>a<table><tr><td>1</td><td>2</td></tr></table></td><td>b</td></tr></table>", "a\n1\t2\tb"),
        ("<td>no table</td> around", "no table around"), ("<p>one two</p>", "one two")
    ])
    func tableText(html: String, expected: String) {
        #expect(PlainTextExtraction.plainText(fromHTML: html) == expected)
    }

    @Test("Copying a table that is only HTML as plain text keeps its numbers apart")
    func tableCopy() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        harness.pasteboard.copy([richItem(html: "<table><tr><td>12</td><td>34</td></tr></table>")])
        guard case .captured(_, let result) = await harness.service.tick() else { Issue.record("not captured"); return }
        _ = try await harness.service.copyPlainTextToPasteboard(of: result.itemID)
        #expect(harness.pasteboard.items.first?.string(for: ClipboardRepresentationKind.plainText.pasteboardType) == "12\t34")
    }
}
