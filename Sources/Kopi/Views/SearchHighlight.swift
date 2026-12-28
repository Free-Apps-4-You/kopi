import SwiftUI
import KopiCore

/// Marks what a search matched in the text of a card.
enum SearchHighlight {
    /// `text` with every match of each word of `query` marked, or `nil` when there is nothing to
    /// mark. Matching ignores case and accents, as the search itself does.
    static func marked(_ text: String, query: String) -> AttributedString? {
        guard !query.isEmpty else { return nil }
        var result = AttributedString(text)
        var found = false
        // Typographic quotes and dashes count as the plain ones, which are just as long.
        let searched = ClipboardSearchText.withPlainPunctuation(text) as NSString
        for term in SearchSyntax.terms(in: query).map(ClipboardSearchText.withPlainPunctuation) {
            var start = 0
            while start < searched.length {
                let match = searched.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: start, length: searched.length - start))
                guard match.length > 0 else { break }
                if let range = Range(match, in: result) {
                    result[range].backgroundColor = KopiTheme.accent.opacity(0.28)
                    found = true
                }
                start = NSMaxRange(match)
            }
        }
        return found ? result : nil
    }
}

extension Text {
    /// Text with the matches of a search marked in it.
    init(_ text: String, matching query: String) {
        if let marked = SearchHighlight.marked(text, query: query) { self.init(marked) } else { self.init(text) }
    }
}
