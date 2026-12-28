import AppKit
import KopiCore

/// A focused item uses its natural content size, bounded by the panel and readable limits.
@MainActor
enum FocusPreviewSizing {
    /// Everything around the content: the padding, the close bar, the divider, the actions and
    /// the spacing between them, with a little room for rounding.
    static let chromeHeight: CGFloat = {
        let closeBar: CGFloat = 20, divider: CGFloat = 1, actions: CGFloat = 28, spacing: CGFloat = 30, rounding: CGFloat = 4
        return KopiTheme.overlayPadding * 2 + closeBar + divider + actions + spacing + rounding
    }()

    /// Text beyond this length always fills the largest preview, so measuring more of it
    /// only costs time.
    private static let measuredLength = 6000

    /// Code is drawn in a wider, monospaced font, and measuring it as prose cut off its
    /// last lines.
    static func text(_ text: String, isCode: Bool = false, available: CGSize) -> CGSize {
        let text = String(text.prefix(measuredLength))
        let maxWidth = max(180, min(620, available.width - 96))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        let attributes: [NSAttributedString.Key: Any] = [
            .font: isCode ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 13),
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text.isEmpty ? " " : text, attributes: attributes)
        let width = min(maxWidth, max(280, ceil(attributed.size().width) + 32))
        let bounds = attributed.boundingRect(with: CGSize(width: width - 32, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let maxHeight = max(96, min(430, available.height - 96))
        return CGSize(width: width, height: min(maxHeight, max(122, ceil(bounds.height) + chromeHeight)))
    }

    static func richText(_ document: RichTextDocument, available: CGSize) -> CGSize {
        let width = max(180, min(620, available.width - 96))
        let attributed = RichTextCoding.attributedString(from: document)
        let measured = NSRange(location: 0, length: min(attributed.length, measuredLength))
        let storage = NSTextStorage(attributedString: attributed.attributedSubstring(from: measured))
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: CGSize(width: width - 40, height: .greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        // The text view keeps four points free above and below the text.
        let height = ceil(layout.usedRect(for: container).height) + 8 + chromeHeight
        return CGSize(width: width, height: min(max(122, height), max(122, min(430, available.height - 96))))
    }

    /// A swatch and its three notations.
    static func color(available: CGSize) -> CGSize {
        let content: CGFloat = 64 + 3 * (12 + 22)
        return CGSize(width: min(360, max(180, available.width - 48)), height: min(content + chromeHeight, max(122, available.height - 48)))
    }

    static func image(_ pixels: CGSize, available: CGSize) -> CGSize {
        let maxWidth = max(180, min(720, available.width - 96))
        let maxHeight = max(140, min(460, available.height - 96))
        guard pixels.width > 0, pixels.height > 0 else { return CGSize(width: min(320, maxWidth), height: min(220, maxHeight)) }
        let scale = min(1, max(32, maxWidth - 32) / pixels.width, max(32, maxHeight - chromeHeight) / pixels.height)
        return CGSize(width: min(maxWidth, max(220, ceil(pixels.width * scale) + 32)),
                      height: min(maxHeight, ceil(pixels.height * scale) + chromeHeight))
    }
}
