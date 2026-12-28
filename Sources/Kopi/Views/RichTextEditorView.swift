import AppKit
import SwiftUI
import KopiCore

/// The editor with the same frame around its text as every other field has. The toolbar stays
/// above it.
struct RichTextField: View {
    @Binding var document: RichTextDocument

    var body: some View {
        RichTextEditorView(document: $document)
            .background {
                Color.clear.kopiInputSurface().padding(.top, RichTextEditorHost.toolbarHeight + RichTextEditorHost.toolbarSpacing)
            }
    }
}

/// Native rich-text editing preserves tables, paragraph styles and inline formatting.
/// Saves carry the full attributed document as HTML and RTF alongside searchable text.
struct RichTextEditorView: NSViewRepresentable {
    @Binding var document: RichTextDocument

    func makeCoordinator() -> Coordinator {
        Coordinator(document: $document)
    }

    func makeNSView(context: Context) -> RichTextEditorHost {
        let host = RichTextEditorHost()
        host.textView.delegate = context.coordinator
        context.coordinator.follow(host.textView)
        host.setText(RichTextCoding.displayString(from: document))
        context.coordinator.lastEmitted = document
        return host
    }

    func updateNSView(_ nsView: RichTextEditorHost, context: Context) {
        context.coordinator.document = $document
        guard context.coordinator.lastEmitted != document, !nsView.textView.hasMarkedText() else { return }
        context.coordinator.lastEmitted = document
        nsView.setText(RichTextCoding.displayString(from: document))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var document: Binding<RichTextDocument>
        /// Document last exchanged with the text view, so update cycles stop here.
        var lastEmitted: RichTextDocument?
        private var undoObserver: UndoObserver?

        init(document: Binding<RichTextDocument>) {
            self.document = document
        }

        /// Takes over what is undone and redone as well.
        func follow(_ textView: NSTextView) {
            undoObserver = UndoObserver(undoManager: { [weak textView] in textView?.undoManager }) { [weak self, weak textView] in
                if let textView { self?.emit(textView) }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            emit(textView)
        }

        private func emit(_ textView: NSTextView) {
            let document = RichTextCoding.editedDocument(from: textView.attributedString())
            lastEmitted = document
            self.document.wrappedValue = document
        }
    }
}

/// Scroll view, toolbar and text view of the rich-text editor.
final class RichTextEditorHost: NSView {
    let textView = FormattingTextView()

    private let scrollView = NSScrollView()
    static let toolbarHeight: CGFloat = 28
    static let toolbarSpacing: CGFloat = 8

    init() {
        super.init(frame: .zero)
        wantsLayer = true

        textView.isRichText = true
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.drawsBackground = false
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.labelColor
        ]
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let toolbar = NSStackView(views: [
            toolbarButton(symbol: "bold", action: #selector(FormattingTextView.toggleBold), tooltip: "Bold ⌘B"),
            toolbarButton(symbol: "italic", action: #selector(FormattingTextView.toggleItalic), tooltip: "Italic ⌘I"),
            toolbarButton(symbol: "underline", action: #selector(FormattingTextView.toggleUnderline), tooltip: "Underline ⌘U"),
            toolbarButton(symbol: "strikethrough", action: #selector(FormattingTextView.toggleStrike), tooltip: "Strikethrough"),
            toolbarButton(symbol: "list.bullet", action: #selector(FormattingTextView.bulletList), tooltip: "Bulleted list"),
            toolbarButton(symbol: "list.number", action: #selector(FormattingTextView.numberedList), tooltip: "Numbered list"),
            toolbarButton(symbol: "checklist", action: #selector(FormattingTextView.checklist), tooltip: "Checklist"),
            toolbarButton(symbol: "tablecells", action: #selector(FormattingTextView.insertTable), tooltip: "Insert 2 × 3 table"),
            toolbarButton(symbol: "paintpalette", action: #selector(FormattingTextView.showColorPicker), tooltip: "Text color")
        ])
        toolbar.orientation = .horizontal
        toolbar.spacing = 5
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let styles = NSPopUpButton()
        styles.addItems(withTitles: ["Body", "Title", "Heading", "Subheading", "Monospaced"])
        styles.target = textView
        styles.action = #selector(FormattingTextView.applyStyle(_:))
        styles.setAccessibilityLabel("Paragraph style")
        styles.controlSize = .regular
        styles.font = .systemFont(ofSize: 12)
        toolbar.insertArrangedSubview(styles, at: 0)
        addSubview(toolbar)
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: Self.toolbarHeight),
            scrollView.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: Self.toolbarSpacing),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RichTextEditorHost is created in code")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            // SwiftUI attaches the view once more when it starts to leave. By then the keyboard
            // belongs to the search field again.
            guard let self, let window = self.window, !self.textView.hasGivenUpKeyboard else { return }
            window.makeFirstResponder(self.textView)
        }
    }

    func setText(_ attributed: NSAttributedString) {
        textView.textStorage?.setAttributedString(attributed)
    }

    private func toolbarButton(symbol: String, action: Selector, tooltip: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? NSImage()
        // The accent of Kopi. A tint would be overruled by the one chosen for macOS.
        let look = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(KopiTheme.accent)]))
        let button = KopiTooltipButton(image: image.withSymbolConfiguration(look) ?? image, target: textView, action: action)
        button.bezelStyle = .texturedRounded
        button.controlSize = .regular
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        button.hintText = tooltip
        return button
    }
}

/// Text view that owns the ⌘B, ⌘I and ⌘U shortcuts of the editor.
final class FormattingTextView: SteadyTextView {
    /// The keyboard went to something else while the editor was on screen.
    private(set) var hasGivenUpKeyboard = false

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if window != nil { hasGivenUpKeyboard = true }
        return true
    }

    /// The colours close with the editor they were opened for, which they would otherwise go on
    /// telling about every choice after it is gone.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, showsColors else { return }
        showsColors = false
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.setAction(nil)
        NSColorPanel.shared.orderOut(nil)
    }
    private var showsColors = false

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "b": toggleBold(); return
            case "i": toggleItalic(); return
            case "u": toggleUnderline(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    @objc func toggleBold() { toggle(.bold) }
    @objc func toggleItalic() { toggle(.italic) }
    @objc func toggleUnderline() { toggle(.underline) }

    @objc func showColorPicker() {
        window?.makeFirstResponder(self)
        let panel = NSColorPanel.shared
        panel.setTarget(self)
        panel.setAction(#selector(NSTextView.changeColor(_:)))
        // Kopi is not the active application while its panel is open, and the colours would stay
        // hidden for that reason, or behind the panel.
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
        showsColors = true
        panel.orderFrontRegardless()
    }

    @objc func toggleStrike() {
        if selectedRange().length == 0 {
            typingAttributes[.strikethroughStyle] = (typingAttributes[.strikethroughStyle] as? Int ?? 0) == 0 ? 1 : 0
            return
        }
        transformSelection { text in
            let range = NSRange(location: 0, length: text.length)
            let current = text.length > 0 ? (text.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? NSNumber)?.intValue ?? 0 : 0
            text.addAttribute(.strikethroughStyle, value: current == 0 ? 1 : 0, range: range)
        }
    }

    @objc func applyStyle(_ sender: NSPopUpButton) {
        let font: NSFont
        switch sender.indexOfSelectedItem {
        case 1: font = .boldSystemFont(ofSize: 24)
        case 2: font = .boldSystemFont(ofSize: 18)
        case 3: font = .boldSystemFont(ofSize: 15)
        case 4: font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        default: font = .systemFont(ofSize: 13)
        }
        transformSelection(paragraphs: true) { text in
            text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
        }
        typingAttributes[.font] = font
        window?.makeFirstResponder(self)
    }

    @objc func bulletList() { applyList(marker: .disc) }
    @objc func numberedList() { applyList(marker: .decimal) }
    override func mouseDown(with event: NSEvent) {
        if let box = checkBox(at: convert(event.locationInWindow, from: nil)) {
            insertText((string as NSString).substring(with: box) == "☐" ? "☑" : "☐", replacementRange: box)
            return
        }
        super.mouseDown(with: event)
    }

    /// The check box under a point. The place for the insertion mark nearest to its right half is
    /// already the one behind it, so both neighbours are looked at.
    func checkBox(at point: NSPoint) -> NSRange? {
        let index = characterIndexForInsertion(at: point), text = string as NSString
        return [index, index - 1].filter { $0 >= 0 && $0 < text.length }.map { NSRange(location: $0, length: 1) }.first { range in
            guard ["☐", "☑"].contains(text.substring(with: range)), let window else { return false }
            let rect = convert(window.convertFromScreen(firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
            return rect.insetBy(dx: -1, dy: -1).contains(point)
        }
    }

    @objc func checklist() {
        // An empty last line has nothing to transform, and neither has an empty text.
        let paragraph = (string as NSString).paragraphRange(for: selectedRange())
        if paragraph.length == 0 {
            insertFormatted(NSAttributedString(string: "☐ ", attributes: typingAttributes), replacementRange: paragraph)
            window?.makeFirstResponder(self)
            return
        }
        transformSelection(paragraphs: true) { text in
            var paragraphs: [NSRange] = []
            (text.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { _, range, _, _ in paragraphs.append(range) }
            for paragraph in paragraphs.reversed() {
                let line = (text.string as NSString).substring(with: paragraph)
                if line.hasPrefix("☐ ") || line.hasPrefix("☑ ") {
                    text.deleteCharacters(in: NSRange(location: paragraph.location, length: 2))
                } else {
                    let attributes = text.attributes(at: paragraph.location, effectiveRange: nil)
                    text.insert(NSAttributedString(string: "☐ ", attributes: attributes), at: paragraph.location)
                }
            }
        }
    }

    private func applyList(marker: NSTextList.MarkerFormat) {
        let list = NSTextList(markerFormat: marker, options: 0)
        let range = (string as NSString).paragraphRange(for: selectedRange())
        let style = NSMutableParagraphStyle()
        style.textLists = [list]
        style.headIndent = 24
        if range.length == 0 {
            var attributes = typingAttributes
            attributes[.paragraphStyle] = style
            insertFormatted(NSAttributedString(string: "\t" + list.marker(forItemNumber: 1) + "\t", attributes: attributes), replacementRange: range)
            typingAttributes = attributes
            return
        }
        transformSelection(paragraphs: true) { text in
            var paragraphs: [NSRange] = []
            (text.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { _, range, _, _ in
                paragraphs.append(range)
            }
            for (index, paragraph) in paragraphs.enumerated().reversed() {
                let oldStyle = text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
                let wasList = oldStyle?.textLists.isEmpty == false
                let removing = oldStyle?.textLists.last?.markerFormat == marker
                let paragraphText = (text.string as NSString).substring(with: paragraph)
                let prefixLength = wasList && paragraphText.hasPrefix("\t") ? paragraphText.dropFirst().firstIndex(of: "\t").map { paragraphText.distance(from: paragraphText.startIndex, to: $0) + 1 } ?? 0 : 0
                let updated = oldStyle?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                updated.textLists = removing ? [] : [list]
                updated.headIndent = removing ? 0 : 24
                text.addAttribute(.paragraphStyle, value: updated, range: paragraph)
                var attributes = text.attributes(at: paragraph.location, effectiveRange: nil)
                attributes[.paragraphStyle] = updated
                text.replaceCharacters(in: NSRange(location: paragraph.location, length: prefixLength), with: NSAttributedString(string: removing ? "" : "\t" + list.marker(forItemNumber: index + 1) + "\t", attributes: attributes))
            }
        }
    }

    // MARK: - Return in a list

    /// An entry of a list or a checklist, whose marker is part of the text.
    private struct ListEntry {
        /// The line and its break.
        let paragraph: NSRange
        /// The marker as it is shown, without the tabs or the space around it.
        let marker: String
        /// The marker with everything up to the text of the entry.
        let markerLength: Int
        /// `nil` for a checklist.
        let list: NSTextList?
        let isEmpty: Bool
    }

    private static let listMarker = try? NSRegularExpression(pattern: #"^\t([^\t\n]*)\t"#)

    private static func entry(in text: NSAttributedString, at location: Int) -> ListEntry? {
        let string = text.string as NSString
        let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
        guard paragraph.length > 0 else { return nil }
        let line = string.substring(with: paragraph).trimmingCharacters(in: .newlines) as NSString
        if line.hasPrefix("☐ ") || line.hasPrefix("☑ ") {
            return ListEntry(paragraph: paragraph, marker: "☐", markerLength: 2, list: nil, isEmpty: line.length == 2)
        }
        guard let list = (text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle)?.textLists.last,
              let match = listMarker?.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)) else { return nil }
        return ListEntry(paragraph: paragraph, marker: line.substring(with: match.range(at: 1)), markerLength: match.range.length,
                         list: list, isEmpty: match.range.length == line.length)
    }

    /// Return continues a list, and leaves it on an entry without text. In front of an entry it makes
    /// room for another one above.
    override func insertNewline(_ sender: Any?) {
        guard let storage = textStorage, let entry = Self.entry(in: storage, at: selectedRange().location) else { return super.insertNewline(sender) }
        let selection = selectedRange(), attributes = typingAttributes
        let start = entry.paragraph.location
        // Everything that can change, in one step that is undone in one.
        let end = max(endOfList(entry), NSMaxRange((string as NSString).paragraphRange(for: selection)))
        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: NSRange(location: start, length: end - start)))
        let number = number(of: entry)
        let caret: Int, renumbered: Int, next: Int
        let leaves = entry.isEmpty && selection.length == 0
        if leaves {
            // The line itself stays, also between two others.
            text.deleteCharacters(in: NSRange(location: 0, length: entry.markerLength))
            text.addAttribute(.paragraphStyle, value: NSParagraphStyle.default, range: NSRange(location: 0, length: entry.paragraph.length - entry.markerLength))
            (caret, renumbered, next) = (0, entry.paragraph.length - entry.markerLength, number)
        } else {
            let isInFront = selection.length == 0 && selection.location <= start + entry.markerLength
            // Older versions of macOS continue lists by themselves, so all of it is inserted here.
            let added = Self.lead(of: entry, number: isInFront ? number : number + 1)
            if isInFront {
                text.insert(NSAttributedString(string: added + "\n", attributes: storage.attributes(at: start, effectiveRange: nil)), at: 0)
                (caret, renumbered, next) = (added.utf16.count + 1 + entry.markerLength, added.utf16.count + 1, number + 1)
            } else {
                // The marker stays when it is selected as well.
                let first = max(selection.location - start, entry.markerLength)
                let split = NSRange(location: first, length: max(0, NSMaxRange(selection) - start - first))
                text.replaceCharacters(in: split, with: NSAttributedString(string: "\n" + added, attributes: attributes))
                caret = split.location + 1 + added.utf16.count
                renumbered = NSMaxRange((text.string as NSString).paragraphRange(for: NSRange(location: caret, length: 0)))
                next = number + 2
            }
        }
        if let list = entry.list { Self.renumber(list, in: text, from: renumbered, next: next) }
        insertFormatted(text, replacementRange: NSRange(location: start, length: end - start))
        setSelectedRange(NSRange(location: start + min(caret, text.length), length: 0))
        typingAttributes = attributes
        if leaves { typingAttributes[.paragraphStyle] = NSParagraphStyle.default }
    }

    /// Where the last entry of the same list ends. What is nested in it is a list of its own.
    private func endOfList(_ entry: ListEntry) -> Int {
        var end = NSMaxRange(entry.paragraph)
        guard let list = entry.list, let storage = textStorage else { return end }
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: end, length: storage.length - end)) { value, range, _ in
            if (value as? NSParagraphStyle)?.textLists.last === list { end = NSMaxRange(range) }
        }
        return end
    }

    /// The number an entry shows, or for letters and Roman numerals the one it stands for.
    private func number(of entry: ListEntry) -> Int {
        guard let list = entry.list, let storage = textStorage else { return 1 }
        if let shown = Int(entry.marker.filter(\.isNumber)) { return shown }
        var number = max(1, list.startingItemNumber), location = 0
        while location < entry.paragraph.location {
            let paragraph = (string as NSString).paragraphRange(for: NSRange(location: location, length: 0))
            if (storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.textLists.last === list { number += 1 }
            location = NSMaxRange(paragraph)
        }
        return number
    }

    /// What stands in front of an entry like this one, with another number.
    private static func lead(of entry: ListEntry, number: Int) -> String {
        guard let list = entry.list else { return "☐ " }
        guard list.isOrdered else { return "\t\(entry.marker)\t" }
        // `1.` stays with its point, whatever the list itself would write.
        let digits = (entry.marker as NSString).range(of: "[0-9]+", options: .regularExpression)
        let marker = digits.location == NSNotFound ? list.marker(forItemNumber: number) : (entry.marker as NSString).replacingCharacters(in: digits, with: "\(number)")
        return "\t\(marker)\t"
    }

    /// Lets the entries of a list from a place on count on from `next`.
    private static func renumber(_ list: NSTextList, in text: NSMutableAttributedString, from location: Int, next: Int) {
        guard list.isOrdered else { return }
        var location = location, next = next
        while location < text.length {
            var end = NSMaxRange((text.string as NSString).paragraphRange(for: NSRange(location: location, length: 0)))
            if let entry = entry(in: text, at: location), entry.list === list {
                let lead = lead(of: entry, number: next)
                text.replaceCharacters(in: NSRange(location: location, length: entry.markerLength), with: lead)
                end += lead.utf16.count - entry.markerLength
                next += 1
            }
            location = end
        }
    }

    @objc func insertTable() {
        let table = NSTextTable()
        table.numberOfColumns = 2
        table.collapsesBorders = true
        let content = NSMutableAttributedString()
        for row in 0..<3 {
            for column in 0..<2 {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setWidth(1, type: .absoluteValueType, for: .border)
                cell.setWidth(6, type: .absoluteValueType, for: .padding)
                cell.setBorderColor(.separatorColor)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [cell]
                content.append(NSAttributedString(string: "Cell\n", attributes: [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
            }
        }
        content.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        // A table begins on a line of its own. The text before it would become part of its first cell.
        let selection = selectedRange()
        if (string as NSString).paragraphRange(for: NSRange(location: selection.location, length: 0)).location < selection.location {
            content.insert(NSAttributedString(string: "\n", attributes: typingAttributes), at: 0)
        }
        insertFormatted(content, replacementRange: selection)
    }

    /// Replacing attributed content directly avoids AppKit's input-method insertion
    /// normalizing pasted font sizes to the current typing font.
    private func insertFormatted(_ replacement: NSAttributedString, replacementRange range: NSRange) {
        // The text view notes down how to undo this when it is asked. Doing so here as well took back
        // the change twice, and with it text that had nothing to do with it.
        guard let storage = textStorage,
              shouldChangeText(in: range, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        setSelectedRange(NSRange(location: range.location + replacement.length, length: 0))
        if replacement.length > 0 { typingAttributes = replacement.attributes(at: replacement.length - 1, effectiveRange: nil) }
        didChangeText()
    }

    private func transformSelection(paragraphs: Bool = false, _ transform: (NSMutableAttributedString) -> Void) {
        var range = selectedRange()
        if paragraphs { range = (string as NSString).paragraphRange(for: range) }
        guard range.length > 0, let storage = textStorage else { return }
        let updated = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        transform(updated)
        insertFormatted(updated, replacementRange: range)
        setSelectedRange(NSRange(location: range.location, length: updated.length))
    }

    /// Native insertion participates in undo and preserves unrelated attributes.
    func toggle(_ trait: RichTextDocument.Traits) {
        let range = selectedRange()
        if range.length == 0 {
            let text = FormattingTextView()
            text.textStorage?.setAttributedString(NSAttributedString(string: "x", attributes: typingAttributes))
            text.setSelectedRange(NSRange(location: 0, length: 1))
            text.toggle(trait)
            typingAttributes = text.textStorage?.attributes(at: 0, effectiveRange: nil) ?? typingAttributes
            return
        }
        let adding = !selectionHas(trait, in: range)
        transformSelection { storage in
            let full = NSRange(location: 0, length: storage.length)
            if trait == .bold || trait == .italic {
                storage.enumerateAttribute(.font, in: full) { value, span, _ in
                    let font = value as? NSFont ?? NSFont.systemFont(ofSize: 13)
                    var symbolic = font.fontDescriptor.symbolicTraits
                    let changed: NSFontDescriptor.SymbolicTraits = trait == .bold ? .bold : .italic
                    if adding { symbolic.formUnion(changed) } else { symbolic.subtract(changed) }
                    storage.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(symbolic), size: font.pointSize) ?? font, range: span)
                }
            } else {
                storage.addAttribute(.underlineStyle, value: adding ? 1 : 0, range: full)
            }
        }
    }

    private func selectionHas(_ trait: RichTextDocument.Traits, in range: NSRange) -> Bool {
        guard let storage = textStorage else { return false }
        var hasTrait = true
        storage.enumerateAttributes(in: range, options: []) { attributes, _, _ in
            switch trait {
            case .bold, .italic:
                guard let font = attributes[.font] as? NSFont else {
                    hasTrait = false
                    return
                }
                let symbolic = font.fontDescriptor.symbolicTraits
                if trait == .bold, !symbolic.contains(.bold) { hasTrait = false }
                if trait == .italic, !symbolic.contains(.italic) { hasTrait = false }
            case .underline:
                let underline = (attributes[.underlineStyle] as? NSNumber)?.intValue ?? 0
                if underline == 0 { hasTrait = false }
            default:
                break
            }
        }
        return hasTrait
    }
}
