import Foundation

/// Text with blanks to fill in, such as `Hi {{name}}, see you on {{date}}`.
///
/// `{{date}}`, `{{time}}`, `{{clipboard}}` and `{{uuid}}` fill themselves in; `{{date:dd.MM.yyyy}}`
/// chooses a format. Every other name is asked for, with what follows a colon as the suggestion:
/// `{{city:Berlin}}`.
public struct SnippetTemplate: Sendable, Hashable {
    public struct Field: Sendable, Hashable, Identifiable {
        public let name: String
        public let suggestion: String
        public var id: String { name }
    }

    private struct Blank: Sendable, Hashable {
        /// Position in the text, counted in UTF-16 as `NSRegularExpression` does.
        let range: NSRange
        let name: String
        let detail: String?
        /// What `{{uuid}}` stands for. Decided once, so what is copied is what was shown.
        let identifier = UUID().uuidString
    }

    /// A blank and the text that takes its place.
    public struct Replacement: Sendable, Hashable {
        /// Counted in UTF-16.
        public let range: NSRange
        public let text: String
    }

    /// Longer names are code of a templating language rather than something to ask a person.
    private static let maximumNameLength = 40
    private static let automaticNames: Set<String> = ["date", "time", "clipboard", "uuid"]
    private static let pattern = try? NSRegularExpression(pattern: #"\{\{\s*([\p{L}_][\p{L}\p{M}\p{N}_ .\-]*?)\s*(?::([^{}\n]*))?\}\}"#)

    public let text: String
    private let blanks: [Blank]
    /// What has to be asked for, each name once and in the order of the text.
    public let fields: [Field]

    /// `nil` for a text without any blank.
    public init?(_ text: String) {
        guard text.contains("{{"), let pattern = Self.pattern else { return nil }
        let source = text as NSString
        let blanks = pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match -> Blank? in
            let name = source.substring(with: match.range(at: 1))
            guard name.count <= Self.maximumNameLength else { return nil }
            let detail = match.range(at: 2)
            return Blank(range: match.range, name: name, detail: detail.location == NSNotFound ? nil : source.substring(with: detail))
        }
        guard !blanks.isEmpty else { return nil }
        self.text = text
        self.blanks = blanks
        var names: [String] = [], suggestions: [String: String] = [:]
        for blank in blanks where !Self.automaticNames.contains(blank.name.lowercased()) {
            if suggestions[blank.name] == nil { names.append(blank.name) }
            // The suggestion may come with any mention of the name.
            let suggestion = blank.detail?.trimmingCharacters(in: .whitespaces) ?? ""
            if suggestions[blank.name, default: ""].isEmpty { suggestions[blank.name] = suggestion }
        }
        fields = names.map { Field(name: $0, suggestion: suggestions[$0] ?? "") }
    }

    /// Whether filling the template in needs what is on the clipboard now.
    public var usesClipboard: Bool { blanks.contains { $0.name.lowercased() == "clipboard" } }

    /// The finished text. A field without a value takes its suggestion.
    public func filled(
        with values: [String: String] = [:],
        clipboard: String? = nil,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let result = NSMutableString(string: text)
        for replacement in replacements(with: values, clipboard: clipboard, now: now, locale: locale, timeZone: timeZone) {
            result.replaceCharacters(in: replacement.range, with: replacement.text)
        }
        return result as String
    }

    /// What goes where, from the end of the text to its beginning. That way the positions before a
    /// blank stay right, and nothing that was filled in is ever taken for another blank.
    public func replacements(
        with values: [String: String] = [:],
        clipboard: String? = nil,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> [Replacement] {
        blanks.reversed().map { blank in
            Replacement(range: blank.range, text: value(of: blank, values: values, clipboard: clipboard, now: now, locale: locale, timeZone: timeZone))
        }
    }

    private func value(of blank: Blank, values: [String: String], clipboard: String?, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        let format = blank.detail?.trimmingCharacters(in: .whitespaces) ?? ""
        switch blank.name.lowercased() {
        case "date":
            if format.isEmpty { formatter.dateStyle = .medium } else { formatter.dateFormat = format }
            return formatter.string(from: now)
        case "time":
            if format.isEmpty { formatter.timeStyle = .short } else { formatter.dateFormat = format }
            return formatter.string(from: now)
        case "clipboard":
            return clipboard ?? ""
        case "uuid":
            return blank.identifier
        default:
            if let value = values[blank.name], !value.isEmpty { return value }
            return fields.first { $0.name == blank.name }?.suggestion ?? ""
        }
    }
}
