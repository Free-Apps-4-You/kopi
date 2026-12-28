import Foundation

/// Copies the user does not want saved because of what they contain.
///
/// A rule is a word or passage, found whatever its case and accents, or a regular expression
/// between slashes, such as `/AKIA[0-9A-Z]{16}/`.
public struct CaptureRules: Sendable, Hashable {
    /// Leaves copies with the number of a payment card alone.
    public let skipsCardNumbers: Bool
    private let passages: [String]
    private let patterns: [NSRegularExpression]

    /// Further into a text nobody would expect a rule to look, and it would hold up saving.
    private static let searchedLength = 200_000
    /// An expression can be written so that it never ends. It is given up after this long.
    private static let patience: TimeInterval = 0.25

    public init(skipsCardNumbers: Bool = false, ignoredTexts: [String] = []) {
        self.skipsCardNumbers = skipsCardNumbers
        passages = ignoredTexts.filter { Self.expression(in: $0) == nil }.map { ClipboardSearchText.folded($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }
        patterns = ignoredTexts.compactMap(Self.expression).compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    }

    public var isEmpty: Bool { !skipsCardNumbers && passages.isEmpty && patterns.isEmpty }

    /// Whether a rule says what it should: any text does, but an expression has to be complete.
    public static func isValid(_ rule: String) -> Bool {
        let rule = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let expression = expression(in: rule) else { return !rule.isEmpty }
        return (try? NSRegularExpression(pattern: expression)) != nil
    }

    public func excludes(_ text: String?) -> Bool {
        guard !isEmpty, let text, !text.isEmpty else { return false }
        let searched = String(text.prefix(Self.searchedLength))
        if !passages.isEmpty {
            let folded = ClipboardSearchText.folded(searched)
            if passages.contains(where: folded.contains) { return true }
        }
        return patterns.contains { Self.matches($0, in: searched) } || (skipsCardNumbers && CardNumber.isIn(searched))
    }

    private static func expression(in rule: String) -> String? {
        let rule = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rule.count > 2, rule.hasPrefix("/"), rule.hasSuffix("/") else { return nil }
        return String(rule.dropFirst().dropLast())
    }

    private static func matches(_ pattern: NSRegularExpression, in text: String) -> Bool {
        let end = Date().addingTimeInterval(patience)
        var isFound = false
        pattern.enumerateMatches(in: text, options: .reportProgress, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if match != nil { isFound = true }
            if isFound || Date() > end { stop.pointee = true }
        }
        return isFound
    }
}

/// Recognises the numbers of payment cards by their beginning, their length and their check digit,
/// so that hardly any other long number is taken for one.
enum CardNumber {
    static func isIn(_ text: String) -> Bool {
        var groups: [[UInt8]] = []
        var digits: [UInt8] = []
        var gap = 0
        /// Digits of a card are written in one, or in groups with one space or hyphen between them,
        /// which may be one of those that keep a line together.
        func isCard() -> Bool {
            if !digits.isEmpty { groups.append(digits); digits = [] }
            defer { groups = [] }
            return groups.indices.contains { first in
                var number: [UInt8] = []
                for group in groups[first...] {
                    guard number.isEmpty || group.count >= 3 else { return false }
                    number += group
                    if number.count > 19 { return false }
                    if isValid(number), number.count == group.count || groups[first].count >= 3 { return true }
                }
                return false
            }
        }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39:
                digits.append(UInt8(scalar.value - 0x30))
                gap = 0
            // Full-width digits, as Japanese forms have them.
            case 0xFF10...0xFF19:
                digits.append(UInt8(scalar.value - 0xFF10))
                gap = 0
            case 0xAD, 0x200B, 0x2060:
                continue
            case 0x20, 0x2D, 0xA0, 0x2000...0x200A, 0x2010...0x2015, 0x202F, 0x205F, 0x2212, 0x3000, 0xFF0D:
                if !digits.isEmpty { groups.append(digits); digits = [] }
                gap += 1
                if gap > 1, isCard() { return true }
            default:
                if isCard() { return true }
                gap = 0
            }
        }
        return isCard()
    }

    static func isValid(_ digits: [UInt8]) -> Bool {
        guard hasKnownBeginning(digits) else { return false }
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            let value = offset.isMultiple(of: 2) ? Int(digit) : Int(digit) * 2
            sum += value > 9 ? value - 9 : value
        }
        return sum.isMultiple(of: 10)
    }

    private static func hasKnownBeginning(_ digits: [UInt8]) -> Bool {
        guard (13...19).contains(digits.count) else { return false }
        let four = digits.prefix(4).reduce(0) { $0 * 10 + Int($1) }
        switch four {
        case 4000...4999: return [13, 16, 19].contains(digits.count)
        case 5100...5599, 2221...2720: return digits.count == 16
        case 3400...3499, 3700...3799: return digits.count == 15
        case 3000...3059, 3600...3699, 3800...3999: return digits.count == 14
        case 3528...3589, 6011, 6200...6299, 6440...6599: return digits.count >= 16
        default: return false
        }
    }
}
