import Foundation
import Testing

@testable import KopiCore

@Suite("Texts that must not bring Kopi down")
struct ReviewCrashTests {
    /// Every one of these ended the application as soon as its card was drawn.
    @Test("A word, a colon and a capital letter", arguments: [
        "Name: John Smith", "Note: The meeting moved", "Betreff: Rechnung", "To: Anna", "TODO: Fix this", "x: Int", "name: String", "_: Any", ": Int", "a:B"
    ])
    func labelled(text: String) async {
        _ = CodeDetector().detect(text)
        _ = await CodeHighlightService().highlight(text: ClipboardSearchText.excerpt(from: text))
    }

    @Test("Any mixture of the characters code is made of")
    func mixtures() async {
        var random = SeededRandom(seed: 7)
        let pieces = ["a", "B", "_", ":", " ", "\n", "\t", "<", ">", "/", "\"", "'", "`", "{", "}", "(", ")", "[", "]", "$", "@", "#", "-", "=", "\\", "0", "é", "😀", "let", "def", "//", "/*", "*/", "\r\n", "=>", "::", "\0", "{{", "}}"]
        for _ in 0..<4_000 {
            let text = (0..<Int.random(in: 1...14, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            _ = CodeDetector().detect(text)
            for language in CodeLanguage.allCases { _ = CodeTokenizer.highlight(text, language: language) }
            _ = MarkdownDocument.html(from: text)
            _ = PlainTextExtraction.plainText(fromHTML: text)
            _ = PlainTextExtraction.plainText(fromRTF: Data(("{\\rtf1 " + text).utf8))
            _ = SearchSyntax(text)
            _ = SnippetTemplate(text)?.filled()
            _ = ClipboardColor.parse(text)
            _ = CaptureRules(skipsCardNumbers: true, ignoredTexts: [text]).excludes(text)
            for transform in TextTransform.allCases { _ = try? transform.apply(to: text) }
        }
    }
}

/// The same numbers in every run, so a failure can be repeated.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
