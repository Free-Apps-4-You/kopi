import Foundation

/// Builds the text Kopi searches and the patterns it searches with.
///
/// Folded text (lowercased, without accents, in one Unicode composition) is what is
/// stored and matched, so the FTS5 trigram index and the fallback scan agree for every
/// script, not just ASCII, and "resume" finds "Résumé" however its accents are encoded.
public enum ClipboardSearchText {
    /// Longest searchable text stored per item, so a pathological clip cannot
    /// bloat the index.
    public static let indexedCharacterLimit = 32_768
    /// Length of the excerpt shown on a card.
    public static let excerptCharacterLimit = 240
    /// Below this many characters the trigram index cannot answer a substring
    /// search, and the store scans instead.
    public static let fullTextIndexMinimumLength = 3

    public static func folded(_ text: String) -> String {
        let lowered = text.lowercased()
        // Plain ASCII is the common case and has nothing to compose or strip.
        guard !lowered.utf8.allSatisfy({ $0 < 0x80 }) else { return lowered }
        var scalars = String.UnicodeScalarView()
        // Only the general combining accents are dropped. Marks that change the letter
        // itself, such as Japanese voicing or Indic vowel signs, are kept. Letters that are only
        // printed differently, as in a ligature, become the ordinary ones.
        for scalar in lowered.decomposedStringWithCompatibilityMapping.unicodeScalars
        where !(0x300...0x36F).contains(scalar.value) && !invisible.contains(scalar.value) {
            // The Greek sigma has another form at the end of a word, and capitals have not.
            scalars.append(scalar.value == 0x3C2 ? "\u{3C3}" : plainPunctuation(scalar))
        }
        return String(scalars).precomposedStringWithCanonicalMapping
    }

    /// Text with the quotes and dashes a keyboard has in place of those a typesetter uses, so
    /// that `it's` finds “it’s”. Every character keeps its place.
    public static func withPlainPunctuation(_ text: String) -> String {
        guard !text.utf8.allSatisfy({ $0 < 0x80 }) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.map(plainPunctuation)))
    }

    private static func plainPunctuation(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch scalar.value {
        case 0x2018...0x201B, 0x2032, 0x02BC: "'"
        case 0x201C...0x201F, 0x2033, 0xAB, 0xBB: "\""
        case 0x2010...0x2015, 0x2212: "-"
        default: scalar
        }
    }

    /// Marks web pages and typesetters put into words to say where a line may break.
    private static let invisible: Set<UInt32> = [0xAD, 0x200B, 0x2060, 0xFEFF]

    /// Whether a query is long enough for the trigram index.
    public static func usesFullTextIndex(_ query: String) -> Bool {
        folded(query).count >= fullTextIndexMinimumLength
    }

    /// FTS5 phrase query giving substring semantics, or `nil` when the query is
    /// too short for the index. Quoting and doubling the phrase separator means
    /// punctuation, URLs and code fragments never turn into query syntax.
    public static func fullTextPattern(for query: String) -> String? {
        let folded = folded(query)
        guard folded.count >= fullTextIndexMinimumLength else { return nil }
        return "\"" + folded.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// The same for several terms that all have to be found.
    public static func fullTextPattern(forAll terms: [String]) -> String? {
        let patterns = terms.compactMap(fullTextPattern(for:))
        return patterns.isEmpty ? nil : patterns.joined(separator: " AND ")
    }

    /// Substitute pattern for the bounded scan used by short queries. The scan
    /// uses `instr`, so no escaping is required.
    public static func scanNeedle(for query: String) -> String {
        folded(query)
    }

    /// Text indexed for an item: content, URL, user label, file names and what was read in an
    /// image.
    public static func searchText(text: String?, url: URL?, label: String?, fileNames: [String], recognizedText: String? = nil) -> String {
        var components: [String] = []
        if let text {
            // Cut first, so a very large copy is never scanned or duplicated in full.
            let trimmed = text.drop(while: \.isWhitespace).prefix(indexedCharacterLimit)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                components.append(trimmed)
            }
        }
        if let url, !url.absoluteString.isEmpty {
            components.append(url.absoluteString)
            // `M%C3%BCnchen` is found by what it says as well.
            if let readable = url.absoluteString.removingPercentEncoding, readable != url.absoluteString { components.append(readable) }
        }
        if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            components.append(label.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !fileNames.isEmpty {
            components.append(fileNames.joined(separator: "\n"))
        }
        if let recognizedText, !recognizedText.isEmpty {
            components.append(recognizedText)
        }
        return components.joined(separator: "\n")
    }

    /// Card excerpt: collapsed whitespace, trimmed, truncated.
    public static func excerpt(from text: String, limit: Int = excerptCharacterLimit) -> String {
        var collapsed = String()
        collapsed.reserveCapacity(limit + 16)
        var length = 0
        var previousWasWhitespace = false
        for character in text.prefix(indexedCharacterLimit) {
            // One character past the limit is enough to know the text is cut.
            if length > limit + 1 { break }
            if character.isWhitespace {
                if !previousWasWhitespace, !collapsed.isEmpty {
                    collapsed.append(" ")
                    length += 1
                }
                previousWasWhitespace = true
            } else {
                collapsed.append(character)
                length += 1
                previousWasWhitespace = false
            }
        }
        let trimmed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}
