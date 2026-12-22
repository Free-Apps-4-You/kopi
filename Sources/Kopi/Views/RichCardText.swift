import AppKit
import SwiftUI
import KopiCore

/// The part of a formatted text that fits on a card, prepared away from the main thread.
///
/// The attributed string is never changed after it was made, which is what makes sharing
/// it safe.
final class RichCardText: @unchecked Sendable {
    /// More than a card can show at any width the panel has.
    private static let characterLimit = 1200

    let attributed: NSAttributedString

    init?(_ document: RichTextDocument) {
        let full = RichTextCoding.displayString(from: document, dropsPageBackground: true)
        guard full.length > 0 else { return nil }
        guard full.length > Self.characterLimit else {
            attributed = full
            return
        }
        // Never between the two halves of an emoji.
        let end = (full.string as NSString).rangeOfComposedCharacterSequence(at: Self.characterLimit).location
        attributed = full.attributedSubstring(from: NSRange(location: 0, length: end))
    }
}

/// Draws formatted text on a card, with its tables, lists and paragraph styles.
///
/// It is a drawing rather than a text view. A text view per card was the most expensive
/// thing in the grid, and being a native view it cannot follow a card that tilts.
struct RichCardTextView: View {
    let text: RichCardText
    @Environment(\.colorScheme) private var colorScheme

    /// The margins of the text view that shows the same text in a preview.
    private static let inset = CGSize(width: 4, height: 4)

    var body: some View {
        Canvas { context, size in
            let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
            context.withCGContext { cg in
                appearance?.performAsCurrentDrawingAppearance { Self.draw(text.attributed, in: cg, size: size) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement()
        .accessibilityLabel(text.attributed.string)
    }

    private static func draw(_ text: NSAttributedString, in cg: CGContext, size: CGSize) {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: max(1, size.width - inset.width * 2), height: size.height))
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(for: container)
        let origin = CGPoint(x: inset.width, y: inset.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
        NSGraphicsContext.restoreGraphicsState()
    }
}
