import Foundation

/// What a person asked for in the search field: words to find, and conditions such as
/// `app:Safari`, `type:image`, `pinned:true` or `before:2026-12-01`.
///
/// Anything that is not a condition Kopi knows, or whose value makes no sense, is searched for
/// as it was typed, so `note: call Ada` and `https://example.com` stay ordinary text.
public struct SearchSyntax: Sendable, Hashable {
    /// The words to look for, without the conditions.
    public var text = ""
    /// Names or bundle identifiers of applications, any of which will do.
    public var applications: [String] = []
    public var kinds: Set<ClipboardItemKind> = []
    public var isPinned: Bool?
    public var isCollected: Bool?
    /// Copied at or after this moment.
    public var from: Date?
    /// Copied before this moment.
    public var until: Date?

    public init() {}

    public var hasConditions: Bool {
        !applications.isEmpty || !kinds.isEmpty || isPinned != nil || isCollected != nil || from != nil || until != nil
    }

    /// Shown where somebody may wonder what can be typed.
    public static let examples = ["app:Safari", "type:image", "pinned:true", "before:2026-12-01", "on:yesterday"]

    public init(_ query: String, now: Date = Date(), calendar: Calendar = .current) {
        // Nearly every search is without conditions, and is taken as it is.
        guard query.contains(":") else {
            text = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
    }

    /// Words separated by spaces. Quotes after the colon of a condition keep a name together,
    /// as in `app:"Google Chrome"`.
    private static func tokens(of query: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var isQuoted = false
        for character in query {
            if character == "\"", isQuoted || current.hasSuffix(":") {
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
