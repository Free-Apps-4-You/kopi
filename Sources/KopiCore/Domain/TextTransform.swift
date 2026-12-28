import Foundation

/// A change made to a card's text on its way to the clipboard. The stored card is never
/// touched.
public enum TextTransform: String, Sendable, CaseIterable, Identifiable, Hashable {
    case uppercase
    case lowercase
    case capitalized
    case camelCase
    case snakeCase
    case kebabCase
    case trimmed
    case singleLine
    case sortedLines
    case reversedLines
    case uniqueLines
    case withoutEmptyLines
    case formattedJSON
    case compactJSON
    case commaSeparated
    case markdownTable
    case withoutTracking
    case linksOnly
    case emailAddressesOnly
    case urlEncoded
    case urlDecoded
    case base64Encoded
    case base64Decoded

    public var id: String { rawValue }

    /// Transforms that belong together, in the order menus show them.
    public enum Group: String, Sendable, CaseIterable, Identifiable {
        case letters, lines, data, links, encoding

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .letters: "Upper & Lower Case"
            case .lines: "Lines & Spaces"
            case .data: "JSON & Tables"
            case .links: "Links & Addresses"
            case .encoding: "Encoding"
            }
        }

        public var transforms: [TextTransform] {
            switch self {
            case .letters: [.uppercase, .lowercase, .capitalized, .camelCase, .snakeCase, .kebabCase]
            case .lines: [.trimmed, .singleLine, .sortedLines, .reversedLines, .uniqueLines, .withoutEmptyLines]
            case .data: [.formattedJSON, .compactJSON, .commaSeparated, .markdownTable]
            case .links: [.withoutTracking, .linksOnly, .emailAddressesOnly]
            case .encoding: [.urlEncoded, .urlDecoded, .base64Encoded, .base64Decoded]
            }
        }
    }

    public var displayName: String {
        switch self {
        case .uppercase: "UPPERCASE"
        case .lowercase: "lowercase"
        case .capitalized: "Capitalize Words"
        case .camelCase: "camelCase"
        case .snakeCase: "snake_case"
        case .kebabCase: "kebab-case"
        case .trimmed: "Trim Spaces"
        case .singleLine: "Join Into One Line"
        case .sortedLines: "Sort Lines"
        case .reversedLines: "Reverse Lines"
        case .uniqueLines: "Remove Duplicate Lines"
        case .withoutEmptyLines: "Remove Empty Lines"
        case .formattedJSON: "Format JSON"
        case .compactJSON: "Compact JSON"
        case .commaSeparated: "Table as CSV"
        case .markdownTable: "Table as Markdown"
        case .withoutTracking: "Links Without Tracking"
        case .linksOnly: "Only the Links"
        case .emailAddressesOnly: "Only the Email Addresses"
        case .urlEncoded: "URL Encode"
        case .urlDecoded: "URL Decode"
        case .base64Encoded: "Base64 Encode"
        case .base64Decoded: "Base64 Decode"
        }
    }

    public func apply(to text: String) throws -> String {
        switch self {
        case .uppercase:
            return text.localizedUppercase
        case .lowercase:
            return text.localizedLowercase
        case .capitalized:
            return Self.capitalizingWords(of: text)
        case .camelCase:
            return Self.joiningWords(of: text) { words in
                words.enumerated().map { $0.offset == 0 ? $0.element : $0.element.prefix(1).uppercased() + $0.element.dropFirst() }.joined()
            }
        case .snakeCase:
            return Self.joiningWords(of: text) { $0.joined(separator: "_") }
        case .kebabCase:
            return Self.joiningWords(of: text) { $0.joined(separator: "-") }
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
        case .reversedLines:
            return Self.lines(of: text).reversed().joined(separator: "\n")
        case .withoutEmptyLines:
            return Self.lines(of: text).filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
        case .uniqueLines:
            var seen = Set<String>(), kept: [String] = [], followsRemoved = false
            for line in Self.lines(of: text) {
                // Empty lines keep paragraphs apart. The one behind a line that goes away goes too.
                let isEmpty = line.allSatisfy(\.isWhitespace)
                if isEmpty ? followsRemoved && kept.last?.allSatisfy(\.isWhitespace) != false : !seen.insert(line).inserted {
                    followsRemoved = true
                    continue
                }
                kept.append(line)
                followsRemoved = false
            }
            return kept.joined(separator: "\n")
        case .formattedJSON:
            return try JSONFormatter.format(text)
        case .compactJSON:
            return try JSONFormatter.compact(text)
        case .urlEncoded:
            // Only what RFC 3986 calls unreserved is left as it is.
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
        case .urlDecoded:
            guard let decoded = text.removingPercentEncoding else { throw TextTransformError.notURLEncoded }
            return decoded
        case .withoutTracking:
            return LinkCleaner.withoutTracking(text)
        case .linksOnly:
            return try Self.addresses(in: text, orThrow: .noLinks) { ["http", "https", "ftp"].contains($0.scheme?.lowercased() ?? "") }
        case .emailAddressesOnly:
            return try Self.addresses(in: text, orThrow: .noEmailAddresses) { $0.scheme?.lowercased() == "mailto" }
        case .base64Encoded:
            return Data(text.utf8).base64EncodedString()
        case .base64Decoded:
            // An address with its contents in it says so before them.
            let isAddress = text.drop(while: \.isWhitespace).lowercased().hasPrefix("data:")
            let contents = isAddress ? text.range(of: ";base64,", options: .caseInsensitive).map { text[$0.upperBound...] } ?? "" : text[...]
            // Tokens often use the URL-safe letters and leave the padding out.
            var encoded = contents.filter { !$0.isWhitespace }.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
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

    /// `NASA` and `iPhone` keep their letters. Only a text all in capitals gets small ones.
    private static func capitalizingWords(of text: String) -> String {
        guard text.contains(where: \.isLowercase) else { return text.localizedCapitalized }
        func isPartOfWord(_ character: Character) -> Bool { character.isLetter || character.isNumber || "'’".contains(character) }
        var result = "", rest = text[...]
        while let first = rest.first {
            // In front of a word it is a quotation mark.
            let word = "'’".contains(first) ? "" : rest.prefix(while: isPartOfWord)
            if word.isEmpty || word.contains(where: \.isUppercase) {
                result += word.isEmpty ? String(first) : String(word)
            } else {
                result += String(first).localizedUppercase + word.dropFirst()
            }
            rest = rest.dropFirst(max(1, word.count))
        }
        return result
    }

    /// Every line as the words in it, in small letters, put together anew.
    private static func joiningWords(of text: String, _ join: ([String]) -> String) -> String {
        lines(of: text).map { join(words(in: $0).map { $0.lowercased() }) }.joined(separator: "\n")
    }

    /// Words as people and programmers write them: `some words`, `some-words`, `someWords` and
    /// `HTTPServer` are two each.
    private static func words(in line: String) -> [String] {
        var words: [String] = [""]
        let characters = Array(line)
        for (index, character) in characters.enumerated() {
            if character == "'" || character == "’" { continue }
            guard character.isLetter || character.isNumber else {
                words.append("")
                continue
            }
            if character.isUppercase, let last = words[words.count - 1].last {
                let startsWord = index + 1 < characters.count && characters[index + 1].isLowercase
                if !last.isUppercase || startsWord { words.append("") }
            }
            words[words.count - 1].append(character)
        }
        return words.filter { !$0.isEmpty }
    }

    /// Addresses the system recognises, each once and as it is written in the text.
    private static func addresses(in text: String, orThrow error: TextTransformError, where isWanted: (URL) -> Bool) throws -> String {
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        var seen = Set<String>()
        let found = detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> String? in
            guard let url = match.url, isWanted(url), let range = Range(match.range, in: text) else { return nil }
            let address = String(text[range])
            return seen.insert(address).inserted ? address : nil
        }
        guard !found.isEmpty else { throw error }
        return found.joined(separator: "\n")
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
    case noLinks
    case noEmailAddresses
}

/// What stands between cards that are copied together.
public enum CardSeparator: String, Sendable, CaseIterable, Identifiable, Hashable {
    case line, emptyLine, space, comma, tab

    public var id: String { rawValue }

    public var text: String {
        switch self {
        case .line: "\n"
        case .emptyLine: "\n\n"
        case .space: " "
        case .comma: ", "
        case .tab: "\t"
        }
    }

    public var displayName: String {
        switch self {
        case .line: "New Line"
        case .emptyLine: "Empty Line"
        case .space: "Space"
        case .comma: "Comma"
        case .tab: "Tab"
        }
    }
}

/// Takes the parts out of web addresses that only tell the site who followed them.
enum LinkCleaner {
    private static let names: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "li_fat_id", "igshid", "igsh",
        "mc_cid", "mc_eid", "mkt_tok", "vero_id", "_hsenc", "_hsmi", "oly_anon_id", "oly_enc_id", "wickedid", "srsltid", "s_cid",
        "_ga", "_gl", "gad_source", "gad_campaignid", "mibextid", "ref_src", "ref_url", "epik", "spm"
    ]
    /// Names that only track on these sites, and mean something elsewhere.
    private static let siteNames: [(hosts: [String], names: Set<String>)] = [
        (["youtube.com", "youtu.be", "spotify.com"], ["si", "feature"]),
        (["twitter.com", "x.com"], ["s", "t"]),
        (["linkedin.com"], ["trk", "trackingid", "lipi", "rcm"])
    ]

    static func withoutTracking(_ text: String) -> String {
        // In a list without spaces the next address begins right behind the comma.
        guard let pattern = try? NSRegularExpression(pattern: #"https?://(?:(?![,;|]https?://)[^\s<>"'])+"#, options: .caseInsensitive) else { return text }
        let result = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
            let found = result.substring(with: match.range)
            // Text in Chinese or Japanese goes on without a space, and so do quotes and labels.
            let end = endOfAddress(String(found.prefix { !endsAddress($0) }))
            result.replaceCharacters(in: match.range, with: cleaned(String(found[..<end])) + found[end...])
        }
        return result as String
    }

    /// Characters nobody writes in an address.
    private static func endsAddress(_ character: Character) -> Bool { "“”„‘’«»‹›`|，。、；：！？（）【】〈〉《》「」『』〔〕…—–　".contains(character) }

    /// Punctuation after an address belongs to the sentence, and so does a bracket that was opened
    /// before the address. The marks of Markdown belong to neither.
    static func endOfAddress(_ address: String) -> String.Index {
        var end = address.endIndex
        while end > address.startIndex {
            let last = address.index(before: end)
            let character = address[last]
            let opening: Character? = switch character { case ")": "("; case "]": "["; case "}": "{"; default: nil }
            if let opening {
                let inside = address[..<end]
                guard inside.count(where: { $0 == character }) > inside.count(where: { $0 == opening }) else { break }
            } else if !".,;:!?…*_~".contains(character) {
                break
            }
            end = last
        }
        return end
    }

    /// Works on the characters, so everything that stays is exactly as it was.
    private static func cleaned(_ address: String) -> String {
        guard let question = address.firstIndex(of: "?") else { return address }
        let fragment = address[question...].firstIndex(of: "#") ?? address.endIndex
        let host = URLComponents(string: String(address[..<question]))?.host?.lowercased() ?? ""
        let siteNames = siteNames.first { site in site.hosts.contains { host == $0 || host.hasSuffix("." + $0) } }?.names ?? []
        func isTracking(_ pair: Substring) -> Bool {
            let name = pair.prefix { $0 != "=" }.lowercased()
            return name.hasPrefix("utm_") || names.contains(name) || siteNames.contains(name)
        }
        // Copied from the source of a page, the pairs are separated by `&amp;`.
        let pairs = address[address.index(after: question)..<fragment].split(separator: "&", omittingEmptySubsequences: false).enumerated().map { offset, part in
            offset > 0 && part.hasPrefix("amp;") ? (separator: "&amp;", pair: part.dropFirst(4)) : (separator: "&", pair: part)
        }
        let kept = pairs.filter { !isTracking($0.pair) }
        let query = kept.enumerated().map { ($0.offset == 0 ? "" : $0.element.separator) + $0.element.pair }.joined()
        // What follows the last value without a space, in another script, is the sentence going on.
        let last = pairs.last.map(\.pair) ?? ""
        let sentence: Substring = fragment == address.endIndex && isTracking(last) ? last.drop(while: \.isASCII) : ""
        var result = String(address[..<question])
        if !query.isEmpty { result += "?" + query }
        result += address[fragment...]
        result += sentence
        return result
    }
}

/// Rows and columns copied from a spreadsheet or a CSV file.
struct DelimitedTable {
    let rows: [[String]]

    init(_ text: String) throws {
        var rows = Self.parse(text, separator: Self.separator(of: text))
        while rows.last == [""] { rows.removeLast() }
        guard let columns = rows.map(\.count).max(), columns > 1 else { throw TextTransformError.notTable }
        self.rows = rows.map { $0 + Array(repeating: "", count: columns - $0.count) }
    }

    /// The separator that gives every row as many cells as the first. The comma is also the decimal
    /// mark in many countries, where semicolons separate the cells instead.
    private static func separator(of text: String) -> Character {
        // The beginning shows it, and a large table need not be read three times.
        let sample = text.prefix(20_000)
        let isCut = sample.endIndex < text.endIndex
        let candidates = (["\t", ",", ";"] as [Character]).filter(sample.contains).map { separator in
            var rows = parse(String(sample), separator: separator)
            if isCut, rows.count > 1 { rows.removeLast() }
            while rows.count > 1, rows.last == [""] { rows.removeLast() }
            return (separator, columns: rows[0].count, isEven: rows.allSatisfy { $0.count == rows[0].count })
        }.filter { $0.columns > 1 }
        return candidates.first(where: \.isEven)?.0 ?? candidates.max { $0.columns < $1.columns }?.0 ?? ","
    }

    var commaSeparated: String {
        rows.map { row in
            row.map { cell in
                cell.contains { $0 == "," || $0 == "\"" || $0.isNewline } ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: ",")
        }.joined(separator: "\n")
    }

    var markdown: String {
        let lines = rows.map { row in
            "| " + row.map { String($0.map { $0.isNewline ? " " : $0 }).replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        let divider = "|" + String(repeating: " --- |", count: rows[0].count)
        return ([lines[0], divider] + lines.dropFirst()).joined(separator: "\n")
    }

    /// A cell in quotes may contain the separator, line breaks and doubled quotes.
    private static func parse(_ text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = [[]]
        var cell = ""
        let characters = Array(text)
        var index = 0
        var hasClosingQuotes = true

        /// The cell that begins with a quote at `start` and where it ends, unless the quotes belong
        /// to the text, as in `"Hamlet" (play)`, or the second one is missing.
        func quotedCell(from start: Int) -> (text: String, end: Int)? {
            var text = "", position = start + 1
            while position < characters.count {
                let character = characters[position]
                position += 1
                guard character == "\"" else { text.append(character); continue }
                if position < characters.count, characters[position] == "\"" {
                    text.append("\"")
                    position += 1
                    continue
                }
                while position < characters.count, characters[position] == " " { position += 1 }
                return position == characters.count || characters[position] == separator || characters[position].isNewline ? (text, position) : nil
            }
            hasClosingQuotes = false
            return nil
        }

        while index < characters.count {
            let character = characters[index]
            index += 1
            if character == "\"", hasClosingQuotes, cell.allSatisfy({ $0 == " " }), let quoted = quotedCell(from: index - 1) {
                cell = quoted.text
                index = quoted.end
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
    /// The same without any space or line break that is not part of a value.
    static func compact(_ text: String) throws -> String {
        let text = withoutMark(text)
        try validate(text)
        var output = String.UnicodeScalarView()
        var isInString = false
        var isEscaped = false
        for scalar in withoutTrailingCommas(text) {
            if isInString {
                if isEscaped { isEscaped = false } else if scalar == "\\" { isEscaped = true } else if scalar == "\"" { isInString = false }
            } else if [" ", "\n", "\r", "\t"].contains(scalar) {
                continue
            } else if scalar == "\"" {
                isInString = true
            }
            output.append(scalar)
        }
        return String(output)
    }

    private static func validate(_ text: String) throws {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) != nil else {
            throw TextTransformError.notJSON
        }
    }

    /// The comma some people leave behind the last entry is read, but it is not JSON.
    private static func withoutTrailingCommas(_ text: String) -> [Unicode.Scalar] {
        var output: [Unicode.Scalar] = [], comma: Int?
        var isInString = false, isEscaped = false
        for scalar in text.unicodeScalars {
            if isInString {
                if isEscaped { isEscaped = false } else if scalar == "\\" { isEscaped = true } else if scalar == "\"" { isInString = false }
            } else if ![" ", "\n", "\r", "\t"].contains(scalar) {
                if let last = comma, scalar == "}" || scalar == "]" { output.remove(at: last) }
                comma = scalar == "," ? output.count : nil
                isInString = scalar == "\""
            }
            output.append(scalar)
        }
        return output
    }

    /// Files of Windows begin with a mark that is no part of what is in them.
    private static func withoutMark(_ text: String) -> String {
        text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
    }

    static func format(_ text: String) throws -> String {
        let text = withoutMark(text)
        try validate(text)
        var output = String()
        var depth = 0
        var isInString = false
        var isEscaped = false
        let characters = withoutTrailingCommas(text)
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
