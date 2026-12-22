import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Handling several cards, folders and the paste queue", .serialized)
@MainActor
struct OrganizingUITests {
    private func open(_ count: Int = 5) async throws -> (AppFixture, [ClipboardItemID]) {
        let fixture = try await AppFixture()
        var ids: [ClipboardItemID] = []
        for index in 0..<count {
            ids.insert(try await fixture.capture.workspace.store.insert(textInsertion("card \(index)", capturedAt: Date(timeIntervalSinceNow: Double(index) - 60))).itemID, at: 0)
        }
        fixture.panel.panelDidOpen()
        await fixture.panel.reload(.allClipboard)
        return (fixture, ids)
    }

    @Test("Chosen cards are copied, pinned, deleted and restored together")
    func together() async throws {
        let (fixture, ids) = try await open()
        let panel = fixture.panel, store = fixture.capture.workspace.store
        panel.toggleMark(ids[3])
        panel.extendMarks(to: ids[1])
        #expect(panel.marks.itemIDs == [ids[3], ids[2], ids[1]])
        await panel.copyMarked()
        #expect(fixture.capture.pasteboard.items.first?.string(for: "public.utf8-plain-text") == "card 1\ncard 2\ncard 3")
        #expect(panel.marks.isEmpty)

        panel.markAll()
        await panel.togglePins([ids[0], ids[1]])
        #expect(try await store.count(scope: .pinned) == 2)

        panel.selectForPaste(ids[0])
        await panel.delete([ids[0], ids[1], ids[4]])
        #expect(panel.visibleCards.map(\.id) == [ids[2], ids[3]])
        #expect(panel.selection == ids[2])
        #expect(panel.statusMessage?.text == "Deleted 3 cards")
        await panel.undoDeletion()
        #expect(panel.visibleCards.map(\.id) == ids)
        #expect(try await store.count(scope: .pinned) == 2)
    }

    @Test("Cards that leave the list are not handled any more")
    func marksFollowTheList() async throws {
        let (fixture, ids) = try await open()
        fixture.panel.markAll()
        fixture.panel.queryText = "card 2"
        #expect(await fixture.panel.settle())
        #expect(fixture.panel.marks.itemIDs == [ids[2]])
        fixture.panel.setSection(.links)
        #expect(fixture.panel.marks.isEmpty)
    }

    @Test("Deleted cards wait among the recently deleted ones, unless the user wants none kept")
    func recentlyDeleted() async throws {
        let (fixture, ids) = try await open(3)
        let panel = fixture.panel
        await panel.delete(ids[0])
        await panel.finishPendingDeletion()
        #expect(!panel.canUndoDeletion)
        await panel.recentlyDeleted.load()
        #expect(panel.recentlyDeleted.items.map(\.id) == [ids[0]])
        await panel.recentlyDeleted.restore([ids[0]])
        #expect(panel.recentlyDeleted.items.isEmpty)
        #expect(panel.visibleCards.map(\.id) == ids)

        fixture.settings.update { $0.deletedCardRetention = .none }
        await panel.delete(ids[1])
        #expect(try await fixture.capture.workspace.store.trashCount() == 1)
        await panel.finishPendingDeletion()
        #expect(try await fixture.capture.workspace.store.trashCount() == 0)
    }

    @Test("A folder takes new items, moved cards and copies of history cards")
    func folders() async throws {
        let (fixture, ids) = try await open(2)
        let panel = fixture.panel, store = fixture.capture.workspace.store
        panel.beginNewFolder(for: [ids[0]])
        panel.folderDraft?.folder.name = "Work"
        await panel.saveFolder()
        let work = try #require(panel.folders.first)
        #expect(panel.folderDraft == nil)
        #expect(try await store.page(HistoryQuery(scope: .collection, folderID: work.id)).totalCount == 1)
        // The history card stays where it was.
        #expect(try await store.summary(for: ids[0])?.isCollection == false)

        panel.beginNewFolder()
        panel.folderDraft?.folder.name = "WORK"
        await panel.saveFolder()
        #expect(panel.folderDraft?.error != nil)
        panel.closeSheet()
        #expect(!panel.hasSheet)

        panel.setSource(.collection)
        panel.setFolder(work.id)
        await panel.reload(.collection)
        #expect(panel.visibleCards.count == 1)
        panel.addItem()
        #expect(panel.newItemDraft?.folder == work)
        panel.updateNewItemText("a snippet")
        await panel.saveNewItem()
        #expect(panel.visibleCards.count == 2)
        #expect(panel.selectedFolder == work)
        await panel.deleteFolder(work)
        #expect(panel.selectedFolderID == nil)
        #expect(try await store.count(scope: .collection) == 2)
    }

    @Test("Markdown is saved as formatted text and keeps what was written")
    func markdownItem() async throws {
        let fixture = try await AppFixture()
        fixture.panel.addItem()
        fixture.panel.updateNewItemText("# Plan")
        // Typed text survives the change between the two ways of writing.
        fixture.panel.selectNewItemMode(.markdown)
        #expect(fixture.panel.pendingNewItemMode == nil)
        #expect(fixture.panel.newItemDraft?.text == "# Plan")
        fixture.panel.updateNewItemText("# Plan\n- **one**")
        await fixture.panel.saveNewItem()
        let card = try #require(try await fixture.capture.workspace.store.page(HistoryQuery(scope: .collection)).items.first)
        #expect(card.kind == .richText)
        let detail = try #require(await fixture.panel.detail(for: card.id))
        #expect(detail.plainText == "# Plan\n- **one**")
        #expect(detail.representation(.html)?.text?.contains("<strong>one</strong>") == true)
    }

    @Test("A template asks for its blanks and copies the finished text")
    func template() async throws {
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store
        let id = try await store.insert(textInsertion("Hi {{name}} from {{city:Berlin}}", destination: .collection)).itemID
        await fixture.panel.fillTemplate(id)
        #expect(fixture.panel.templateDraft?.template.fields.count == 2)
        fixture.panel.templateDraft?.values["name"] = "Ada"
        await fixture.panel.copyTemplate(try #require(fixture.panel.templateDraft))
        #expect(fixture.panel.templateDraft == nil)
        #expect(fixture.capture.pasteboard.items.first?.string(for: "public.utf8-plain-text") == "Hi Ada from Berlin")
        #expect(try await store.detail(for: id)?.plainText == "Hi {{name}} from {{city:Berlin}}")
        let plain = try await store.insert(textInsertion("no blanks")).itemID
        await fixture.panel.fillTemplate(plain)
        #expect(fixture.panel.templateDraft == nil)
    }

    @Test("The queue pastes in turn, and without permission leaves each card on the clipboard")
    func queue() async throws {
        let (fixture, ids) = try await open(4)
        let queue = fixture.panel.pasteQueue
        var messages: [String] = [], pasted: [String] = []
        queue.announce = { messages.append($0) }
        let board = fixture.capture.pasteboard
        queue.sender = PasteSender(isAllowed: { true }, post: { pasted.append(board.items.first?.string(for: "public.utf8-plain-text") ?? ""); return true }, modifiersAreDown: { false })
        fixture.panel.queueForPasting([ids[2], ids[0], ids[3], ids[1]])
        // Deleted while it waits, a card is passed over.
        await fixture.panel.delete(ids[3])
        for _ in 0..<2 { await queue.pasteNext(shortcut: "⌃⌥V") }
        #expect(pasted == ["card 1", "card 3"])
        #expect(messages.last?.hasPrefix("Pasted 2 of 3") == true)
        queue.sender.isAllowed = { false }
        await queue.pasteNext(shortcut: "⌃⌥V")
        #expect(pasted.count == 2)
        #expect(board.items.first?.string(for: "public.utf8-plain-text") == "card 2")
        #expect(messages.last?.contains("⌘V") == true)
        await queue.pasteNext(shortcut: "⌃⌥V")
        #expect(messages.last == "The paste queue is empty")
    }

    @Test("While collecting, everything copied lines up, but not what the queue pastes")
    func collecting() async throws {
        let fixture = try await AppFixture()
        let queue = fixture.panel.pasteQueue
        queue.sender = PasteSender(isAllowed: { false }, post: { false }, modifiersAreDown: { false })
        await fixture.capture.service.start()
        func copy(_ text: String) async throws {
            fixture.capture.pasteboard.copyText(text)
            await fixture.capture.service.tick()
            for _ in 0..<20 { await Task.yield() }
        }
        try await copy("before")
        queue.setCollects(true)
        try await copy("first")
        try await copy("second")
        #expect(queue.queue.entries.count == 2)
        await queue.pasteNext(shortcut: "⌃⌥V")
        #expect(!queue.queue.collectsCopies)
        await fixture.capture.service.tick()
        #expect(queue.queue.entries.count == 1)
    }

    @Test("Held keys delay a paste, and one that is never let go prevents it")
    func pasteWaitsForKeys() async {
        var checks = 0, posts = 0
        let patient = PasteSender(isAllowed: { true }, post: { posts += 1; return true }, modifiersAreDown: { checks += 1; return checks < 4 })
        #expect(await patient.paste())
        #expect(posts == 1)
        let stuck = PasteSender(isAllowed: { true }, post: { posts += 1; return true }, modifiersAreDown: { true })
        #expect(await !stuck.paste())
        #expect(posts == 1)
        #expect(PasteSender.keyCode(for: "v") != nil)
    }

    @Test("Short of memory, pictures nobody looks at are let go and the others stay")
    func memoryPressure() async throws {
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store
        let shown = try await store.insert(richTextInsertion("shown")).summary, hidden = try await store.insert(richTextInsertion("hidden")).summary
        let previews = fixture.panel.previews
        let held = previews.entry(for: shown.id)
        await previews.load(shown)
        await previews.load(hidden)
        previews.releaseUnused()
        #expect(previews.cachedEntryCount == 1)
        #expect(held.richText != nil)
        #expect(previews.entry(for: shown.id) === held)
        await previews.load(hidden)
        #expect(previews.richText(for: hidden.id) != nil)
    }

    @Test("Two chosen texts can be compared")
    func compare() async throws {
        let (fixture, ids) = try await open(3)
        fixture.panel.toggleMark(ids[0])
        #expect(!fixture.panel.canCompareMarked)
        fixture.panel.toggleMark(ids[1])
        #expect(fixture.panel.canCompareMarked)
        await fixture.panel.compareMarked()
        #expect(fixture.panel.comparison?.result.isIdentical == false)
    }

    @Test("The keys for several cards leave typing alone")
    func keys() {
        func action(_ key: UInt16, _ modifiers: HotkeyModifiers, typing: Bool = false, marks: Bool = false) -> PanelKeyAction {
            PanelKeyBindings.action(for: PanelKeyEvent(keyCode: key, modifiers: modifiers, isTextEditing: typing, hasVisibleCard: true, hasMarks: marks))
        }
        #expect(action(124, [.shift]) == .extendSelection(.right))
        #expect(action(124, [.shift], typing: true) == .none)
        #expect(action(PanelKeyBindings.aKeyCode, [.command]) == .selectAll)
        #expect(action(PanelKeyBindings.aKeyCode, [.command], typing: true) == .none)
        #expect(action(PanelKeyBindings.lKeyCode, [.command]) == .queueSelection)
        #expect(action(PanelKeyBindings.escapeKeyCode, [], marks: true) == .clearMarks)
        #expect(action(PanelKeyBindings.escapeKeyCode, []) == .dismiss)
    }
}
