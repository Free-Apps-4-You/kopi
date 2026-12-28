import AppKit
import Combine
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

/// Only says that it is on screen and has the keyboard, so nobody loses theirs over a test.
final class OffstagePanel: KopiPanel {
    private var seemsVisible = false
    private var seemsKey = false
    override var isVisible: Bool { seemsVisible }
    override var isKeyWindow: Bool { seemsKey }
    override func makeKey() {
        guard canBecomeKey, !seemsKey else { return }
        seemsKey = true
        delegate?.windowDidBecomeKey?(Notification(name: NSWindow.didBecomeKeyNotification, object: self))
    }
    /// Nothing is drawn. The virtual graphics processor of an Intel Mac at GitHub ends the process for that.
    override func setFrame(_ frame: NSRect, display: Bool) { super.setFrame(frame, display: false) }
    override func orderFrontRegardless() { seemsVisible = true }
    override func orderFront(_ sender: Any?) { seemsVisible = true }
    override func orderOut(_ sender: Any?) {
        seemsVisible = false
        guard seemsKey else { return }
        seemsKey = false
        delegate?.windowDidResignKey?(Notification(name: NSWindow.didResignKeyNotification, object: self))
    }

    static func makeOffstage() -> KopiPanel {
        let panel = OffstagePanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
        panel.configure()
        return panel
    }
}

/// The panel and the wheel with everything around them, none of which is on screen.
@MainActor final class WindowRig {
    let fixture: AppFixture
    let controller: PanelController
    let wheel: RadialController
    var pastes = 0
    var store: HistoryStore { fixture.capture.workspace.store }
    var panel: PanelViewModel { fixture.panel }
    var copied: String? { fixture.capture.pasteboard.items.first?.string(for: "public.utf8-plain-text") }

    init(notes: FakeNotesRunner = .sample(), _ settings: (inout KopiSettings) -> Void = { _ in }) async throws {
        _ = NSApplication.shared
        fixture = try await AppFixture(runner: notes)
        fixture.settings.update(settings)
        controller = PanelController(model: fixture.panel, service: fixture.capture.service, settings: fixture.settings)
        wheel = RadialController(store: fixture.capture.workspace.store, service: fixture.capture.service, previews: fixture.panel.previews, panel: controller)
        controller.pasteSender = PasteSender(isAllowed: { true }, post: { [weak self] in self?.pastes += 1; return true }, modifiersAreDown: { false })
        controller.makePanel = OffstagePanel.makeOffstage
        wheel.makePanel = OffstagePanel.makeOffstage
        for toast in [controller.toast, wheel.toast] { toast.makePanel = OffstagePanel.makeOffstage }
        controller.willOpen = { [weak wheel] in wheel?.makeWay() }
    }

    func wait(_ done: () -> Bool) async throws { for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(4)) } }
    var isKey: Bool { controller.panel?.isKeyWindow == true }

    /// Does something once, just when the panel has begun to fold away. That lasts for a moment only, which
    /// a test that waits for it can miss on a slow machine.
    func onceItCloses(_ action: @escaping @MainActor () -> Void) {
        // Closing resets this among other things, and the next turn of the main thread comes long before its end.
        closing = panel.$expandedItemID.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.controller.isClosing else { return }
                self.closing = nil
                DispatchQueue.main.async(execute: action)
            }
        }
    }
    private var closing: AnyCancellable?
    func open() async throws {
        controller.open()
        // Passwords and notes are not a page of cards.
        try await wait { !controller.isOpening && (!panel.section.showsClipboardCards || panel.currentPage.hasLoaded) }
    }
    func close() async throws {
        controller.dismiss()
        try await wait { !controller.isClosing }
    }
    func key(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false, type: NSEvent.EventType = .keyDown) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.panel?.windowNumber ?? 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: code)!
    }
    var searchField: NSTextField? {
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.identifier?.rawValue == "kopi.search" { return field }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        return controller.panel?.contentView.flatMap(find)
    }
    var searchHasKeyboard: Bool { (controller.panel?.firstResponder as? NSTextView)?.delegate === searchField }
}

/// The panel and the wheel without a window on screen.
@Suite("Review findings in the windows", .serialized)
@MainActor
struct ReviewWindowFeatureUITests {
    private typealias Rig = WindowRig

    @Test("Asking for the panel again right after choosing a card leaves no paste behind")
    func noStalePaste() async throws {
        let rig = try await Rig { $0.pastesDirectly = true }
        let id = try await rig.store.insert(textInsertion("card")).itemID
        try await rig.open()
        var isBack = false
        rig.onceItCloses {
            rig.controller.toggle()
            isBack = true
        }
        rig.controller.choose(id)
        try await rig.wait { isBack && rig.controller.isVisible && !rig.controller.isOpening }
        #expect(isBack)
        try await rig.close()
        try await Task.sleep(for: .milliseconds(120))
        #expect(rig.pastes == 0 && rig.copied == "card")
        // Left alone, the card is pasted once.
        try await rig.open()
        rig.controller.choose(id)
        try await rig.wait { rig.pastes > 0 }
        #expect(rig.pastes == 1)
    }

    @Test("A double click pastes a card once, and the last of two choices is the one that counts")
    func doubleClick() async throws {
        let rig = try await Rig { $0.pastesDirectly = true }
        let first = try await rig.store.insert(textInsertion("first")).itemID, second = try await rig.store.insert(textInsertion("second")).itemID
        try await rig.open()
        rig.onceItCloses { rig.controller.choose(first) }
        rig.controller.choose(first)
        try await rig.wait { rig.pastes > 0 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.pastes == 1 && rig.copied == "first")
        // Both before the panel begins to close.
        try await rig.open()
        rig.controller.choose(first)
        rig.controller.choose(second)
        try await rig.wait { rig.pastes > 1 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.pastes == 2)
    }

    @Test("The paste queue asked for in the menu bar is on top of a form that was begun, and closing it leaves the form")
    func queueAboveForm() async throws {
        let rig = try await Rig()
        let id = try await rig.store.insert(textInsertion("Dear {{name}}")).itemID
        try await rig.open()
        await rig.panel.fillTemplate(id)
        rig.panel.templateDraft?.values["name"] = "Ada"
        rig.controller.dismiss(restoreFocus: false, reason: "clicked in another application")
        try await rig.wait { !rig.controller.isClosing }
        for open in [rig.panel.openPasteQueue, rig.panel.openRecentlyDeleted] {
            rig.controller.open(from: "menu")
            open()
            try await rig.wait { !rig.controller.isOpening }
            #expect((rig.panel.showsPasteQueue || rig.panel.showsRecentlyDeleted) && !rig.panel.sheetTakesText)
            rig.panel.closeSheet()
            #expect(!rig.panel.showsPasteQueue && !rig.panel.showsRecentlyDeleted && rig.panel.templateDraft?.values["name"] == "Ada" && rig.panel.sheetTakesText)
        }
        // The other way round the form comes on top.
        rig.panel.closeSheet()
        rig.panel.openPasteQueue()
        await rig.panel.fillTemplate(id)
        #expect(rig.panel.templateDraft != nil && !rig.panel.showsPasteQueue)
        rig.panel.closeSheet()
        try await rig.close()
    }

    @Test("What is typed while the panel folds away does not turn up in the next search")
    func typedWhileClosing() async throws {
        let rig = try await Rig()
        try await rig.store.insert(textInsertion("card"))
        try await rig.open()
        rig.controller.dismiss()
        rig.panel.queryText = "h"
        try await rig.wait { !rig.controller.isClosing }
        try await rig.open()
        #expect(rig.panel.queryText == "" && rig.panel.visibleCards.count == 1)
        try await rig.close()
    }

    @Test("Holding Space opens a preview once")
    func heldSpace() async throws {
        let rig = try await Rig()
        try await rig.store.insert(textInsertion("card"))
        try await rig.open()
        var changes: [Bool] = []
        let subscription = rig.panel.$preview.map { $0 != nil }.removeDuplicates().dropFirst().sink { changes.append($0) }
        for index in 0..<8 {
            _ = rig.controller.handleKeyDown(rig.key(49, " ", repeats: index > 0))
            try await Task.sleep(for: .milliseconds(15))
        }
        try await rig.wait { !changes.isEmpty }
        #expect(changes == [true])
        withExtendedLifetime(subscription) {}
        rig.panel.closePreview()
        try await rig.close()
    }

    @Test("Bringing the panel back leaves the keyboard in the fields of a sheet, and what was filled in survives a trip to another application")
    func sheets() async throws {
        let rig = try await Rig()
        let id = try await rig.store.insert(textInsertion("Dear {{name}}, see {{address}}")).itemID
        try await rig.open()
        await rig.panel.fillTemplate(id)
        rig.panel.templateDraft?.values["name"] = "Ada"
        try await Task.sleep(for: .milliseconds(150))
        rig.controller.panel?.makeFirstResponder(nil)
        rig.controller.panel?.orderOut(nil)
        rig.controller.panel?.orderFrontRegardless()
        rig.controller.toggle()
        #expect(rig.controller.isVisible && !rig.searchHasKeyboard)
        rig.controller.dismiss(restoreFocus: false, reason: "clicked in another application")
        try await rig.wait { !rig.controller.isClosing }
        try await rig.open()
        #expect(rig.panel.templateDraft?.values["name"] == "Ada" && !rig.searchHasKeyboard)
        rig.panel.closeSheet()
        // One that was only opened goes with the panel.
        await rig.panel.fillTemplate(id)
        try await rig.close()
        #expect(rig.panel.templateDraft == nil)
    }

    @Test("A click on a card counts wherever macOS has moved the panel")
    func movedPanel() async throws {
        let rig = try await Rig()
        try await rig.open()
        let panel = try #require(rig.controller.panel)
        func click(_ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let middle = NSPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
        #expect(!rig.controller.handleLocalClick(click(middle)))
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX - 5_000, y: panel.frame.minY))
        #expect(!rig.controller.handleLocalClick(click(middle)))
        #expect(rig.controller.handleLocalClick(click(NSPoint(x: 3, y: 3))))
        try await rig.wait { !rig.controller.isClosing }
    }

    @Test("Composers take the keyboard and give it back", arguments: [false, true])
    func composers(isPassword: Bool) async throws {
        let rig = try await Rig()
        if isPassword { rig.panel.setSection(.passwords) }
        try await rig.open()
        #expect(rig.searchHasKeyboard)
        rig.panel.addItem()
        try await rig.wait { !rig.searchHasKeyboard }
        #expect(!rig.searchHasKeyboard)
        if isPassword { rig.panel.passwords.cancel() } else { rig.panel.cancelNewItem() }
        try await rig.wait { rig.searchHasKeyboard }
        #expect(rig.searchHasKeyboard)
        try await rig.close()
    }

    @Test("Leafing through the wheel keeps the card under the pointer selected, and letting go copies it at once")
    func wheelPages() async throws {
        let rig = try await Rig()
        for index in 0..<16 { try await rig.store.insert(textInsertion("card \(index)", capturedAt: Date(timeIntervalSinceNow: Double(index) - 60))) }
        var pointer = NSPoint(x: 600, y: 400)
        rig.wheel.pointer = { pointer }
        rig.wheel.press()
        try await rig.wait { !rig.wheel.state.loading }
        pointer = NSPoint(x: rig.wheel.center.x + 150, y: rig.wheel.center.y)
        rig.wheel.updateSelection()
        #expect(rig.wheel.state.selected == 2)
        rig.wheel.switchPage(1)
        try await rig.wait { !rig.wheel.state.loading }
        #expect(rig.wheel.state.page == 1 && rig.wheel.state.selected == 2)
        // Long enough that this is no tap.
        try await Task.sleep(for: .milliseconds(320))
        let time = await ContinuousClock().measure {
            rig.wheel.release()
            while rig.copied == nil { try? await Task.sleep(for: .milliseconds(1)) }
        }
        #expect(rig.copied == "card 5" && !rig.wheel.isOpen)
        #expect(time < .milliseconds(80), "took \(time)")
        try await Task.sleep(for: .milliseconds(150))
    }

    @Test("The panel and the wheel are not open together, and the wheel knows every keyboard")
    func wheelAndPanel() async throws {
        let rig = try await Rig()
        let pinned = try await rig.store.insert(textInsertion("pinned")).itemID
        for index in 0..<8 { try await rig.store.insert(textInsertion("card \(index)")) }
        _ = try await rig.store.setPinned(true, for: pinned)
        rig.wheel.pointer = { NSPoint(x: 600, y: 400) }
        rig.wheel.show()
        try await rig.wait { !rig.wheel.state.loading }
        // The digits of a French keyboard need ⇧, and P is where an American one has its R on Dvorak.
        #expect(rig.wheel.handleKey(rig.key(19, "é")) && rig.wheel.state.selected == 1)
        #expect(rig.wheel.handleKey(rig.key(15, "p", .option)) && rig.wheel.state.source == .pinned)
        try await rig.open()
        #expect(!rig.wheel.isOpen && rig.controller.isVisible)
        try await rig.close()
    }

    @Test("A snippet with blanks chosen on the wheel is asked about in the panel")
    func wheelSnippet() async throws {
        let rig = try await Rig()
        try await rig.store.insert(textInsertion("Hi {{name}}", destination: .collection))
        rig.wheel.pointer = { NSPoint(x: 600, y: 400) }
        rig.wheel.show()
        _ = rig.wheel.handleKey(rig.key(8, "c"))
        try await rig.wait { !rig.wheel.state.loading && rig.wheel.state.source == .collection }
        _ = rig.wheel.handleKey(rig.key(18, "1"))
        _ = rig.wheel.handleKey(rig.key(36))
        try await rig.wait { rig.panel.templateDraft != nil && !rig.controller.isOpening }
        #expect(rig.controller.isVisible && rig.panel.templateDraft?.template.fields.count == 1 && rig.copied == nil)
        rig.panel.closeSheet()
        try await rig.close()
    }

    @Test("A French ⌘Z undoes a deletion and does not close the panel")
    func shortcutsReachThePanel() async throws {
        let rig = try await Rig()
        let id = try await rig.store.insert(textInsertion("card")).itemID
        try await rig.open()
        await rig.panel.delete(id)
        #expect(rig.panel.canUndoDeletion)
        // The current layout of this Mac decides what a key types, so the layout is only as French as that.
        #expect(rig.controller.handleKeyDown(rig.key(6, "z", .command)))
        try await rig.wait { !rig.panel.visibleCards.isEmpty }
        #expect(rig.controller.isVisible && rig.panel.visibleCards.map(\.id) == [id])
        #expect(rig.controller.handleKeyDown(rig.key(48, "\t", .control)) && rig.panel.section == .text)
        try await rig.close()
    }
}

@Suite("Review findings in shortcuts, messages and lists", .serialized)
@MainActor
struct ReviewDetailsFeatureUITests {
    @Test("Shortcuts other applications need cannot be taken, and keys without a letter have a name")
    func hotkeys() {
        let cases: [(UInt16, HotkeyModifiers, String, String?)] = [
            (8, .command, "c", nil), (13, .command, "w", nil), (6, [.command, .shift], "Z", nil), (40, .shift, "K", nil),
            (9, [.option, .command], "v", "⌥⌘V"), (2, .command, "d", "⌘D"), (11, [.command, .shift], "b", "⇧⌘B"), (96, .shift, "\u{F708}", "⇧F5"),
            (126, .control, "\u{F700}", "⌃↑"), (53, .control, "\u{1B}", "⌃⎋")
        ]
        for (code, modifiers, characters, expected) in cases {
            let captured = HotkeyDefinition.captured(keyCode: code, modifiers: modifiers, characters: characters)
            #expect((captured.map { $0.isValid && !$0.isReserved } == true ? captured?.displayString : nil) == expected, "key \(code)")
        }
    }

    @Test("The shortcuts Kopi comes with are fine")
    func ownHotkeys() {
        for hotkey in [HotkeyDefinition.default, KopiSettings.defaultPasteQueueHotkey, KopiSettings.defaultPlainPasteHotkey] + RadialTrigger.allCases.map(\.hotkey) { #expect(hotkey.isValid && !hotkey.isReserved) }
    }

    @Test("Drops say what became of them and leave a search alone")
    func drops() async throws {
        let fixture = try await AppFixture()
        let panel = fixture.panel, store = fixture.capture.workspace.store
        panel.panelDidOpen()
        let card = try await store.insert(textInsertion("card 2")).summary
        let folder = try await store.saveFolder(ClipFolder(name: "Work"))
        await panel.reloadFolders()
        panel.queryText = "card 2"
        #expect(await panel.settle())
        func drop(_ providers: [NSItemProvider], into folderID: ClipFolderID? = nil) async throws -> String? {
            panel.showStatus("")
            panel.collectDropped(providers, into: folderID)
            for _ in 0..<400 where panel.statusMessage?.text == "" { try await Task.sleep(for: .milliseconds(5)) }
            return panel.statusMessage?.text
        }
        #expect(try await drop([CardDrag.provider(for: panel.dragSource(for: card))]) == "Added to Collection")
        #expect(panel.queryText == "card 2")
        #expect(try await drop([CardDrag.provider(for: panel.dragSource(for: card))], into: folder.id) == "Moved to Work")
        #expect(try await drop([NSItemProvider()]) == "There is nothing in this that Kopi can keep")
    }

    @Test("A shelf that is visited again starts at its beginning")
    func shelves() async throws {
        let fixture = try await AppFixture()
        for change in [{ $0.setSource(.pinned) }, { $0.setSource(nil) }, { $0.setSource(.pinned) }, { $0.setSection(.text) }] as [(PanelViewModel) -> Void] {
            let before = fixture.panel.listToken
            change(fixture.panel)
            #expect(fixture.panel.listToken > before)
        }
    }

    @Test("Another search in Notes is about its best match, and a note's preview closes with the panel")
    func notes() async throws {
        let fixture = try await AppFixture()
        await fixture.notes.connect()
        fixture.panel.panelDidOpen()
        fixture.panel.setSection(.notes)
        let last = try #require(fixture.notes.filteredNotes.last)
        fixture.notes.selection = last.id
        fixture.notes.searchText = String(try #require(fixture.notes.filteredNotes.first).title.prefix(3))
        await fixture.notes.settle()
        #expect(fixture.notes.selection == nil)
        await fixture.notes.preparePreview(last)
        #expect(fixture.notes.preview != nil)
        fixture.panel.panelDidClose()
        #expect(fixture.notes.preview == nil)
    }

    @Test("The pointer stays where it was when another space comes up, and the panel closed")
    func hover() {
        var state = NotchHoverState()
        let target = CGRect(x: 100, y: 100, width: 50, height: 20)
        state.suppress(at: CGPoint(x: 110, y: 110), targets: [target])
        #expect(state.isSuppressed && state.update(point: CGPoint(x: 111, y: 110), targets: [target], now: 0, delay: 0) == nil)
        #expect(state.update(point: .zero, targets: [target], now: 1, delay: 0) == nil && !state.isSuppressed)
        #expect(state.update(point: CGPoint(x: 111, y: 110), targets: [target], now: 2, delay: 0.3) == 2.3)
    }
}
