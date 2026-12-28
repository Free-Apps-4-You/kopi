import AppKit
import Testing
@testable import Kopi

@Suite("Focused preview sizing")
@MainActor
struct FocusPreviewSizingTests {
    let available = CGSize(width: 924, height: 604)

    @Test func shortTextUsesACompactSurface() {
        let size = FocusPreviewSizing.text("A short copied item", available: available)
        #expect(size.width <= 360)
        #expect(size.height <= 132)
        #expect(size.height < available.height / 3)
    }

    @Test func codeIsMeasuredInTheFontItIsDrawnIn() {
        let line = "const idea = { title: \"Make something useful\", worthKeeping: true };"
        let prose = FocusPreviewSizing.text(line, available: available)
        let code = FocusPreviewSizing.text(line, isCode: true, available: available)
        #expect(code.width > prose.width)
        #expect(FocusPreviewSizing.text(line + "\n" + line, isCode: true, available: available).height > code.height)
    }

    @Test func longTextIsBoundedAndMultilineContentGetsMoreRoom() {
        let short = FocusPreviewSizing.text("One line", available: available)
        let multiline = FocusPreviewSizing.text(Array(repeating: "Line of content", count: 8).joined(separator: "\n"), available: available)
        let long = FocusPreviewSizing.text(String(repeating: "Long text with content\n", count: 1000), available: available)
        #expect(multiline.height > short.height)
        #expect(long.width <= 620)
        #expect(long.height <= 430)
        #expect(long.height < available.height - 80)
    }

    @Test(arguments: [CGSize(width: 3000, height: 1000), CGSize(width: 1000, height: 3000), CGSize(width: 120, height: 80)])
    func imagesFitWithoutFillingTheWholePanel(pixels: CGSize) {
        let size = FocusPreviewSizing.image(pixels, available: available)
        #expect(size.width <= 720)
        #expect(size.height <= 460)
        #expect(size.width < available.width - 80)
        #expect(size.height < available.height - 80)
        #expect(size.width >= 220)
    }

    @Test func smallDisplaysAndInvalidImageSizesStayBounded() {
        let small = CGSize(width: 640, height: 460)
        let text = FocusPreviewSizing.text(String(repeating: "Notes ", count: 500), available: small)
        let image = FocusPreviewSizing.image(.zero, available: small)
        #expect(text.width <= small.width - 96)
        #expect(text.height <= small.height - 96)
        #expect(image.width <= small.width - 96)
        #expect(image.height <= small.height - 96)
    }

    @Test("Formatted text and the notations of a color have the room they take")
    func nothingIsCutOff() throws {
        let document = try #require(RichTextCoding.document(fromHTML: "<p style=\"font-size: 13px; margin: 0\">One line</p>"))
        let line = FocusPreviewSizing.richText(document, available: available)
        // The insets of the text view, a line and everything around them.
        #expect(line.height >= FocusPreviewSizing.chromeHeight + 8 + 15)
        #expect(FocusPreviewSizing.color(available: available).height >= FocusPreviewSizing.chromeHeight + 64 + 3 * 34)
        #expect(FocusPreviewSizing.color(available: CGSize(width: 300, height: 200)).height <= 152)
    }
}
