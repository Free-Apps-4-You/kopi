import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("QA findings in the interface", .serialized)
@MainActor
struct QAUIFindingsTests {
    private func text(_ fixture: AppFixture) -> String? { fixture.capture.pasteboard.items.first?.string(for: "public.utf8-plain-text") }

    @Test("Nothing offers to undo what was removed for good")
    func undoAfterRemovalForGood() async throws {
        let fixture = try await AppFixture()
        let panel = fixture.panel, store = fixture.capture.workspace.store
        panel.panelDidOpen()
        func deleteOne() async throws -> ClipboardItemID {
            let id = try await store.insert(textInsertion("card \(UUID())")).itemID
            await panel.reload(.allClipboard)
            await panel.delete(id)
            #expect(panel.canUndoDeletion)
            return id
        }
        _ = try await deleteOne()
        _ = try await store.clearHistory()
        await panel.historyWasCleared()
        #expect(!panel.canUndoDeletion && panel.statusMessage?.offersUndo != true)

        let id = try await deleteOne()
        await panel.recentlyDeleted.removeForGood([id])
        #expect(!panel.canUndoDeletion)
        _ = try await deleteOne()
        await panel.recentlyDeleted.empty()
        #expect(!panel.canUndoDeletion)

        // Gone without the panel knowing, for example to make room.
        let gone = try await deleteOne()
        try await store.removeFromTrash([gone])
        await panel.undoDeletion()
        #expect(panel.statusMessage?.isError == true)
    }

    @Test("Choosing a snippet asks for its blanks, and other cards are copied as they are")
    func snippets() async throws {
        let fixture = try await AppFixture()
        let panel = fixture.panel, store = fixture.capture.workspace.store
        let controller = PanelController(model: panel, service: fixture.capture.service, settings: fixture.settings)
        controller.toast.makePanel = OffstagePanel.makeOffstage
        let snippet = try await store.insert(textInsertion("Hi {{name}}", destination: .collection)).itemID
        let code = try await store.insert(textInsertion("<p>{{ user }}</p>")).itemID
        let automatic = try await store.insert(textInsertion("{{date:yyyy}}!", destination: .collection)).itemID
        func wait(_ done: () -> Bool) async throws { for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) } }

        controller.choose(code)
        try await wait { text(fixture) != nil }
        #expect(text(fixture) == "<p>{{ user }}</p>")
        controller.choose(automatic)
        try await wait { text(fixture)?.hasSuffix("!") == true }
        #expect(text(fixture) == "\(Calendar(identifier: .gregorian).component(.year, from: Date()))!")
        controller.choose(snippet)
        try await wait { panel.templateDraft != nil }
        #expect(panel.templateDraft?.template.fields.map(\.name) == ["name"])
        #expect(text(fixture)?.hasPrefix("Hi") == false)
        panel.templateDraft?.values["name"] = "Ada"
        await panel.copyTemplate(try #require(panel.templateDraft))
        #expect(text(fixture) == "Hi Ada")
        // ⌘C takes the card as it is, blanks and all.
        controller.copy(snippet)
        try await wait { text(fixture) == "Hi {{name}}" }
        #expect(text(fixture) == "Hi {{name}}")
    }

    @Test("A snippet that was to be pasted is pasted once it is filled in")
    func snippetsArePasted() async throws {
        let fixture = try await AppFixture()
        fixture.settings.update { $0.pastesDirectly = true }
        var requests = 0
        fixture.panel.onPasteRequested = { requests += 1 }
        let id = try await fixture.capture.workspace.store.insert(textInsertion("{{a}}", destination: .collection)).itemID
        var draft = try #require(await fixture.panel.snippet(of: id))
        draft.pastes = true
        draft.values["a"] = "b"
        await fixture.panel.copyTemplate(draft)
        #expect(requests == 1 && text(fixture) == "b")
    }

    @Test("Filling in a formatted snippet keeps its formatting")
    func formattedSnippet() async throws {
        let fixture = try await AppFixture()
        let id = try await fixture.capture.workspace.store.insert(richTextInsertion("Dear {{name}}, 😀 {{name}} on {{day:Monday}}", destination: .collection)).itemID
        var draft = try #require(await fixture.panel.snippet(of: id))
        draft.values["name"] = "Zoë"
        try await fixture.panel.write(draft)
        #expect(text(fixture) == "Dear Zoë, 😀 Zoë on Monday")
        let rtf = try #require(fixture.capture.pasteboard.items.first?.data(for: "public.rtf"))
        let document = try #require(RichTextCoding.document(fromRTF: rtf))
        #expect(document.plainText.hasPrefix("Dear Zoë"))
        #expect(document.runs.allSatisfy { $0.traits.contains(.bold) })
    }

    @Test("The menu knows about blanks further down than the card shows")
    func blanksBelowTheExcerpt() async throws {
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store
        let long = try await store.insert(textInsertion(String(repeating: "word ", count: 100) + "{{name}}", destination: .collection)).summary
        let plain = try await store.insert(textInsertion(String(repeating: "word ", count: 100), destination: .collection)).summary
        for card in [long, plain] { await fixture.panel.previews.load(card) }
        #expect(fixture.panel.previews.entry(for: long.id).hasBlanks)
        #expect(!fixture.panel.previews.entry(for: plain.id).hasBlanks)
    }

    @Test("The paste queue fills in what fills itself in, and lets go of cards that are gone")
    func queue() async throws {
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store, queue = fixture.panel.pasteQueue
        queue.sender.isAllowed = { false }
        let year = try await store.insert(textInsertion("{{date:yyyy}}", destination: .collection)).itemID
        let gone = try await store.insert(textInsertion("gone")).itemID, kept = try await store.insert(textInsertion("kept")).itemID
        queue.add([year, gone, kept])
        await queue.pasteNext(shortcut: "⌃⌥V")
        #expect(text(fixture)?.count == 4)
        _ = try await store.delete(gone)
        await queue.forgetMissingCards()
        #expect(queue.queue.entries.map(\.itemID) == [kept])
    }

    @Test("Collecting a card again leaves its copy in the folder it is in")
    func collectingAgain() async throws {
        let fixture = try await AppFixture()
        let panel = fixture.panel, store = fixture.capture.workspace.store
        let folder = try await store.saveFolder(ClipFolder(name: "Work"))
        await panel.reloadFolders()
        let id = try await store.insert(textInsertion("text")).itemID
        await panel.reload(.allClipboard)
        await panel.move([id], to: folder.id)
        await panel.move([id], to: nil)
        let copy = try #require(try await store.page(HistoryQuery(scope: .collection)).items.first)
        #expect(copy.folderID == folder.id)
        // Taking the collected card itself out of its folder still works.
        await panel.reload(.collection)
        await panel.move([copy.id], to: nil)
        #expect(try await store.summary(for: copy.id)?.folderID == nil)
    }

    @Test("A search from another application is not hidden by what was open")
    func searchFromOutside() async throws {
        let fixture = try await AppFixture()
        fixture.panel.panelDidOpen()
        fixture.panel.showsRecentlyDeleted = true
        fixture.panel.beginNewFolder()
        fixture.panel.showSearch("invoice")
        #expect(!fixture.panel.hasSheet)
        #expect(fixture.panel.queryText == "invoice")
    }

    @Test("Shortcuts are where the keyboard has their letters", arguments: [
        // Key, what it types with ⌘, and what it should do.
        (UInt16(16), "z", PanelKeyAction.undoDeletion), (6, "y", .none), // German
        (12, "a", .selectAll), (0, "q", .none), (13, "z", .undoDeletion), (6, "w", .none), // French
        (31, "o", .openSelection), (41, "s", .none), (6, ";", .none), (45, "b", .none), (37, "l", .queueSelection),
        (6, "я", .undoDeletion), (35, "з", .togglePin), (6, "", .undoDeletion) // Cyrillic, and nothing known
    ])
    func keyboardLayouts(key: UInt16, characters: String, expected: PanelKeyAction) {
        #expect(PanelKeyBindings.action(for: PanelKeyEvent(keyCode: key, characters: characters, modifiers: [.command], hasVisibleCard: true, canUndoDeletion: true)) == expected)
    }

    @Test("Keys go through the tabs, to the search field and to both ends of the list")
    func navigationKeys() async throws {
        func action(_ key: UInt16, _ modifiers: HotkeyModifiers = [], typing: Bool = false, _ presentation: PanelPresentation = .grid) -> PanelKeyAction {
            PanelKeyBindings.action(for: PanelKeyEvent(keyCode: key, modifiers: modifiers, presentation: presentation, isTextEditing: typing, hasVisibleCard: true))
        }
        #expect(action(48, [.control]) == .switchSection(1) && action(48, [.control, .shift], .preview) == .switchSection(-1))
        #expect(action(48, [.control], .editor) == .none && action(48) == .none)
        #expect(action(3, [.command], typing: true) == .focusSearch)
        #expect(action(115) == .moveSelection(.first) && action(125, [.command]) == .moveSelection(.last))
        #expect(action(116, typing: true) == .moveSelection(.pageUp) && action(121) == .moveSelection(.pageDown))

        func move(_ direction: GridDirection, _ index: Int?) -> Int? { direction.destination(from: index, count: 30, columns: 4) }
        #expect(move(.last, nil) == 29 && move(.first, 17) == 0)
        #expect(move(.pageDown, 5) == 13 && move(.pageDown, 27) == 29)
        #expect(move(.pageUp, 13) == 5 && move(.pageUp, 6) == 2)

        let fixture = try await AppFixture()
        fixture.panel.showSection(-1)
        #expect(fixture.panel.section == .passwords)
        fixture.panel.showSection(1)
        #expect(fixture.panel.section == .all)
    }

    @Test("A long message is shown whole and long enough to be read")
    func toasts() {
        let short = PanelToastView.size(of: "Copied"), long = PanelToastView.size(of: "Copied. Press ⌘V, or allow Kopi under System Settings → Privacy & Security → Accessibility")
        #expect(long.width <= 480 && long.height > short.height + 10)
        #expect(PanelToastController.duration(of: "Copied") == .seconds(2.4))
        #expect(PanelToastController.duration(of: String(repeating: "x", count: 90)) == .seconds(7))
    }

    @Test("Two deletions right after each other each keep their time to be undone")
    func quickDeletions() async throws {
        let fixture = try await AppFixture()
        let panel = fixture.panel, store = fixture.capture.workspace.store
        panel.panelDidOpen()
        let ids = [try await store.insert(textInsertion("a")).itemID, try await store.insert(textInsertion("b")).itemID]
        await panel.reload(.allClipboard)
        async let first: Void = panel.delete(ids[0])
        async let second: Void = panel.delete(ids[1])
        _ = await (first, second)
        #expect(try await store.trashCount() == 2)
        #expect(panel.canUndoDeletion)
    }
}
