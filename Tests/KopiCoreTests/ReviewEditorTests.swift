import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Review findings in the editors", .serialized)
@MainActor
struct ReviewEditorFeatureUITests {
    /// The editor as the composer shows it, in a window that is never on screen.
    @MainActor private final class Stage {
        let window: NSWindow
        let host = RichTextEditorHost()
        var document = RichTextDocument(plainText: "")
        var coordinator: RichTextEditorView.Coordinator!
        var text: FormattingTextView { host.textView }
        var undo: UndoManager { host.textView.undoManager! }

        init(_ content: String) {
            _ = NSApplication.shared
            window = NSWindow(contentRect: NSRect(x: -30_000, y: 0, width: 640, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            coordinator = RichTextEditorView.Coordinator(document: .init(get: { [unowned self] in document }, set: { [unowned self] in document = $0 }))
            host.textView.delegate = coordinator
            coordinator.follow(host.textView)
            host.setText(RichTextCoding.displayString(from: RichTextDocument(plainText: content)))
            window.layoutIfNeeded()
            window.makeFirstResponder(host.textView)
            undo.removeAllActions()
        }
    }

    nonisolated private static let sample = "Hello world, this is a longer text that goes on.\nSecond line with more words in it.\nThird line."
    private struct Command: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var content = ReviewEditorFeatureUITests.sample
        let range: NSRange
        let run: @MainActor @Sendable (FormattingTextView) -> Void
    }
    nonisolated private static let commands = [
        Command(testDescription: "bold", range: NSRange(location: 6, length: 5)) { $0.toggleBold() },
        Command(testDescription: "strikethrough", range: NSRange(location: 6, length: 5)) { $0.toggleStrike() },
        Command(testDescription: "title", range: NSRange(location: 6, length: 5)) { view in
            let menu = NSPopUpButton()
            menu.addItems(withTitles: ["Body", "Title"])
            menu.selectItem(at: 1)
            view.applyStyle(menu)
        },
        Command(testDescription: "table", range: NSRange(location: 6, length: 0)) { $0.insertTable() },
        Command(testDescription: "bullets", range: NSRange(location: 0, length: 95)) { $0.bulletList() },
        Command(testDescription: "bullets on one line", range: NSRange(location: 3, length: 0)) { $0.bulletList() },
        Command(testDescription: "numbers on one line", range: NSRange(location: 55, length: 0)) { $0.numberedList() },
        Command(testDescription: "checklist", range: NSRange(location: 0, length: 95)) { $0.checklist() },
        Command(testDescription: "checklist on one line", range: NSRange(location: 3, length: 0)) { $0.checklist() },
        Command(testDescription: "checklist on an empty last line", content: "One\n", range: NSRange(location: 4, length: 0)) { $0.checklist() },
        Command(testDescription: "return in a checklist", content: "☐ Milk\n☐ Bread\n☐ Butter", range: NSRange(location: 6, length: 0)) { $0.insertNewline(nil) },
        Command(testDescription: "return in an empty entry", content: "☐ Milk\n☐ \nafter and more words", range: NSRange(location: 9, length: 0)) { $0.insertNewline(nil) },
        Command(testDescription: "typing", range: NSRange(location: 5, length: 0)) { $0.insertText("XYZ", replacementRange: NSRange(location: 5, length: 0)) }
    ]

    @Test("Undoing takes back the command and nothing else, and the draft goes along", arguments: commands)
    private func undo(command: Command) async throws {
        let stage = Stage(command.content)
        let view = stage.text
        view.setSelectedRange(command.range)
        command.run(view)
        let changed = view.string
        try await Task.sleep(for: .milliseconds(15))
        for _ in 0..<2 {
            stage.undo.undo()
            #expect(view.string == command.content)
            #expect(!RichTextCoding.hasFormatting(view.attributedString()))
            #expect(stage.document.plainText == command.content && !stage.document.hasFormatting)
            stage.undo.redo()
            #expect(view.string == changed)
            #expect(stage.document.runs.map(\.text).joined() == view.string)
        }
    }

    @Test("What is typed after a command and undone altogether leaves the text as it was")
    func mixedUndo() async throws {
        let stage = Stage(Self.sample)
        stage.text.setSelectedRange(NSRange(location: 0, length: 5))
        stage.text.toggleBold()
        try await Task.sleep(for: .milliseconds(15))
        stage.text.setSelectedRange(NSRange(location: 5, length: 0))
        stage.text.insertText("!", replacementRange: NSRange(location: 5, length: 0))
        try await Task.sleep(for: .milliseconds(15))
        for _ in 0..<6 where stage.undo.canUndo {
            stage.undo.undo()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(stage.text.string == Self.sample && stage.document.plainText == Self.sample)
    }

    @Test("The plain and the Markdown editor save what they show after ⌘Z")
    func plainEditor() async throws {
        _ = NSApplication.shared
        final class Box { var text = "Hello" }
        let box = Box()
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PlainTextEditorView(text: Binding(get: { box.text }, set: { box.text = $0 })))
        window.layoutIfNeeded()
        func find(_ view: NSView) -> NSTextView? { (view as? NSTextView) ?? view.subviews.lazy.compactMap { find($0) }.first }
        let view = try #require(window.contentView.flatMap(find))
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertText(" there", replacementRange: NSRange(location: 5, length: 0))
        #expect(box.text == "Hello there")
        try await Task.sleep(for: .milliseconds(15))
        view.undoManager?.undo()
        #expect(view.string == "Hello" && box.text == "Hello")
    }

    @Test("Entries added to a numbered list move the numbers after them on")
    func numbers() async throws {
        let stage = Stage("one\ntwo\nthree")
        let view = stage.text
        view.setSelectedRange(NSRange(location: 0, length: 13))
        view.numberedList()
        let before = view.string
        try await Task.sleep(for: .milliseconds(15))
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "one").upperBound, length: 0))
        view.insertNewline(nil)
        view.insertText("new", replacementRange: view.selectedRange())
        let entries = view.string.split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        #expect(entries.map { $0[0].filter(\.isNumber) } == ["1", "2", "3", "4"])
        #expect(entries.map { $0[1] } == ["one", "new", "two", "three"])
        try await Task.sleep(for: .milliseconds(15))
        while stage.undo.canUndo, view.string != before { stage.undo.undo() }
        #expect(view.string == before)
    }

    @Test("A click anywhere on a check box ticks it, and one beside it does not")
    func checkBoxes() throws {
        let stage = Stage("☐ Milk\n☐ Bread")
        let view = stage.text
        let box = view.convert(stage.window.convertFromScreen(view.firstRect(forCharacterRange: NSRange(location: 7, length: 1), actualRange: nil)), from: nil)
        for step in 1...9 {
            #expect(view.checkBox(at: CGPoint(x: box.minX + box.width * CGFloat(step) / 10, y: box.midY)) == NSRange(location: 7, length: 1))
        }
        #expect(view.checkBox(at: CGPoint(x: box.maxX + 20, y: box.midY)) == nil)
    }
}

@Suite("Review findings in lists of the editor")
@MainActor
struct ReviewEditorListFeatureUITests {
    private func editor(_ html: String) throws -> FormattingTextView {
        let view = FormattingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.isRichText = true
        view.textStorage?.setAttributedString(RichTextCoding.displayString(from: try #require(RichTextCoding.document(fromHTML: html))))
        return view
    }

    /// Presses Return behind (or in front of) the first occurrence of a word, and types there.
    private func afterReturn(_ html: String, at word: String, inFront: Bool = false, times: Int = 1, typing: String = "|") throws -> String {
        let view = try editor(html)
        let range = (view.string as NSString).range(of: word)
        view.setSelectedRange(NSRange(location: inFront ? range.location : NSMaxRange(range), length: 0))
        for _ in 0..<times { view.insertNewline(nil) }
        view.insertText(typing, replacementRange: view.selectedRange())
        return view.string
    }

    @Test("Return makes an entry of the same list, above or below, and the numbers go on")
    func newEntries() throws {
        let numbers = "<ol><li>one</li><li>two</li><li>three</li></ol>"
        #expect(try afterReturn(numbers, at: "one") == "\t1\tone\n\t2\t|\n\t3\ttwo\n\t4\tthree\n")
        #expect(try afterReturn(numbers, at: "two", inFront: true) == "\t1\tone\n\t2\t\n\t3\t|two\n\t4\tthree\n")
        // In front of the marker itself.
        #expect(try afterReturn(numbers, at: "\t1", inFront: true) == "\t1\t\n\t2\t|one\n\t3\ttwo\n\t4\tthree\n")
        #expect(try afterReturn("<ol start=\"4\"><li>one</li><li>two</li></ol>", at: "one") == "\t4\tone\n\t5\t|\n\t6\ttwo\n")
        #expect(try afterReturn("<ol type=\"a\"><li>x</li><li>y</li><li>z</li></ol>", at: "y") == "\ta\tx\n\tb\ty\n\tc\t|\n\td\tz\n")
        #expect(try afterReturn("<ul><li>milk</li><li>bread</li></ul>", at: "milk", inFront: true) == "\t•\t\n\t•\t|milk\n\t•\tbread\n")
    }

    @Test("A list within a list, and another one further down, keep their numbers")
    func otherLists() throws {
        let nested = "<ol><li>a<ol><li>inner one</li><li>inner two</li></ol></li><li>b</li></ol><p>text</p><ol><li>other</li></ol>"
        #expect(try afterReturn(nested, at: "\ta") == "\t1\ta\n\t2\t|\n\t1\tinner one\n\t2\tinner two\n\t3\tb\ntext\n\t1\tother\n")
        #expect(try afterReturn(nested, at: "inner one") == "\t1\ta\n\t1\tinner one\n\t2\t|\n\t3\tinner two\n\t2\tb\ntext\n\t1\tother\n")
    }

    @Test("Return on an entry without text leaves the list, and the line stays")
    func leaving() throws {
        #expect(try afterReturn("<ol><li>one</li><li>two</li></ol>", at: "one", times: 2) == "\t1\tone\n|\n\t2\ttwo\n")
        #expect(try afterReturn("<ul><li>one</li><li>two</li></ul>", at: "two", times: 2) == "\t•\tone\n\t•\ttwo\n|\n")
        let view = try editor("<p>☑ Milk</p><p>☐ Bread</p>")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertNewline(nil)
        #expect(view.string == "☐ \n☑ Milk\n☐ Bread\n")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.insertNewline(nil)
        #expect(view.string == "\n☑ Milk\n☐ Bread\n")
        // A selection is replaced, but never the marker in front of it.
        view.setSelectedRange((view.string as NSString).range(of: "☑ Mi"))
        view.insertNewline(nil)
        #expect(view.string == "\n☑ \n☐ lk\n☐ Bread\n")
    }

    @Test("A table begins on a line of its own", arguments: [("Shopping list", 13, "Shopping list\nCell\tCell\n"), ("Shopping list\nmore", 13, "Shopping list\nCell\tCell\n"), ("more", 0, "Cell\tCell\n")])
    func tables(text: String, caret: Int, expected: String) throws {
        let view = FormattingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.isRichText = true
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
        view.setSelectedRange(NSRange(location: caret, length: 0))
        view.insertTable()
        let plain = RichTextCoding.editedDocument(from: view.attributedString()).plainText
        #expect(plain.hasPrefix(expected) && plain.hasSuffix(text == "Shopping list" ? "" : "more"))
        #expect(plain.components(separatedBy: "Cell\tCell").count == 4)
    }
}
