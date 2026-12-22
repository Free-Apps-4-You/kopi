import Foundation

/// A change made to a card's text on its way to the clipboard. The stored card is never
/// touched.
public enum TextTransform: String, Sendable, CaseIterable, Identifiable, Hashable {
    case uppercase
    case lowercase
    case capitalized
    case trimmed
    case singleLine
    case sortedLines
    case uniqueLines
    case formattedJSON
    case urlEncoded
    case urlDecoded

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .uppercase: "UPPERCASE"
        case .lowercase: "lowercase"
        case .capitalized: "Capitalize Words"
        case .trimmed: "Trim Spaces"
        case .singleLine: "Join Into One Line"
        case .sortedLines: "Sort Lines"
        case .uniqueLines: "Remove Duplicate Lines"
        case .formattedJSON: "Format JSON"
        case .urlEncoded: "URL Encode"
        case .urlDecoded: "URL Decode"
        }
    }

    public func apply(to text: String) throws -> String {
        switch self {
        case .uppercase:
            return text.localizedUppercase
        case .lowercase:
            return text.localizedLowercase
        case .capitalized:
            return text.localizedCapitalized
        case .trimmed:
            return Self.lines(of: text)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .singleLine:
            return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        case .sortedLines:
            return Self.lines(of: text)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .joined(separator: "\n")
        case .uniqueLines:
            var seen = Set<String>()
            return Self.lines(of: text).filter { seen.insert($0).inserted }.joined(separator: "\n")
        case .formattedJSON:
            return try JSONFormatter.format(text)
        case .urlEncoded:
            // Only what RFC 3986 calls unreserved is left as it is.
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
        case .urlDecoded:
            guard let decoded = text.removingPercentEncoding else { throw TextTransformError.notURLEncoded }
            return decoded
        }
    }

    /// Lines without the empty one a trailing line break would add.
    private static func lines(of text: String) -> [String] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}

public enum TextTransformError: Error, Sendable, Equatable {
    case notJSON
    case notURLEncoded
}

/// Indents JSON without interpreting it: keys keep their order and numbers keep every
/// digit, neither of which survives a round trip through `JSONSerialization`.
enum JSONFormatter {
    static func format(_ text: String) throws -> String {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) != nil else {
            throw TextTransformError.notJSON
        }
        var output = String()
        var depth = 0
        var isInString = false
        var isEscaped = false
        let characters = Array(text.unicodeScalars)
        func breakLine() { output += "\n" + String(repeating: "  ", count: depth) }

        var index = 0
        while index < characters.count {
            let character = characters[index]
            index += 1
            if isInString {
                output.unicodeScalars.append(character)
                if isEscaped { isEscaped = false }
                else if character == "\\" { isEscaped = true }
                else if character == "\"" { isInString = false }
                continue
            }
            switch character {
            case " ", "\n", "\r", "\t":
                continue
            case "\"":
                isInString = true
                output.unicodeScalars.append(character)
            case "{", "[":
                output.unicodeScalars.append(character)
                while index < characters.count, [" ", "\n", "\r", "\t"].contains(characters[index]) { index += 1 }
                if index < characters.count, characters[index] == "}" || characters[index] == "]" {
                    output.unicodeScalars.append(characters[index])
                    index += 1
                } else {
                    depth += 1
                    breakLine()
                }
            case "}", "]":
                depth = max(0, depth - 1)
                breakLine()
                output.unicodeScalars.append(character)
            case ",":
                output += ","
                breakLine()
            case ":":
                output += ": "
            default:
                output.unicodeScalars.append(character)
            }
        }
        return output
    }
}
