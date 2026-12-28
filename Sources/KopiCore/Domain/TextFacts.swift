import Foundation

/// How long a text is, for whoever has to fit it somewhere.
public struct TextFacts: Sendable, Hashable {
    public let lineCount: Int
    public let wordCount: Int
    public let characterCount: Int

    public init(_ text: String) {
        characterCount = text.count
        // A line break at the very end does not begin another line.
        let breaks = text.count(where: \.isNewline)
        lineCount = text.isEmpty ? 0 : breaks + (text.last?.isNewline == true ? 0 : 1)
        var words = 0
        // Not split at spaces, which Chinese, Japanese and Thai do not put between words.
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        wordCount = words
    }

    public func description(locale: Locale = .current) -> String {
        func count(_ number: Int, _ one: String, _ many: String) -> String { "\(number.formatted(.number.locale(locale))) \(number == 1 ? one : many)" }
        var parts = [count(wordCount, "word", "words"), count(characterCount, "character", "characters")]
        if lineCount > 1 { parts.insert(count(lineCount, "line", "lines"), at: 0) }
        return parts.joined(separator: " · ")
    }
}
