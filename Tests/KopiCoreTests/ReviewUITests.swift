import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

/// One test for every finding of the review of 22 December 2026 that lies in the interface.
@Suite("Review findings in the interface", .serialized)
@MainActor
struct ReviewUITests {
    @Test("After unpinning a previewed card, every key and button means the card on show")
    func unpinnedPreview() async throws {
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store, panel = fixture.panel
        let a = try await store.insert(textInsertion("card A")).itemID, b = try await store.insert(textInsertion("card B")).itemID
        _ = try await store.setPinned(true, for: b, now: .daysAgo(1))
        _ = try await store.setPinned(true, for: a)
        panel.panelDidOpen()
        panel.setSource(.pinned)
        await panel.reload(.pinned)
        await panel.openPreview(a)
        await panel.togglePin(a)
        #expect(panel.visibleCards.map(\.id) == [b])
        // The preview is what the user sees, so Return copies it.
        #expect(panel.pasteTarget == a)
        // What the preview's Copy button does afterwards.
        panel.selectForPaste(a)
        panel.closePreview()
        #expect(panel.pasteTarget == b)
        await panel.delete(try #require(panel.pasteTarget))
        #expect(try await store.summary(for: a) != nil)
        #expect(try await store.summary(for: b) == nil)
    }

    @Test("Return right after typing copies what was searched for")
    func fastSearch() async throws {
        // Longer than anybody waits, so nothing but settling can bring the answer.
        let fixture = try await AppFixture(debounce: .seconds(20))
        let store = fixture.capture.workspace.store, panel = fixture.panel
        let bravo = try await store.insert(textInsertion("Bravo release notes", capturedAt: .daysAgo(1))).itemID
        let alpha = try await store.insert(textInsertion("Alpha meeting agenda")).itemID
        panel.panelDidOpen()
        await panel.reload(.allClipboard)
        #expect(panel.pasteTarget == alpha)
        #expect(panel.isSettled)
        panel.queryText = "Bravo"
        #expect(!panel.isSettled)
        #expect(await panel.settle())
        #expect(panel.pasteTarget == bravo)

        // Both match, and the newest match is the first one again, whatever was selected before.
        panel.queryText = "a"
        #expect(await panel.settle())
        #expect(panel.pasteTarget == alpha)
        // A search without any match leaves nothing to copy.
        panel.queryText = "zebra"
        #expect(await panel.settle())
        #expect(panel.pasteTarget == nil)
        panel.panelDidClose()
    }

    @Test("Return right after typing copies the note that was searched for")
    func fastNotesSearch() async throws {
        let fixture = try await AppFixture()
        await fixture.notes.connect()
        fixture.notes.searchText = "Body 3"
        #expect(!fixture.notes.isSettled)
        await fixture.notes.settle()
        #expect(fixture.notes.isSettled)
        #expect(fixture.notes.pasteTarget?.id == NotesFixtures.noteID(3))
    }

    @Test("A note that gets locked loses its content on screen at once")
    func lockedNotePreview() async throws {
        let runner = FakeNotesRunner.sample()
        let fixture = try await AppFixture(runner: runner)
        await fixture.notes.connect()
        let note = try #require(fixture.notes.notes.first { $0.id == NotesFixtures.noteID(1) })
        await fixture.notes.preparePreview(note)
        #expect(fixture.notes.preview?.note?.plainText == "Body 1")
        await runner.setSummary(NotesFixtures.summary(1, isProtected: true))
        await fixture.notes.refresh(silently: true)
        #expect(fixture.notes.preview?.metadata.isProtected == true)
        #expect(fixture.notes.preview?.note == nil)
        #expect(fixture.notes.preview?.richText == nil)
        #expect(fixture.notes.preview?.error == NotesTabViewModel.lockedMessage)
        // Neither the new nor the old description of the note gets at its text.
        #expect(await fixture.notes.copyText(of: note) == false)
        #expect(fixture.capture.pasteboard.writeRequests.isEmpty)
        await fixture.notes.preparePreview(note)
        #expect(fixture.notes.preview?.note == nil)
    }

    @Test("An open note follows changes made in Apple Notes")
    func changedNotePreview() async throws {
        let runner = FakeNotesRunner.sample()
        let fixture = try await AppFixture(runner: runner)
        await fixture.notes.connect()
        await fixture.notes.preparePreview(try #require(fixture.notes.notes.first { $0.id == NotesFixtures.noteID(1) }))
        await runner.setContents([NotesFixtures.noteID(1): NotesFixtures.content(1, text: "Changed text")])
        await runner.setSummary(NotesFixtures.summary(1, date: NotesFixtures.baseDate.addingTimeInterval(500)))
        await fixture.notes.refresh(silently: true)
        for _ in 0..<100 where fixture.notes.preview?.note?.plainText != "Changed text" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fixture.notes.preview?.note?.plainText == "Changed text")
    }

    @Test("Collecting a confidential copy is refused and explained")
    func confidentialCollect() async throws {
        let fixture = try await AppFixture()
        fixture.capture.pasteboard.copy([PasteboardItemSnapshot(flavours: [
            flavour(.plainText, "hunter2"), PasteboardFlavour(type: ConfidentialPasteboardMarker.concealed, data: Data())
        ])])
        fixture.panel.setSource(.collection)
        await fixture.panel.pasteClipboardIntoCollection()
        #expect(fixture.panel.statusMessage?.isError == true)
        #expect(fixture.panel.statusMessage?.text.contains("confidential") == true)
        fixture.panel.addItem()
        await fixture.panel.pasteIntoNewItem()
        #expect(fixture.panel.newItemDraft?.hasContent == false)
        #expect(fixture.panel.newItemDraft?.error?.contains("confidential") == true)
        #expect(try await fixture.capture.workspace.store.count() == 0)
    }

    @Test("A link with a port opens, also one saved without its scheme")
    func linkWithPort() async throws {
        let fixture = try await AppFixture()
        let id = try await fixture.capture.workspace.store.insert(linkInsertion("example.com:8443/docs")).itemID
        #expect(await fixture.panel.openTargets(of: id).map(\.absoluteString) == ["https://example.com:8443/docs"])
        for address in ["javascript:alert(1)", "file:///etc/passwd", "kopi://open"] {
            let unsafe = try await fixture.capture.workspace.store.insert(linkInsertion(address)).itemID
            #expect(await fixture.panel.openTargets(of: unsafe).isEmpty)
        }
    }

    @Test("The checklist button adds a box on an empty line, wherever that is")
    func checklistOnEmptyLine() {
        func checklist(_ text: String, at location: Int) -> String {
            let view = FormattingTextView()
            view.textStorage?.setAttributedString(NSAttributedString(string: text))
            view.setSelectedRange(NSRange(location: location, length: 0))
            view.checklist()
            return view.string
        }
        #expect(checklist("Shopping\n", at: 9) == "Shopping\n☐ ")
        #expect(checklist("", at: 0) == "☐ ")
        #expect(checklist("One\n\nTwo", at: 4) == "One\n☐ \nTwo")
        #expect(checklist("Milk", at: 2) == "☐ Milk")
        #expect(checklist("☐ Milk", at: 4) == "Milk")
    }

    @Test("Lists keep their bullets and numbers when formatted text is read again, and never get two")
    func listMarkers() throws {
        let html = "<ul><li>one</li><li>two</li></ul><p>between</p><ol><li>first</li><li>second</li></ol>"
        let copied = try #require(RichTextCoding.document(fromHTML: html))
        let read = try #require(copied.preservedRTF.flatMap(RichTextCoding.document(fromRTF:)))
        for document in [copied, read] {
            let lines = RichTextCoding.attributedString(from: document).string.split(separator: "\n").map { $0.split(separator: "\t").joined(separator: " ") }
            #expect(lines == ["• one", "• two", "between", "1 first", "2 second"] || lines == ["• one", "• two", "between", "1. first", "2. second"], "\(lines)")
        }
        // Saving after an edit writes one marker for each entry, and real lists into the HTML.
        let edited = RichTextCoding.completed(RichTextCoding.editedDocument(from: RichTextCoding.attributedString(from: read)))
        let again = try #require(edited.preservedRTF.flatMap(RichTextCoding.document(fromRTF:)))
        #expect(again.plainText.count { $0 == "•" } == 2)
        #expect(edited.preservedHTML?.components(separatedBy: "<li").count == 5)
        #expect(edited.preservedHTML?.contains("•") == false)
        let plain = NSAttributedString(string: "\tindented\ntext")
        #expect(RichTextCoding.withListMarkers(plain).string == plain.string)
    }

    @Test("Text copied from a web page does not bring the page's white or black along")
    func pageBackground() throws {
        func shown(_ style: String, dropping: Bool = true) throws -> (background: NSColor?, foreground: NSColor?) {
            let document = try #require(RichTextCoding.document(fromHTML: "<span style=\"\(style)\">R46P4</span>"))
            let text = RichTextCoding.displayString(from: document, dropsPageBackground: dropping)
            return (text.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor, text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        }
        for style in ["background-color: rgb(255, 255, 255); color: rgb(15, 23, 42)", "background-color: rgb(249, 250, 251); color: rgb(17, 24, 39)",
                      "background-color: rgb(24, 24, 27); color: rgb(250, 250, 250)"] {
            let result = try shown(style)
            #expect(result.background == nil)
            #expect(result.foreground == .labelColor)
        }
        #expect(try shown("background-color: rgb(249, 250, 251); color: rgb(100, 116, 139)").foreground == .secondaryLabelColor)
        // Colours somebody chose stay: a coloured word, and a marker with its dark text.
        let link = try shown("background-color: white; color: rgb(37, 99, 235)")
        #expect(link.background == nil && link.foreground != .labelColor)
        let marker = try shown("background-color: rgb(255, 243, 160); color: rgb(15, 23, 42)")
        #expect(marker.background != nil && marker.foreground != .labelColor)
        // The editor saves what it holds, so there everything is kept.
        #expect(try shown("background-color: white; color: rgb(15, 23, 42)", dropping: false).background != nil)
    }

    @Test("An editor on its way out does not take the keyboard back")
    func closingEditorKeepsQuiet() async throws {
        _ = NSApplication.shared
        let window = NSPanel(contentRect: CGRect(x: -30_000, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(), field = NSTextField(), host = RichTextEditorHost()
        window.contentView = content
        content.addSubview(field)
        content.addSubview(host)
        try await Task.sleep(for: .milliseconds(30))
        #expect(window.firstResponder === host.textView)
        window.makeFirstResponder(field)
        // What SwiftUI does when the closing animation begins.
        host.removeFromSuperview()
        content.addSubview(host)
        try await Task.sleep(for: .milliseconds(30))
        #expect(window.firstResponder !== host.textView)
    }

    @Test("Folders can be left out in Settings one by one")
    func notesFolders() async throws {
        let fixture = try await AppFixture()
        await fixture.notes.connect()
        #expect(fixture.notes.folders.allSatisfy(fixture.notes.isIncluded))
        fixture.notes.setIncluded(false, for: NotesFixtures.otherFolder)
        #expect(fixture.notes.isIncluded(NotesFixtures.defaultFolder))
        #expect(!fixture.notes.isIncluded(NotesFixtures.otherFolder))
        #expect(fixture.notes.notes.count == 3)
    }

    @Test("The wheel only speaks of letting go while a key is held")
    func radialHints() {
        #expect(RadialView.hint(hasSelection: true, isLatched: false, action: "copy").hasPrefix("Release"))
        let latched = RadialView.hint(hasSelection: true, isLatched: true, action: "copy")
        #expect(!latched.contains("Release") && latched.contains("Return"))
        #expect(!RadialView.hint(hasSelection: false, isLatched: true, action: "copy").contains("Release"))
    }

    @Test("Keys in a preview are about the card being previewed")
    func previewKeys() {
        func action(_ key: UInt16, _ modifiers: HotkeyModifiers = [], typing: Bool = false, selected: Bool = false) -> PanelKeyAction {
            PanelKeyBindings.action(for: PanelKeyEvent(keyCode: key, modifiers: modifiers, presentation: .preview, isTextEditing: typing,
                                                      hasVisibleCard: true, hasTextSelection: selected))
        }
        #expect(action(PanelKeyBindings.spaceKeyCode, typing: true) == .closePreview)
        #expect(action(PanelKeyBindings.cKeyCode, [.command]) == .copySelection)
        // Text selected in the preview is what ⌘C means then.
        #expect(action(PanelKeyBindings.cKeyCode, [.command], selected: true) == .none)
        #expect(action(PanelKeyBindings.deleteKeyCode, [.command], typing: true) == .deleteSelection)
        #expect(action(PanelKeyBindings.pKeyCode, [.command]) == .togglePin)
        #expect(action(PanelKeyBindings.zKeyCode, [.command]) == .none)
    }
}
