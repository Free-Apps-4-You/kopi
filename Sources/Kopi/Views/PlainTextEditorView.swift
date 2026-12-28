import AppKit
import SwiftUI

/// Native editing and focus once the editor actually joins its window. This avoids
/// racing SwiftUI focus against the search field when a composer is first inserted.
struct PlainTextEditorView: NSViewRepresentable {
    @Binding var text: String
    var label = "Item text"

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    func makeNSView(context: Context) -> NSScrollView {
        let editor = ComposerTextView()
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.font = .systemFont(ofSize: 12)
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.string = text
        editor.delegate = context.coordinator
        context.coordinator.follow(editor)
        editor.setAccessibilityLabel(label)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = editor
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let editor = scroll.documentView as? NSTextView else { return }
        if !editor.hasMarkedText(), editor.string != text { editor.string = text }
        editor.setAccessibilityLabel(label)
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        private var undoObserver: UndoObserver?
        init(text: Binding<String>) { self.text = text }

        /// Takes over what is undone and redone as well.
        func follow(_ editor: NSTextView) {
            undoObserver = UndoObserver(undoManager: { [weak editor] in editor?.undoManager }) { [weak self, weak editor] in
                if let editor { self?.text.wrappedValue = editor.string }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
        }
    }
}

private final class ComposerTextView: SteadyTextView {
    /// The keyboard went to something else while the editor was on screen. SwiftUI attaches the
    /// view once more when it starts to leave, which must not take the keyboard back.
    private var hasGivenUpKeyboard = false

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if window != nil { hasGivenUpKeyboard = true }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isKeyWindow, !self.hasGivenUpKeyboard else { return }
            window.makeFirstResponder(self)
        }
    }
}
