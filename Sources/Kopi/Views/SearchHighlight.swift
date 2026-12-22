import SwiftUI

/// Marks what a search matched in the text of a card.
enum SearchHighlight {
    /// `text` with every match of `query` marked, or `nil` when there is nothing to mark.
    /// Matching ignores case and accents, as the search itself does.
    static func marked(_ text: String, query: String) -> AttributedString? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var result = AttributedString(text)
        var start = text.startIndex
        var found = false
        while start < text.endIndex,
              let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex),
              !match.isEmpty {
            if let range = Range(match, in: result) {
                result[range].backgroundColor = KopiTheme.accent.opacity(0.28)
                found = true
            }
            start = match.upperBound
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
