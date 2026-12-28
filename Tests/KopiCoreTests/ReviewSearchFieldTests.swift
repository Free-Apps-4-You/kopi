import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Review findings in the search field", .serialized)
@MainActor
struct ReviewSearchFieldFeatureUITests {
    private static let end = NSRange(location: NSNotFound, length: 0)

    /// The panel's own root view in a window that is never on screen.
    private struct Rig {
        let fixture: AppFixture
        let window: NSWindow
        let editor: NSTextView
    }

    private func rig() async throws -> Rig {
        _ = NSApplication.shared
        let fixture = try await AppFixture(debounce: .milliseconds(20))
        for text in ["한국 여행", "日本語のメモ", "été", "plain"] { try await fixture.capture.workspace.store.insert(textInsertion(text)) }
        let window = KopiPanel.make()
        window.setFrame(NSRect(x: -30_000, y: 0, width: 880, height: 560), display: false)
        window.contentView = WindowTransitionHost(rootView: PanelRootView(model: fixture.panel, commands: PanelCommands(copy: { _ in }, dismiss: {}, openSettings: {})))
        window.contentView?.layoutSubtreeIfNeeded()
        fixture.panel.panelDidOpen()
        await fixture.panel.reload(.allClipboard)
        try await Task.sleep(for: .milliseconds(120))
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.identifier?.rawValue == "kopi.search" { return field }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        window.makeFirstResponder(try #require(window.contentView.flatMap(find)))
        return Rig(fixture: fixture, window: window, editor: try #require(window.firstResponder as? NSTextView))
    }

    @Test("Letters that are being put together survive whatever happens in the panel meanwhile")
    func composing() async throws {
        let rig = try await rig()
        func mark(_ text: String) { rig.editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: Self.end) }
        mark("ㅎ")
        try await Task.sleep(for: .milliseconds(60))
        mark("하")
        rig.fixture.panel.showStatus("Something was copied")
        try await Task.sleep(for: .milliseconds(60))
        mark("한")
        await rig.fixture.panel.reload(.allClipboard)
        try await Task.sleep(for: .milliseconds(60))
        #expect(rig.editor.hasMarkedText() && rig.editor.string == "한")
        rig.editor.insertText("한국", replacementRange: Self.end)
        try await eventually { rig.fixture.panel.visibleCards.map(\.excerpt) == ["한국 여행"] }
        #expect(rig.editor.string == "한국" && rig.fixture.panel.queryText == "한국")
        // An accent that is typed before its letter works the same way.
        rig.fixture.panel.queryText = ""
        try await Task.sleep(for: .milliseconds(60))
        mark("´")
        try await Task.sleep(for: .milliseconds(60))
        rig.editor.insertText("é", replacementRange: Self.end)
        try await eventually { rig.fixture.panel.queryText == "é" }
        #expect(rig.editor.string == "é")
    }

    private struct LateForm: View {
        @FocusState private var focus: Int?
        @ObservedObject var hasFields: PanelState<Bool>
        var body: some View {
            VStack {
                TextField("Search", text: .constant(""))
                if hasFields.value {
                    TextField("Title", text: .constant("")).focused($focus, equals: 1)
                    TextField("Name", text: .constant("")).focused($focus, equals: 2)
                }
            }
            .startsTyping(in: 1, $focus)
        }
    }

    @Test("A form gets the keyboard also when its fields are late, and keeps it where the user takes it")
    func lateFields() async throws {
        _ = NSApplication.shared
        let window = OffstagePanel.makeOffstage(), hasFields = PanelState(false)
        window.contentView = NSHostingView(rootView: LateForm(hasFields: hasFields))
        window.setFrame(NSRect(x: -30_000, y: 0, width: 300, height: 200), display: false)
        window.present()
        window.contentView?.layoutSubtreeIfNeeded()
        func fields() -> [NSTextField] {
            func all(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(all) }
            return window.contentView.map(all)?.filter(\.isEditable) ?? []
        }
        func typing() -> String? { fields().first { $0.currentEditor() != nil && $0.currentEditor() === window.firstResponder }?.placeholderString }
        try await eventually { !fields().isEmpty }
        window.makeFirstResponder(try #require(fields().first))
        try await Task.sleep(for: .milliseconds(150))
        #expect(typing() == "Search")
        // The search field had been typed into until here. That is what happened with the form as well.
        hasFields.value = true
        try await eventually { typing() == "Title" }
        window.makeFirstResponder(try #require(fields().last))
        try await Task.sleep(for: .milliseconds(200))
        #expect(typing() == "Name")
    }

    @Test("⌘Z in the search field takes the search back as well")
    func undo() async throws {
        let rig = try await rig()
        for letter in "plain" { rig.editor.insertText(String(letter), replacementRange: Self.end) }
        try await eventually { rig.fixture.panel.queryText == "plain" }
        while rig.editor.undoManager?.canUndo == true { rig.editor.undoManager?.undo() }
        try await eventually { rig.fixture.panel.queryText == "" && rig.fixture.panel.visibleCards.count == 4 }
        #expect(rig.editor.string == "")
    }
}
