import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Review findings in the layout of the editors", .serialized)
@MainActor
struct ReviewEditorLoopFeatureUITests {
    static func page(paragraphs: Int) -> String {
        let style = "color: rgb(32, 33, 34); font-family: sans-serif; font-size: 16px; font-weight: 400; background-color: rgb(255, 255, 255);"
        var random = SeededRandom(seed: 21)
        let words = ["a", "clipboard", "that", "keeps", "what", "matters", "and", "stays", "out", "of", "the", "way", "for", "everything", "copied", "since", "yesterday"]
        return "<meta charset='utf-8'>" + (0..<paragraphs).map { index in
            let text = (0..<Int.random(in: 20...70, using: &random)).map { _ in words.randomElement(using: &random)! }.joined(separator: " ")
            return "<p style=\"margin: 0.5em 0px 1em; \(style)\">\(text) <a href=\"https://example.com/\(index)\" style=\"color: rgb(51, 102, 204);\">a link</a>, <b>bold</b> and more.</p>"
        }.joined()
    }

    /// With the newer text system AppKit ended the process here, nearly every time.
    @Test("An editor can be opened on a long text, written in, scrolled and resized", arguments: ["60 paragraphs", "400 paragraphs", "plain"])
    func longTexts(kind: String) async throws {
        _ = NSApplication.shared
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store, model = fixture.panel
        let html = Self.page(paragraphs: kind == "60 paragraphs" ? 60 : 400), text = PlainTextExtraction.plainText(fromHTML: html)
        let id = try await store.insert(kind == "plain" ? textInsertion(String(repeating: text + "\n", count: 4)) : ClipboardItemInsertion(kind: .richText, text: text, representations: [
            ClipboardRepresentation(kind: .plainText, payload: .text(text)), ClipboardRepresentation(kind: .html, payload: .text(html))])).itemID
        // The panel of the application, beyond the edge of the screen and without the keyboard.
        let panel = KopiPanel.make()
        panel.isReleasedWhenClosed = false
        panel.contentView = WindowTransitionHost(rootView: PanelRootView(model: model, commands: PanelCommands(copy: { _ in }, dismiss: {}, openSettings: {})))
        panel.setFrame(CGRect(x: -30_000, y: -30_000, width: 924, height: 604), display: false)
        await model.reload(.allClipboard)
        panel.orderFrontRegardless()
        model.panelDidOpen()
        model.panelDidReveal()
        func editor() -> NSTextView? {
            func find(_ view: NSView) -> NSTextView? {
                if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
                return view.subviews.lazy.compactMap { find($0) }.first
            }
            return panel.contentView.flatMap(find)
        }
        for _ in 0..<2 {
            await model.beginEditing(id)
            for _ in 0..<200 where editor() == nil { try await Task.sleep(for: .milliseconds(5)) }
            let view = try #require(editor())
            try await Task.sleep(for: .milliseconds(120))
            view.insertText("Kopi ", replacementRange: NSRange(location: 40, length: 0))
            view.scrollRangeToVisible(NSRange(location: view.string.utf16.count - 1, length: 1))
            try await Task.sleep(for: .milliseconds(60))
            panel.setContentSize(CGSize(width: 760, height: 520))
            try await Task.sleep(for: .milliseconds(60))
            panel.setContentSize(CGSize(width: 924, height: 604))
            #expect(view.frame.height > 2_000)
            #expect(model.editor?.text.contains("Kopi ") == true)
            model.discardAndContinue()
            for _ in 0..<200 where editor() != nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        panel.orderOut(nil)
    }

    @Test("The height that was asked for last is the one that stays")
    func lastHeight() async throws {
        func size(after sizes: [CGSize]) async throws -> CGSize {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let view = SteadyTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 10))
            view.isVerticallyResizable = false
            window.contentView?.addSubview(view)
            try await Task.sleep(for: .milliseconds(20))
            sizes.forEach(view.setFrameSize)
            try await Task.sleep(for: .milliseconds(40))
            return view.frame.size
        }
        let growing = [20, 30, 40, 50, 60, 900].map { CGSize(width: 200, height: $0) }
        #expect(try await size(after: growing) == CGSize(width: 200, height: 900))
        #expect(try await size(after: growing + [CGSize(width: 200, height: 50)]) == CGSize(width: 200, height: 50))
        #expect(try await size(after: growing + [CGSize(width: 250, height: 120)]) == CGSize(width: 250, height: 120))
    }
}
