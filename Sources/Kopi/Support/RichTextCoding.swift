import AppKit
import Foundation
import KopiCore

/// Conversion between the stored rich-text flavours and AppKit attributed strings, so
/// card previews, the large preview and the editor all show and save the same thing.
enum RichTextCoding {
    /// Rich text as stored in the database.
    static func document(fromRTF data: Data) -> RichTextDocument? {
        guard let attributed = attributedString(fromRTF: data) else { return nil }
        // The stored bytes are the most faithful form there is, so they are kept rather
        // than encoded again; see ``completed(_:)`` for the HTML an edit needs.
        var document = document(from: attributed, preservesEncodings: false)
        document.preservedRTF = data
        return document
    }

    private static func attributedString(fromRTF data: Data) -> NSAttributedString? {
        (try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil))
            .map(withListMarkers)
    }

    /// Writes the bullets and numbers of lists into the text, where they used to be.
    ///
    /// Newer versions of macOS leave them out when reading RTF and expect the text view to draw
    /// them, which only happens in a view of the newer text system. Without this, copied lists
    /// lost their markers in previews and in the editor. The markers are not doubled on the way
    /// out: macOS recognises them when it writes RTF or HTML.
    static func withListMarkers(_ attributed: NSAttributedString) -> NSAttributedString {
        let full = NSRange(location: 0, length: attributed.length)
        var insertions: [(location: Int, marker: String)] = []
        let string = attributed.string as NSString
        // Counted along the way. Asking the text for the number of every item took a second for a
        // list of a few thousand.
        var counts: [ObjectIdentifier: Int] = [:]
        attributed.enumerateAttribute(.paragraphStyle, in: full) { value, range, _ in
            guard let list = (value as? NSParagraphStyle)?.textLists.last else { return }
            var location = range.location
            while location < NSMaxRange(range) {
                let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
                if paragraph.location >= range.location {
                    let position = counts[ObjectIdentifier(list), default: 0]
                    counts[ObjectIdentifier(list)] = position + 1
                    if string.character(at: paragraph.location) != 0x09 {
                        insertions.append((paragraph.location, "\t\(list.marker(forItemNumber: max(1, list.startingItemNumber) + position))\t"))
                    }
                }
                location = max(NSMaxRange(paragraph), location + 1)
            }
        }
        guard !insertions.isEmpty else { return attributed }
        let result = NSMutableAttributedString(attributedString: attributed)
        for insertion in insertions.reversed() {
            result.insert(NSAttributedString(string: insertion.marker, attributes: attributed.attributes(at: insertion.location, effectiveRange: nil)),
                          at: insertion.location)
        }
        return result
    }

    /// HTML as stored in the database. HTML conversion belongs to the main thread.
    static func document(fromHTML html: String) -> RichTextDocument? {
        guard let data = html.data(using: .utf8) else { return nil }
        guard let attributed = try? NSAttributedString(
            data: data,
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue
            ],
            documentAttributes: nil
        ) else { return nil }
        var document = document(from: attributed, preservesEncodings: false)
        document.preservedRTF = rtf(of: attributed)
        document.preservedHTML = html
        return document
    }

    /// What the editor holds after a change. Text without any formatting stays a plain
    /// document, so editing a text card does not turn it into a rich one. HTML is left
    /// out: encoding it on every key press is what made typing in long texts slow.
    static func editedDocument(from attributed: NSAttributedString) -> RichTextDocument {
        guard hasFormatting(attributed) else { return RichTextDocument(plainText: attributed.string) }
        var document = document(from: attributed, preservesEncodings: false)
        document.preservedRTF = rtf(of: attributed)
        return document
    }

    /// Adds the HTML form to a document that only carries RTF, before it is stored.
    static func completed(_ document: RichTextDocument) -> RichTextDocument {
        guard document.preservedHTML == nil, let data = document.preservedRTF,
              let attributed = attributedString(fromRTF: data)
        else { return document }
        var completed = document
        completed.preservedHTML = html(of: attributed)
        return completed
    }

    /// Fills blanks in without touching the formatting around them. What is filled in looks like the
    /// blank did.
    static func document(_ document: RichTextDocument, replacing replacements: [SnippetTemplate.Replacement]) -> RichTextDocument {
        let text = NSMutableAttributedString(attributedString: attributedString(from: document))
        for replacement in replacements where NSMaxRange(replacement.range) <= text.length {
            text.replaceCharacters(in: replacement.range, with: replacement.text)
        }
        return Self.document(from: text)
    }

    /// Whether the text carries anything beyond the editor's own default appearance.
    static func hasFormatting(_ attributed: NSAttributedString) -> Bool {
        var isFormatted = false
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attributes, _, stop in
            isFormatted = attributes.contains { key, value in
                switch key {
                case .font:
                    guard let font = value as? NSFont else { return false }
                    let base = NSFont.systemFont(ofSize: NSFont.systemFontSize)
                    // AppKit swaps in another font for emoji and other scripts and keeps
                    // the one that was asked for beside it.
                    let chosen = attributes[NSAttributedString.Key("NSOriginalFont")] as? NSFont ?? font
                    return chosen.fontName != base.fontName || chosen.pointSize != base.pointSize
                case .foregroundColor:
                    return (value as? NSColor) != .labelColor
                case .paragraphStyle:
                    guard let style = value as? NSParagraphStyle else { return false }
                    return !style.textLists.isEmpty || !style.textBlocks.isEmpty
                        || style.headIndent != 0 || style.firstLineHeadIndent != 0
                        || (style.alignment != .natural && style.alignment != .left)
                case .underlineStyle, .strikethroughStyle, .baselineOffset, .superscript:
                    return (value as? NSNumber)?.doubleValue ?? 0 != 0
                case .link, .backgroundColor, .attachment:
                    return true
                default:
                    return false
                }
            }
            if isFormatted { stop.pointee = true }
        }
        return isFormatted
    }

    private static func rtf(of attributed: NSAttributedString) -> Data? {
        try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                             documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    private static func html(of attributed: NSAttributedString) -> String? {
        (try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.html]))
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { withListStarts($0, from: attributed) }
    }

    /// Adds the numbers lists begin with, which AppKit does not write.
    private static func withListStarts(_ html: String, from attributed: NSAttributedString) -> String {
        var lists: [NSTextList] = [], seen = Set<ObjectIdentifier>()
        attributed.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            for list in (value as? NSParagraphStyle)?.textLists ?? [] where seen.insert(ObjectIdentifier(list)).inserted { lists.append(list) }
        }
        guard lists.contains(where: { $0.startingItemNumber > 1 }) else { return html }
        let tags = html.ranges(of: /<(ol|ul)\b/)
        // They come in the same order, unless something interrupts a list.
        guard tags.count == lists.count else { return html }
        var result = html
        for (tag, list) in zip(tags, lists).reversed() where list.startingItemNumber > 1 && html[tag] == "<ol" {
            result.insert(contentsOf: " start=\"\(list.startingItemNumber)\"", at: tag.upperBound)
        }
        return result
    }

    /// Runs of text with the formatting the editor understands.
    static func document(from attributed: NSAttributedString, preservesEncodings: Bool = true) -> RichTextDocument {
        guard attributed.length > 0 else { return RichTextDocument(plainText: "") }
        let string = attributed.string as NSString
        var runs: [RichTextDocument.Run] = []
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attributes, range, _ in
            let text = string.substring(with: range)
            guard !text.isEmpty || runs.isEmpty else { return }
            var traits: RichTextDocument.Traits = []
            if let font = attributes[.font] as? NSFont {
                let symbolic = font.fontDescriptor.symbolicTraits
                if symbolic.contains(.bold) { traits.insert(.bold) }
                if symbolic.contains(.italic) { traits.insert(.italic) }
            }
            if let underline = attributes[.underlineStyle] as? NSNumber, underline.intValue != 0 {
                traits.insert(.underline)
            }
            let link = (attributes[.link] as? URL) ?? (attributes[.link] as? String).flatMap(URL.init(string:))
            runs.append(RichTextDocument.Run(text: text, traits: traits, linkURL: link))
        }
        var document = RichTextDocument(runs: runs)
        document.unformattedText = unformattedText(of: attributed)
        guard preservesEncodings else { return document }
        document.preservedRTF = rtf(of: attributed)
        document.preservedHTML = html(of: attributed)
        return document
    }

    /// The text with a tab between the cells of a table and a line for every row, which is what
    /// spreadsheets take, or `nil` when the text as it is says the same.
    private static func unformattedText(of attributed: NSAttributedString) -> String? {
        let string = attributed.string as NSString
        var hasCells = false
        attributed.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: attributed.length)) { value, _, stop in
            guard (value as? NSParagraphStyle)?.textBlocks.contains(where: { $0 is NSTextTableBlock }) == true else { return }
            hasCells = true
            stop.pointee = true
        }
        let picture = "\u{FFFC}"
        guard hasCells else { return string.contains(picture) ? string.replacingOccurrences(of: picture, with: "") : nil }

        var result = "", location = 0
        var last: NSTextTableBlock?
        while location < string.length {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            let cell = (attributed.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock
            let isSameRow = cell != nil && cell?.table === last?.table && cell?.startingRow == last?.startingRow
            if isSameRow, let cell, let last, cell.startingColumn != last.startingColumn {
                result += String(repeating: "\t", count: max(1, cell.startingColumn - last.startingColumn))
            } else if location > 0 {
                result += "\n"
            }
            // A cell that reaches down from the row above leaves its place empty.
            if !isSameRow, let cell { result += String(repeating: "\t", count: cell.startingColumn) }
            result += string.substring(with: paragraph).trimmingCharacters(in: .newlines).replacingOccurrences(of: picture, with: "")
            last = cell
            location = max(NSMaxRange(paragraph), location + 1)
        }
        return string.hasSuffix("\n") && last == nil ? result + "\n" : result
    }

    /// Attributed string the editor edits and the preview draws.
    static func attributedString(from document: RichTextDocument) -> NSAttributedString {
        if let data = document.preservedRTF, let attributed = attributedString(fromRTF: data) { return attributed }
        let result = NSMutableAttributedString()
        for run in document.runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(traits: run.traits),
                .foregroundColor: NSColor.labelColor
            ]
            if run.traits.contains(.underline) {
                attributes[.underlineStyle] = NSNumber(value: NSUnderlineStyle.single.rawValue)
            }
            if let url = run.linkURL {
                attributes[.link] = url
                attributes[.foregroundColor] = NSColor.linkColor
            }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
    }

    /// Adapt ordinary document black to the system appearance, keeping explicit
    /// colored backgrounds and their contrasting foregrounds intact.
    ///
    /// - Parameter dropsPageBackground: Browsers copy the white, or black, of the page along with
    ///   the text, which then stood on its card in a white box. Where the text is only shown
    ///   that is left out, and its colours are made to be read on a card. The copy itself keeps
    ///   both, and so does the editor, which saves what it holds.
    static func displayString(from document: RichTextDocument, dropsPageBackground: Bool = false) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: attributedString(from: document))
        var legibleColors: [NSColor: NSColor] = [:]
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, span, _ in
            let foreground = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.deviceRGB)
            let style = attributes[.paragraphStyle] as? NSParagraphStyle
            var background = attributes[.backgroundColor] as? NSColor
            guard style?.textBlocks.contains(where: { $0.backgroundColor != nil }) != true else { return }
            if dropsPageBackground, let color = background, isPageColor(color) {
                text.removeAttribute(.backgroundColor, range: span)
                background = nil
            }
            // On a marker or in a shaded cell a colour stands on what it was chosen for.
            guard background == nil else { return }
            guard let foreground else {
                text.addAttribute(.foregroundColor, value: NSColor.labelColor, range: span)
                return
            }
            let parts = [foreground.redComponent, foreground.greenComponent, foreground.blueComponent]
            if parts.allSatisfy({ $0 < 0.1 }) {
                text.addAttribute(.foregroundColor, value: NSColor.labelColor, range: span)
            } else if dropsPageBackground {
                // The page was maybe dark and the card is light, or the other way round. Black, white
                // and greys follow the card, and other colours are moved until they can be read.
                let isGrey = (parts.max() ?? 0) - (parts.min() ?? 0) < 0.2
                let color: NSColor
                if isGrey {
                    color = (0.12...0.75).contains(luminance(foreground)) ? .secondaryLabelColor : .labelColor
                } else {
                    color = legibleColors[foreground] ?? legible(foreground)
                    legibleColors[foreground] = color
                }
                text.addAttribute(.foregroundColor, value: color, range: span)
            }
        }
        return text
    }

    /// The colour itself where it stands out from a card, and otherwise the nearest one that does:
    /// darker on a light card and lighter on a dark one.
    static func legible(_ color: NSColor) -> NSColor {
        guard let color = color.usingColorSpace(.deviceRGB) else { return color }
        func adapted(to surface: CGFloat, towards target: NSColor) -> NSColor {
            for step in 0...9 {
                let candidate = step == 0 ? color : color.blended(withFraction: CGFloat(step) / 10, of: target) ?? target
                let bright = luminance(candidate)
                if (max(bright, surface) + 0.05) / (min(bright, surface) + 0.05) >= 3.5 { return candidate }
            }
            return target
        }
        let onLight = adapted(to: 1, towards: NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1))
        // The lightest a dark card gets, under the pointer.
        let onDark = adapted(to: 0.032, towards: NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1))
        return onLight == onDark ? color : NSColor(name: nil) { $0.isDark ? onDark : onLight }
    }

    /// White, black and the greys next to them, as pages use them. A marker pen is colourful.
    private static func isPageColor(_ color: NSColor) -> Bool {
        guard let color = color.usingColorSpace(.deviceRGB) else { return false }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent]
        guard color.alphaComponent > 0.01, let low = parts.min(), let high = parts.max() else { return true }
        return high - low < 0.09 && (low > 0.9 || high < 0.2)
    }

    /// How bright a colour looks, from 0 to 1.
    private static func luminance(_ color: NSColor) -> CGFloat {
        func linear(_ part: CGFloat) -> CGFloat { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    /// Bold and italic are applied to the system font, so edited text keeps the
    /// metrics of the rest of the interface.
    static func font(traits: RichTextDocument.Traits, size: CGFloat = NSFont.systemFontSize) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        guard !traits.isEmpty else { return base }
        var symbolic: NSFontDescriptor.SymbolicTraits = []
        if traits.contains(.bold) { symbolic.insert(.bold) }
        if traits.contains(.italic) { symbolic.insert(.italic) }
        let descriptor = base.fontDescriptor.withSymbolicTraits(symbolic)
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}
