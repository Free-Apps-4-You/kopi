import AppKit
import Foundation
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Review findings in transforms, colors and links")
struct ReviewTransformTests {
    @Test("Letters and names are written the way programs want them", arguments: [
        (TextTransform.camelCase, "Some words-here\nHTTPServer name", "someWordsHere\nhttpServerName"), (.snakeCase, "someWords Here it's", "some_words_here_its"), (.kebabCase, "Über uns: Teil 2", "über-uns-teil-2"),
        (.capitalized, "NASA launches the iPhone, don't stop", "NASA Launches The iPhone, Don't Stop"), (.capitalized, "HELLO WORLD", "Hello World"), (.uppercase, "straße", "STRASSE"),
        (.reversedLines, "a\nb\nc\n", "c\nb\na"), (.withoutEmptyLines, "a\n\n  \nb", "a\nb"), (.uniqueLines, "a\n\nb\n\na\nb\n\nc", "a\n\nb\n\nc"), (.uniqueLines, "\n\na\na", "\n\na"),
        (.compactJSON, "\u{FEFF}{ \"a b\" : [1, 2 , ],\n \"c\\\"\": \" x \" }", "{\"a b\":[1,2],\"c\\\"\":\" x \"}"), (.formattedJSON, "[1,2,]", "[\n  1,\n  2\n]"),
        (.linksOnly, "See https://a.b/c, www.example.com and mail ada@example.com or https://a.b/c.", "https://a.b/c\nwww.example.com"), (.emailAddressesOnly, "Ada <ada@example.com>, bob@example.com; ada@example.com", "ada@example.com\nbob@example.com"),
        (.base64Decoded, "data:text/plain;base64,SGVsbG8=", "Hello"), (.withoutTracking, "https://a.b/?utm_source=x&amp;a=1&amp;utm_medium=y&amp;b=2", "https://a.b/?a=1&amp;b=2"),
        (.withoutTracking, "https://a.b/?utm_a=1,https://c.d/?utm_b=2&x=1", "https://a.b/,https://c.d/?x=1"),
        (.commaSeparated, "a,\"x\r\ny\"\r\n1,2", "a,\"x\r\ny\"\n1,2"), (.markdownTable, "a,\"x\r\ny\"\r\n1,2", "| a | x y |\n| --- | --- |\n| 1 | 2 |"), (.commaSeparated, "\"a\", \"b, c\" ,d\n1,2,3", "a,\"b, c\",d\n1,2,3"),
        (.markdownTable, "\"Hamlet\" (play),1600\nLear,1606", "| \"Hamlet\" (play) | 1600 |\n| --- | --- |\n| Lear | 1606 |"), (.markdownTable, "\"open,b\n1,2", "| \"open | b |\n| --- | --- |\n| 1 | 2 |")
    ])
    func transforms(transform: TextTransform, source: String, expected: String) throws {
        #expect(try transform.apply(to: source) == expected)
    }

    @Test("Every transform is in one menu, and says what is missing when it does not fit")
    func groups() {
        let grouped = TextTransform.Group.allCases.flatMap(\.transforms)
        #expect(grouped.count == TextTransform.allCases.count && Set(grouped) == Set(TextTransform.allCases))
        #expect(throws: TextTransformError.noLinks) { try TextTransform.linksOnly.apply(to: "nothing here") }
        #expect(throws: TextTransformError.noEmailAddresses) { try TextTransform.emailAddressesOnly.apply(to: "https://example.com") }
        #expect(throws: TextTransformError.notJSON) { try TextTransform.compactJSON.apply(to: "{'a': 1}") }
        #expect(CardSeparator.allCases.map(\.text) == ["\n", "\n\n", " ", ", ", "\t"])
    }

    @Test("Colors in the notations of today", arguments: [
        ("#fff;", "#FFFFFF"), ("#333", "#333333"), ("rgb(255 0 0)", "#FF0000"), ("rgb(255 0 0 / 50%)", "#FF000080"), ("rgba(255,0,0,50%)", "#FF000080"), ("rgb(100%, 0%, 0%)", "#FF0000"),
        ("hsl(120, 100%, 50%)", "#00FF00"), ("hsla(210deg 50% 40% / .3)", "#3366994D"), ("HSL(0.5turn 100% 50%)", "#00FFFF"), ("oklch(0.623 0.214 259.815)", "#2B7FFF"), ("oklch(100% 0 0)", "#FFFFFF")
    ])
    func colors(text: String, hex: String) {
        #expect(ClipboardColor.parse(text)?.hexString == hex)
    }

    @Test("Numbers of issues, tags and broken values are not colors", arguments: ["#123", "#4821", "#cafe", "#dad", "#１２３", "rgb(1 2,3)", "rgb(1,2)", "rgb(1,2,3,4,5)", "hsl(1px, 2%, 3%)", "hsl(0, 120%, 0%)", "rgb(1/2/3)", "color(red)", "rgb()", "()"])
    func noColors(text: String) {
        #expect(ClipboardColor.parse(text) == nil)
    }

    @Test("A color is written in three ways", arguments: [("#336699", "hsl(210, 50%, 40%)"), ("#FF000080", "hsla(0, 100%, 50%, 0.502)"), ("#808080", "hsl(0, 0%, 50%)"), ("#FF0080", "hsl(330, 100%, 50%)")])
    func hsl(hex: String, expected: String) throws {
        let color = try #require(ClipboardColor.parse(hex))
        #expect(color.hslString == expected)
    }

    @Test("An address to write to, a server at home and a time of day", arguments: [
        ("ada@example.com", "mailto:ada@example.com"), ("127.0.0.1", "http://127.0.0.1"), ("nas.local/files", "http://nas.local/files"), ("[::1]:3000", "http://[::1]:3000"), ("172.40.1.1", "https://172.40.1.1"),
        ("10.example.com", "https://10.example.com"), ("//cdn.example.com/x", "https://cdn.example.com/x"), ("ada@example.com/x", "https://ada@example.com/x"), ("12:30", nil)
    ] as [(String, String?)])
    func links(typed: String, expected: String?) {
        #expect(LinkInput.normalizedURL(from: typed)?.absoluteString == expected)
    }

    @Test("Blanks in other scripts are asked for, and a suggestion may come later")
    func blanks() {
        #expect(SnippetTemplate("Hallo {{नाम}}, {{สวัสดี}}")?.fields.map(\.name) == ["नाम", "สวัสดี"])
        let template = SnippetTemplate("{{city}} or {{city:Berlin}}, {{city:Rome}} on {{day}}")
        #expect(template?.fields.map(\.suggestion) == ["Berlin", ""])
        #expect(template?.filled() == "Berlin or Berlin, Berlin on ")
    }

    @Test("Typographic quotes and dashes are found with those of a keyboard, and marked")
    func quotes() async throws {
        let workspace = try TempWorkspace()
        let id = try await workspace.store.insert(textInsertion("She said “it’s 5–7 o’clock”")).itemID
        for query in ["it's", "it’s", "5-7", "\"said it's\"", "“it’s 5–7”", "o'clock"] {
            let found = try await workspace.store.page(HistoryQuery(text: query)).itemIDs
            #expect(found == (query == "\"said it's\"" ? [] : [id]), "\(query)")
        }
        #expect(SearchSyntax("app:„Google Chrome“ x").applications == ["Google Chrome"])
        let marked = try #require(SearchHighlight.marked("Ein “it’s” 😀 it's", query: "it's"))
        #expect(marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) } == ["it’s", "it's"])
    }

    @Test("The queue is put in another order")
    func queue() {
        var queue = PasteQueue()
        let cards = (0..<4).map { _ in ClipboardItemID() }
        queue.append(cards)
        queue.move(queue.entries[3].id, by: -2)
        #expect(queue.entries.map(\.itemID) == [cards[0], cards[3], cards[1], cards[2]])
        queue.move(queue.entries[0].id, by: 99)
        queue.move(queue.entries[0].id, by: -1)
        queue.move(UUID(), by: 1)
        #expect(queue.entries.map(\.itemID) == [cards[3], cards[1], cards[2], cards[0]])
        queue.reverse()
        #expect(queue.entries.map(\.itemID) == [cards[0], cards[2], cards[1], cards[3]])
    }

    @Test("A QR code says what it was made of, and a long text has none")
    func codes() throws {
        let text = "https://example.com/ü?a=1&b=日本"
        let image = try #require(QRCode.image(for: text, minimumSide: 300))
        #expect(image.width == image.height && image.width >= 300)
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        #expect(detector.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString } == [text])
        #expect(QRCode.image(for: "") == nil && !QRCode.canShow(String(repeating: "x", count: QRCode.maximumByteCount + 1)))
        #expect(QRCode.image(for: String(repeating: "x", count: QRCode.maximumByteCount)) != nil)
    }

    @Test("How long a text is", arguments: [
        ("One two", "2 words · 7 characters"), ("a", "1 word · 1 character"), ("one\ntwo three\n", "2 lines · 3 words · 14 characters"), ("", "0 words · 0 characters"), ("👩‍🚀\r\n", "0 words · 2 characters")
    ])
    func facts(text: String, expected: String) {
        #expect(TextFacts(text).description(locale: Locale(identifier: "en_US")) == expected)
        #expect(TextFacts("今日は良い天気です").wordCount > 2)
    }
}

@Suite("Review findings in the colors of copied text")
@MainActor
struct ReviewTextColorFeatureUITests {
    private func contrast(_ html: String, isDark: Bool) throws -> [Double] {
        let document = try #require(RichTextCoding.document(fromHTML: html))
        let text = RichTextCoding.displayString(from: document, dropsPageBackground: true)
        func luminance(_ color: NSColor, over base: [CGFloat]?) -> (Double, [CGFloat]) {
            let color = color.usingColorSpace(.sRGB)!
            let parts = zip([color.redComponent, color.greenComponent, color.blueComponent], base ?? [0, 0, 0]).map { $0 * color.alphaComponent + $1 * (1 - color.alphaComponent) }
            let linear = parts.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return (0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2], parts)
        }
        var results: [Double] = []
        NSAppearance(named: isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let card = luminance(NSColor(KopiTheme.cardSurface), over: nil)
            text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard text.attribute(.backgroundColor, at: range.location, effectiveRange: nil) == nil else { return }
                let color = luminance(value as? NSColor ?? .black, over: card.1)
                results.append((max(color.0, card.0) + 0.05) / (min(color.0, card.0) + 0.05))
            }
        }
        return results
    }

    @Test("Text copied from a dark page can be read on a light card, and the other way round", arguments: [
        "<span style=\"color: rgb(236, 236, 236); background-color: transparent\">white without a background</span>", "<span style=\"color: rgb(51, 51, 51)\">nearly black</span>",
        "<div style=\"color: #cccccc;background-color: #1f1f1f\"><span style=\"color: #569cd6\">let</span> <span style=\"color: #9cdcfe\">name</span> <span style=\"color: #ce9178\">\"Kopi\"</span> <span style=\"color: #6a9955\">// note</span></div>",
        "<div style=\"color: #3b3b3b;background-color: #ffffff\"><span style=\"color: #0000ff\">let</span> <span style=\"color: #001080\">name</span> <span style=\"color: #a31515\">\"Kopi\"</span></div>",
        "<span style=\"color: rgb(255,235,59)\">yellow</span><span style=\"color: rgb(0,0,139)\">navy</span><span style=\"color: rgb(255,0,0)\">red</span>"
    ])
    func legible(html: String) throws {
        for isDark in [false, true] { for value in try contrast(html, isDark: isDark) { #expect(value > 3, "\(isDark ? "dark" : "light") \(html.prefix(60))") } }
    }

    @Test("Colors that can be read stay as they are, and so does everything the editor holds")
    func untouched() throws {
        let html = "<span style=\"color: rgb(0,0,139); background-color: white\">navy</span><span style=\"color: rgb(255,255,0)\">yellow</span>"
        let document = try #require(RichTextCoding.document(fromHTML: html))
        func color(_ text: NSAttributedString, at index: Int, isDark: Bool = false) -> NSColor? {
            var result: NSColor?
            NSAppearance(named: isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { result = (text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB) }
            return result
        }
        let shown = RichTextCoding.displayString(from: document, dropsPageBackground: true), edited = RichTextCoding.displayString(from: document)
        #expect(try #require(color(shown, at: 0)).blueComponent > 0.5 && color(shown, at: 0)?.redComponent == color(edited, at: 0)?.redComponent)
        #expect(try #require(color(edited, at: 5)).redComponent > 0.95 && #require(color(shown, at: 5)).redComponent < 0.8 && #require(color(shown, at: 5, isDark: true)).redComponent > 0.95)
    }
}

@Suite("Review findings in lists and tables")
@MainActor
struct ReviewRichStructureFeatureUITests {
    @Test("A numbered list keeps the number it starts with, on the card and after an edit")
    func listStart() throws {
        let document = try #require(RichTextCoding.document(fromHTML: "<ol start=\"3\"><li>Three<ul><li>x</li></ul></li><li>Four</li></ol><p>mid</p><ol><li>one</li></ol><ol type=\"I\" start=\"4\"><li>IV</li></ol>"))
        let shown = RichTextCoding.attributedString(from: document)
        #expect(shown.string == "\t3\tThree\n\t◦\tx\n\t4\tFour\nmid\n\t1\tone\n\tIV\tIV\n")
        let edited = RichTextCoding.completed(RichTextCoding.editedDocument(from: shown))
        #expect(RichTextCoding.attributedString(from: edited).string == shown.string)
        #expect(edited.preservedHTML?.contains("start=\"3\"") == true)
    }

    @Test("A long list is numbered in no time")
    func longList() throws {
        let document = try #require(RichTextCoding.document(fromHTML: "<ol>" + (0..<4_000).map { "<li>Item \($0)</li>" }.joined() + "</ol>"))
        let clock = ContinuousClock()
        var shown = NSAttributedString()
        let time = clock.measure { shown = RichTextCoding.attributedString(from: document) }
        #expect(shown.string.hasSuffix("\t4000\tItem 3999\n") && time < .milliseconds(400), "took \(time)")
    }

    @Test("A table has its columns where formatting is not possible", arguments: [
        ("<table><tr><th>Name</th><th>Price</th></tr><tr><td>Apples</td><td>1.50</td></tr></table>", "Name\tPrice\nApples\t1.50"),
        ("<p>Before</p><table><tr><td>1</td><td></td><td>3</td></tr></table><p>after</p>", "Before\n1\t\t3\nafter\n"),
        ("<table><tr><td rowspan=\"2\">a</td><td>b</td></tr><tr><td>c</td></tr></table>", "a\tb\n\tc"),
        ("<table><tr><td colspan=\"2\">wide</td><td>z</td></tr><tr><td>1</td><td>2</td><td>3</td></tr></table>", "wide\t\tz\n1\t2\t3"),
        ("<p>no <b>table</b></p>", "no table\n")
    ])
    func tables(html: String, expected: String) throws {
        let document = try #require(RichTextCoding.document(fromHTML: html))
        #expect(document.plainText == expected)
        #expect(RichTextCoding.editedDocument(from: RichTextCoding.attributedString(from: document)).plainText == expected)
    }

    @Test("Markdown with a table is copied with its columns, and a table that was edited becomes CSV")
    func copies() async throws {
        let fixture = try await AppFixture()
        let id = try await fixture.capture.workspace.store.insert(textInsertion("| a | b |\n| --- | --- |\n| 1 | 2 |")).itemID
        await fixture.panel.copyRenderedMarkdown(id)
        let copied = fixture.capture.pasteboard.items.first?.string(for: "public.utf8-plain-text")
        #expect(copied == "a\tb\n1\t2")
        #expect(try TextTransform.commaSeparated.apply(to: copied ?? "") == "a,b\n1,2")
    }
}
