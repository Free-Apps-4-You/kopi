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
    case withoutTracking
    case base64Encoded
    case base64Decoded
    case commaSeparated
    case markdownTable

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
        case .withoutTracking: "Links Without Tracking"
        case .base64Encoded: "Base64 Encode"
        case .base64Decoded: "Base64 Decode"
        case .commaSeparated: "Table as CSV"
        case .markdownTable: "Table as Markdown"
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
        case .withoutTracking:
            return LinkCleaner.withoutTracking(text)
        case .base64Encoded:
            return Data(text.utf8).base64EncodedString()
        case .base64Decoded:
            // Tokens often use the URL-safe letters and leave the padding out.
            var encoded = text.filter { !$0.isWhitespace }.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            guard !encoded.isEmpty, let data = Data(base64Encoded: encoded), let decoded = String(data: data, encoding: .utf8) else {
                throw TextTransformError.notBase64
            }
            return decoded
        case .commaSeparated:
            return try DelimitedTable(text).commaSeparated
        case .markdownTable:
            return try DelimitedTable(text).markdown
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
    case notBase64
    case notTable
}

/// Takes the parts out of web addresses that only tell the site who followed them.
enum LinkCleaner {
    private static let names: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "li_fat_id", "igshid", "igsh",
        "mc_cid", "mc_eid", "mkt_tok", "vero_id", "_hsenc", "_hsmi", "oly_anon_id", "oly_enc_id", "wickedid", "srsltid", "s_cid"
    ]

    static func withoutTracking(_ text: String) -> String {
        guard let pattern = try? NSRegularExpression(pattern: #"https?://[^\s<>"']+"#, options: .caseInsensitive) else { return text }
        let result = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
            result.replaceCharacters(in: match.range, with: cleaned(result.substring(with: match.range)))
        }
        return result as String
    }

    /// Works on the characters, so everything that stays is exactly as it was.
    private static func cleaned(_ address: String) -> String {
        guard let question = address.firstIndex(of: "?") else { return address }
        let fragment = address[question...].firstIndex(of: "#") ?? address.endIndex
        let kept = address[address.index(after: question)..<fragment].split(separator: "&", omittingEmptySubsequences: false).filter { pair in
            let name = pair.prefix { $0 != "=" }.lowercased()
            return !name.hasPrefix("utm_") && !names.contains(name)
        }
        let query = kept.joined(separator: "&")
        return address[..<question] + (query.isEmpty ? "" : "?" + query) + address[fragment...]
    }
}

/// Rows and columns copied from a spreadsheet or a CSV file.
struct DelimitedTable {
    let rows: [[String]]

    init(_ text: String) throws {
        let separator: Character = text.contains("\t") ? "\t" : (text.contains(",") ? "," : ";")
        var rows = Self.parse(text, separator: separator)
        while rows.last == [""] { rows.removeLast() }
        guard let columns = rows.map(\.count).max(), columns > 1 else { throw TextTransformError.notTable }
        self.rows = rows.map { $0 + Array(repeating: "", count: columns - $0.count) }
    }

    var commaSeparated: String {
        rows.map { row in
            row.map { cell in
                cell.contains { ",\"\n\r".contains($0) } ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: ",")
        }.joined(separator: "\n")
    }

    var markdown: String {
        let lines = rows.map { row in
            "| " + row.map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }.joined(separator: " | ") + " |"
        }
        let divider = "|" + String(repeating: " --- |", count: rows[0].count)
        return ([lines[0], divider] + lines.dropFirst()).joined(separator: "\n")
    }

    /// A cell in quotes may contain the separator, line breaks and doubled quotes.
    private static func parse(_ text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = [[]]
        var cell = ""
        var isQuoted = false
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            index += 1
            if isQuoted {
                if character != "\"" { cell.append(character) }
                else if index < characters.count, characters[index] == "\"" { cell.append("\""); index += 1 }
                else { isQuoted = false }
            } else if character == "\"", cell.isEmpty {
                isQuoted = true
            } else if character == separator {
                rows[rows.count - 1].append(cell)
                cell = ""
            } else if character.isNewline {
                rows[rows.count - 1].append(cell)
                cell = ""
                rows.append([])
            } else {
                cell.append(character)
            }
        }
        rows[rows.count - 1].append(cell)
        return rows
    }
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
