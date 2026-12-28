import Foundation

/// What a person asked for in the search field: words to find, in any order, passages in quotes,
/// and conditions such as `app:Safari`, `type:image`, `pinned:true`, `not:draft` or
/// `before:2026-12-01`.
///
/// Anything that is not a condition Kopi knows, or whose value makes no sense, is searched for
/// as it was typed, so `note: call Ada` and `https://example.com` stay ordinary text.
public struct SearchSyntax: Sendable, Hashable {
    /// What to look for as it was typed, without the conditions.
    public var text = ""
    /// Words and passages that all have to be in a card, wherever in it.
    public var terms: [String] = []
    /// Words and passages that must not be in it.
    public var excluded: [String] = []
    /// Names or bundle identifiers of applications, any of which will do.
    public var applications: [String] = []
    /// Names of folders of the collection, any of which will do.
    public var folders: [String] = []
    public var kinds: Set<ClipboardItemKind> = []
    public var isPinned: Bool?
    public var isCollected: Bool?
    /// Copied at or after this moment.
    public var from: Date?
    /// Copied before this moment.
    public var until: Date?

    public init() {}

    public var hasConditions: Bool {
        !applications.isEmpty || !folders.isEmpty || !excluded.isEmpty || !kinds.isEmpty || isPinned != nil || isCollected != nil
            || from != nil || until != nil
    }

    /// More words than this were pasted rather than typed, and are looked for as one passage.
    private static let maximumTerms = 12

    /// Shown where somebody may wonder what can be typed.
    public static let examples = ["app:Safari", "type:image", "pinned:true", "before:2026-12-01", "on:yesterday", "not:draft", "folder:Work"]

    public init(_ query: String, now: Date = Date(), calendar: Calendar = .current) {
        // Nearly every search is without conditions, and is taken as it is.
        guard query.contains(":") else {
            text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            terms = Self.terms(in: text)
            return
        }
        var words: [String] = []
        for token in Self.tokens(of: query) {
            if let separator = token.firstIndex(of: ":") {
                let name = token[..<separator].lowercased()
                let value = String(token[token.index(after: separator)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if apply(name, value: value, now: now, calendar: calendar) { continue }
            }
            words.append(token)
        }
        text = hasConditions ? words.joined(separator: " ") : query.trimmingCharacters(in: .whitespacesAndNewlines)
        terms = Self.terms(in: text)
    }

    /// The words and passages of a text without conditions, each of them once.
    public static func terms(in text: String) -> [String] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var seen = Set<String>()
        let terms = tokens(of: text).map(term).filter { !$0.isEmpty && seen.insert($0).inserted }
        return terms.isEmpty || terms.count > maximumTerms ? [text] : terms
    }

    /// Whether every one of `terms` is in a text, whatever their case and accents.
    public static func matches(_ text: String, terms: [String]) -> Bool {
        let folded = ClipboardSearchText.folded(text)
        return terms.allSatisfy { folded.contains(ClipboardSearchText.folded($0)) }
    }

    /// What a word stands for: the passage in quotes, also while the closing one is still to be
    /// typed. Quotes elsewhere, as in `"name":`, belong to the text.
    private static func term(_ token: String) -> String {
        guard token.hasPrefix("\"") else { return token }
        let inner = token.dropFirst()
        guard let end = inner.firstIndex(of: "\"") else { return String(inner) }
        return inner.index(after: end) == inner.endIndex ? String(inner[..<end]) : token
    }

    /// Words separated by spaces. Quotes at the beginning of a word, or after the colon of a
    /// condition, keep several together, as in `"see you soon"` and `app:"Google Chrome"`.
    private static func tokens(of query: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var isQuoted = false
        for character in ClipboardSearchText.withPlainPunctuation(query) {
            if character == "\"", isQuoted || current.isEmpty || current.hasSuffix(":") {
                isQuoted.toggle()
                current.append(character)
            } else if character.isWhitespace, !isQuoted {
                if !current.isEmpty { tokens.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private mutating func apply(_ name: String, value: String, now: Date, calendar: Calendar) -> Bool {
        guard !value.isEmpty else { return false }
        switch name {
        case "app", "from":
            applications.append(value)
        case "folder":
            folders.append(value)
        case "not", "without":
            excluded.append(value)
        case "type", "kind":
            guard let kinds = Self.kinds(named: value.lowercased()) else { return false }
            self.kinds.formUnion(kinds)
        case "pinned":
            guard let flag = Self.flag(value) else { return false }
            isPinned = flag
        case "collected", "collection":
            guard let flag = Self.flag(value) else { return false }
            isCollected = flag
        case "is":
            switch value.lowercased() {
            case "pinned": isPinned = true
            case "collected": isCollected = true
            default: return false
            }
        case "before":
            guard let day = Self.period(value, now: now, calendar: calendar) else { return false }
            until = min(until ?? .distantFuture, day.start)
        case "after", "since":
            guard let day = Self.period(value, now: now, calendar: calendar) else { return false }
            from = max(from ?? .distantPast, day.start)
        case "on":
            guard let day = Self.period(value, now: now, calendar: calendar) else { return false }
            from = max(from ?? .distantPast, day.start)
            until = min(until ?? .distantFuture, day.end)
        default:
            return false
        }
        return true
    }

    private static func flag(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "true", "yes", "1": true
        case "false", "no", "0": false
        default: nil
        }
    }

    private static func kinds(named name: String) -> Set<ClipboardItemKind>? {
        switch name {
        case "text": [.text, .richText]
        case "richtext", "rich", "formatted": [.richText]
        case "link", "links", "url": [.link]
        case "image", "images", "picture", "screenshot": [.image]
        case "file", "files", "folder": [.files]
        default: nil
        }
    }

    /// The day, month or year a value names, in the calendar of the user.
    private static func period(_ value: String, now: Date, calendar: Calendar) -> DateInterval? {
        switch value.lowercased() {
        case "today":
            return calendar.dateInterval(of: .day, for: now)
        case "yesterday":
            return calendar.date(byAdding: .day, value: -1, to: now).flatMap { calendar.dateInterval(of: .day, for: $0) }
        default:
            let parts = value.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...3).contains(parts.count), parts[0].count == 4 else { return nil }
            let numbers = parts.compactMap { $0.allSatisfy(\.isASCII) ? Int($0) : nil }
            guard numbers.count == parts.count else { return nil }
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = calendar.timeZone
            let components = DateComponents(year: numbers[0], month: numbers.count > 1 ? numbers[1] : 1, day: numbers.count > 2 ? numbers[2] : 1)
            // `2026-02-31` would otherwise quietly become a day in March.
            guard components.isValidDate(in: gregorian), let date = gregorian.date(from: components) else { return nil }
            return gregorian.dateInterval(of: [.year, .month, .day][numbers.count - 1], for: date)
        }
    }
}
