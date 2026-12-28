import Foundation

/// Turns Markdown into HTML: headings, paragraphs, lists and check lists, quotes, code,
/// tables, rules, links and emphasis.
///
/// Markup inside the text is escaped and pictures become links, so nothing in it is ever run
/// or loaded from the network while it is shown.
public enum MarkdownDocument {
    public static func html(from markdown: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let (text, references) = References.taken(from: withoutSharedIndentation(lines))
        var parser = BlockParser(lines: text, references: references)
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(style)</head><body>\(parser.parse())</body></html>"
    }

    /// Notes copied out of source code are indented as a whole, which would make all of them code.
    private static func withoutSharedIndentation(_ lines: [String]) -> [String] {
        let shared = lines.filter { !$0.allSatisfy(\.isWhitespace) }.map(BlockParser.indentation).min() ?? 0
        return shared == 0 ? lines : lines.map { BlockParser.dedented($0, by: shared) }
    }

    /// Without it the text would arrive in Times.
    private static let style = "<style>body{font-family:Helvetica;font-size:13px}h1{font-size:21px}h2{font-size:17px}h3{font-size:14px}"
        + "code,pre{font-family:Menlo;font-size:12px}table{border-collapse:collapse}th,td{border:1px solid #8a8f98;padding:4px}</style>"

    /// Whether a text uses enough of the notation that treating it as Markdown makes sense.
    public static func looksLikeMarkdown(_ text: String) -> Bool {
        var marks = 0
        for line in text.split(whereSeparator: \.isNewline).prefix(60) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if heading(line) != nil || line.hasPrefix("```") { return true }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("> ") || line.hasPrefix("| ") { marks += 1 }
            if line.contains("**") || line.contains("](") { marks += 2 }
            if marks >= 2 { return true }
        }
        return false
    }

    fileprivate static func heading(_ line: String) -> (level: Int, text: String)? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        // Marks at the end only close the heading after a space, so `C#` stays whole.
        let open = text.dropLast(text.reversed().prefix { $0 == "#" }.count)
        let isClosed = open.count < text.count && open.last?.isWhitespace != false
        return (level, isClosed ? open.trimmingCharacters(in: .whitespaces) : text)
    }

    // MARK: - References

    /// Addresses given once, as `[docs]: https://example.com`, for links that only name them.
    private typealias Addresses = [String: String]

    private enum References {
        /// The text without those lines, and what they say.
        static func taken(from lines: [String]) -> (lines: [String], addresses: Addresses) {
            var addresses: Addresses = [:]
            var kept: [String] = []
            var fence: Fence?
            for line in lines {
                if let open = fence {
                    if open.isClosed(by: line) { fence = nil }
                } else if let open = Fence(line) {
                    fence = open
                } else if kept.last?.allSatisfy(\.isWhitespace) != false, let (name, address) = definition(line) {
                    if addresses[name] == nil { addresses[name] = address }
                    continue
                }
                kept.append(line)
            }
            return (kept, addresses)
        }

        private static func definition(_ line: String) -> (name: String, address: String)? {
            guard line.contains("]:"), let match = line.wholeMatch(of: /\s{0,3}\[([^\]^][^\]]{0,200})\]:\s*<?([^\s<>]+)>?(\s+["'(].*)?\s*/) else { return nil }
            return (key(match.output.1), String(match.output.2))
        }

        /// Names are the same whatever their case and spaces.
        static func key(_ name: some StringProtocol) -> String {
            name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    // MARK: - Blocks

    /// The line that opens a block of code: three or more backticks or tildes.
    private struct Fence {
        let mark: Character
        let count: Int
        let indentation: Int

        init?(_ line: String) {
            let text = line.drop { $0 == " " || $0 == "\t" }
            guard let mark = text.first, mark == "`" || mark == "~" else { return nil }
            count = text.prefix { $0 == mark }.count
            // Backticks further on make it code within a line.
            guard count >= 3, mark == "~" || !text.dropFirst(count).contains("`") else { return nil }
            self.mark = mark
            indentation = BlockParser.indentation(of: line)
        }

        func isClosed(by line: String) -> Bool {
            let text = line.trimmingCharacters(in: .whitespaces)
            return text.count >= count && text.allSatisfy { $0 == mark }
        }
    }

    private struct BlockParser {
        private var lines: [String]
        let references: Addresses
        /// Quotes and lists within each other only become blocks of their own up to a point.
        var depth = 0
        /// The first paragraph of a list item is the item itself.
        var isItem = false
        var index = 0
        /// Whether any comment may be closed further down.
        private var hasCommentEnds = true

        private static let maximumDepth = 12

        init(lines: [String], references: Addresses, depth: Int = 0, isItem: Bool = false) {
            self.lines = lines
            self.references = references
            self.depth = depth
            self.isItem = isItem
        }

        mutating func parse() -> String {
            var html = depth == 0 ? frontMatter() : ""
            while index < lines.count {
                let line = lines[index]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { index += 1; continue }
                if Self.marker(of: line) != nil, !Self.isRule(trimmed) { html += list(); continue }
                if Self.indentation(of: line) >= 4 { html += indentedCode(); continue }
                if let fence = Fence(line) { html += code(fence); continue }
                if trimmed.hasPrefix("<!--"), skipComment() { continue }
                if let heading = MarkdownDocument.heading(trimmed) {
                    html += "<h\(heading.level)>\(inline(heading.text))</h\(heading.level)>"
                    index += 1
                    continue
                }
                if Self.isRule(trimmed) { html += "<hr>"; index += 1; continue }
                if trimmed.hasPrefix(">") { html += quote(); continue }
                if let table = table() { html += table; continue }
                html += paragraph(isBare: isItem && html.isEmpty)
            }
            return html
        }

        private func inline(_ text: String) -> String { Inline.html(text, references: references) }

        /// Width of the white space a line begins with.
        static func indentation(of line: String) -> Int {
            line.utf8.prefix { $0 == 0x20 || $0 == 0x09 }.reduce(0) { $0 + ($1 == 0x09 ? 4 : 1) }
        }

        /// A line moved to the left by up to so many places.
        static func dedented(_ line: String, by places: Int) -> String {
            var rest = line[...], removed = 0
            while removed < places, let first = rest.first, first == " " || first == "\t" {
                removed += first == "\t" ? 4 : 1
                rest.removeFirst()
            }
            return String(repeating: " ", count: max(0, removed - places)) + rest
        }

        private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

        private static func isRule(_ line: String) -> Bool {
            let marks = line.filter { !$0.isWhitespace }
            guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
            return marks.allSatisfy { $0 == first }
        }

        /// What tools read at the top of a file, between two rules, is no part of the text.
        private mutating func frontMatter() -> String {
            guard lines.first == "---", lines.count > 2, let end = lines[1..<min(lines.count, 60)].firstIndex(where: { $0 == "---" }),
                  end > 1, lines[1..<end].allSatisfy({ $0.contains(":") || $0.hasPrefix(" ") || $0.hasPrefix("-") }) else { return "" }
            index = end + 1
            return Self.code(lines[1..<end])
        }

        // MARK: Code

        private static func code(_ lines: some Sequence<String>) -> String {
            "<pre><code>\(RichTextDocument.escapeHTML(lines.joined(separator: "\n")))</code></pre>"
        }

        private mutating func code(_ fence: Fence) -> String {
            index += 1
            let start = index
            while index < lines.count, !fence.isClosed(by: lines[index]) { index += 1 }
            let body = lines[start..<index].map { Self.dedented($0, by: fence.indentation) }
            index += 1
            return Self.code(body)
        }

        private mutating func indentedCode() -> String {
            let start = index
            var end = index
            while index < lines.count, Self.isBlank(lines[index]) || Self.indentation(of: lines[index]) >= 4 {
                index += 1
                if !Self.isBlank(lines[index - 1]) { end = index }
            }
            index = end
            return Self.code(lines[start..<end].map { Self.dedented($0, by: 4) })
        }

        /// Notes to whoever edits the file. One that is never closed is text, and so is what stands
        /// behind one that is.
        private mutating func skipComment() -> Bool {
            guard hasCommentEnds, let end = lines[index...].firstIndex(where: { $0.contains("-->") }), let mark = lines[end].range(of: "-->") else {
                hasCommentEnds = false
                return false
            }
            let rest = String(lines[end][mark.upperBound...])
            // One within a line leaves the rest of it to the paragraph, with its breaks.
            guard end > index || Self.isBlank(rest) else { return false }
            index = end
            lines[index] = rest
            return true
        }

        // MARK: Quotes

        private mutating func quote() -> String {
            var inner: [String] = []
            while index < lines.count {
                let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix(">") else { break }
                let content = trimmed.dropFirst()
                inner.append(String(content.first == " " ? content.dropFirst() : content))
                index += 1
            }
            guard depth < Self.maximumDepth else { return "<p>\(inline(inner.joined(separator: " ")))</p>" }
            var parser = BlockParser(lines: inner, references: references, depth: depth + 1)
            return "<blockquote>\(parser.parse())</blockquote>"
        }

        // MARK: Lists

        private struct Marker {
            let indentation: Int
            /// Where the text of the item begins, and where lines have to begin that belong to it.
            let textIndentation: Int
            /// The number of an item in a numbered list.
            let number: Int?
            let text: String
            var isOrdered: Bool { number != nil }
        }

        private static func marker(of line: String) -> Marker? {
            let rest = line.drop { $0 == " " || $0 == "\t" }
            guard let first = rest.first else { return nil }
            var width = 1, number: Int?
            if first.isASCII, first.isNumber {
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                guard digits.count <= 9, let end = rest.dropFirst(digits.count).first, end == "." || end == ")" else { return nil }
                width = digits.count + 1
                number = Int(digits)
            } else if !"-*+".contains(first) {
                return nil
            }
            let after = rest.dropFirst(width)
            guard let space = after.first, space == " " || space == "\t" else { return nil }
            let indentation = indentation(of: line), spaces = after.prefix { $0 == " " }.count
            return Marker(indentation: indentation, textIndentation: indentation + width + (1...4).clamp(spaces), number: number, text: after.trimmingCharacters(in: .whitespaces))
        }

        private mutating func list() -> String {
            guard let first = Self.marker(of: lines[index]) else { return "" }
            let tag = first.isOrdered ? "ol" : "ul"
            var html = "<\(tag)\(first.number.map { $0 == 1 ? "" : " start=\"\($0)\"" } ?? "")>"
            while let next = lines[index...].firstIndex(where: { !Self.isBlank($0) }), let item = Self.marker(of: lines[next]), item.isOrdered == first.isOrdered,
                  item.indentation < first.textIndentation, !Self.isRule(lines[next]) {
                index = next + 1
                html += "<li>\(contents(of: item))</li>"
            }
            return html + "</\(tag)>"
        }

        /// Everything that belongs to an item: its text, the lines it is wrapped onto and whatever
        /// is indented below it.
        private mutating func contents(of item: Marker) -> String {
            var body = [item.text]
            var offset = item.textIndentation
            while index < lines.count {
                guard let next = lines[index...].firstIndex(where: { !Self.isBlank($0) }) else { break }
                let line = lines[next], indentation = Self.indentation(of: line), followsBlank = next > index
                // Two places are enough for many people, whatever the width of the number.
                let isInner = indentation >= offset || (indentation > item.indentation + 1 && (followsBlank || Self.marker(of: line) != nil))
                if isInner {
                    offset = min(offset, indentation)
                    if followsBlank { body.append("") }
                    body.append(Self.dedented(line, by: offset))
                } else {
                    // Wrapped without being indented.
                    guard !followsBlank, !startsBlock(at: next, inList: true), body.last.map({ Fence($0) == nil }) != false else { break }
                    body.append(line.trimmingCharacters(in: .whitespaces))
                }
                index = next + 1
            }
            var box = ""
            for (mark, sign) in [("[ ] ", "☐ "), ("[x] ", "☑ "), ("[X] ", "☑ ")] where body[0].hasPrefix(mark) {
                box = sign
                body[0].removeFirst(mark.count)
                break
            }
            guard depth < Self.maximumDepth else { return box + inline(body.joined(separator: " ")) }
            var parser = BlockParser(lines: body, references: references, depth: depth + 1, isItem: true)
            return box + parser.parse()
        }

        // MARK: Tables

        /// The cells of a row. `\\|` is a bar in the text of a cell, which is also how Kopi writes one.
        private static func cells(_ line: String) -> [String] {
            var cells: [String] = []
            var cell = ""
            var isEscaped = false
            let line = line.trimmingCharacters(in: .whitespaces)
            for character in line {
                if character == "|", isEscaped {
                    cell.removeLast()
                    cell.append(character)
                } else if character == "|" {
                    cells.append(cell)
                    cell = ""
                } else {
                    cell.append(character)
                }
                isEscaped = character == "\\" && !isEscaped
            }
            // The bars at both ends of a row are only its frame.
            if !cell.isEmpty || cells.isEmpty { cells.append(cell) }
            if cells.count > 1, line.hasPrefix("|") { cells.removeFirst() }
            return cells.map { $0.trimmingCharacters(in: .whitespaces) }
        }

        /// How the columns are aligned when a table begins at a line: `---`, `:---:` or `---:`.
        private func columns(at index: Int) -> [String]? {
            guard index + 1 < lines.count, lines[index].contains("|"), lines[index + 1].contains("-"),
                  lines[index + 1].allSatisfy({ "|:- \t".contains($0) }) else { return nil }
            let divider = Self.cells(lines[index + 1])
            guard divider.count == Self.cells(lines[index]).count, divider.allSatisfy({ $0.contains("-") && !$0.contains(" ") }) else { return nil }
            return divider.map { ($0.hasSuffix(":") ? $0.hasPrefix(":") ? " align=\"center\"" : " align=\"right\"" : "") }
        }

        private mutating func table() -> String? {
            guard let columns = columns(at: index) else { return nil }
            func row(_ line: String, _ tag: String) -> String {
                let cells = Self.cells(line)
                return "<tr>" + columns.indices.map { "<\(tag)\(columns[$0])>\(inline($0 < cells.count ? cells[$0] : ""))</\(tag)>" }.joined() + "</tr>"
            }
            var html = "<table>" + row(lines[index], "th")
            index += 2
            while index < lines.count, lines[index].contains("|"), !Self.isBlank(lines[index]) {
                html += row(lines[index], "td")
                index += 1
            }
            return html + "</table>"
        }

        // MARK: Paragraphs

        /// Whether a line is no more of the text before it. In a list every marker begins an item. In a
        /// paragraph a sentence may well end up with "2024." at the start of a line.
        private func startsBlock(at index: Int, inList: Bool = false) -> Bool {
            let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix(">") || Fence(line) != nil || MarkdownDocument.heading(trimmed) != nil || Self.isRule(trimmed) || columns(at: index) != nil { return true }
            guard let marker = Self.marker(of: line) else { return false }
            return inList || (!marker.text.isEmpty && (marker.number ?? 1) == 1)
        }

        /// - Parameter isBare: Without the tags of a paragraph.
        private mutating func paragraph(isBare: Bool) -> String {
            var text = "", tag = isBare ? "" : "p"
            while index < lines.count {
                let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    // A line of `=` or `-` makes a heading of what is above it.
                    if let mark = trimmed.first, mark == "=" || mark == "-", trimmed.allSatisfy({ $0 == mark }), Self.indentation(of: line) < 4 {
                        tag = mark == "=" ? "h1" : "h2"
                        index += 1
                        break
                    }
                    if startsBlock(at: index) { break }
                }
                index += 1
                // Two spaces or a backslash at the end ask for a line of its own.
                let isBroken = line.hasSuffix("  "), isEscaped = !isBroken && trimmed.reversed().prefix { $0 == "\\" }.count % 2 == 1
                text += (isEscaped ? String(trimmed.dropLast()) : trimmed) + (index < lines.count && (isBroken || isEscaped) ? Inline.lineBreak : " ")
            }
            let html = inline(text.trimmingCharacters(in: .whitespacesAndNewlines))
            return tag.isEmpty ? html : "<\(tag)>\(html)</\(tag)>"
        }
    }

    // MARK: - Text

    /// Emphasis, code and links within a paragraph.
    ///
    /// Where a mark ends is looked up once and remembered. Looking again from every mark would
    /// take minutes for a long line full of marks that never end.
    private struct Inline {
        /// Stands for a line break inside a paragraph.
        static let lineBreak = "\u{2028}"

        static func html(_ text: String, references: Addresses) -> String {
            var line = Inline(Array(text), references: references, depth: 0, isInLink: false)
            return line.render()
        }

        private static let pairs: [(mark: [Character], tag: String)] = [
            (["*", "*"], "strong"), (["_", "_"], "strong"), (["~", "~"], "s"), (["*"], "em"), (["_"], "em")
        ]
        /// Marks within marks beyond this many are shown as they are.
        private static let maximumDepth = 12
        /// Longest address, with its title, that is looked for after the text of a link.
        private static let longestTarget = 4_000

        private let text: [Character]
        private let references: Addresses
        private let depth: Int
        /// A link cannot contain another one, as the picture of a badge would.
        private let isInLink: Bool
        /// The bracket that closes the one at each position.
        private var closingBrackets: [Int: Int]?
        /// Where the code ends that the backticks at each position begin.
        private var closingBackticks: [Int: Int]?
        /// The next `character` found by an earlier look-up; the end of the text when there is none.
        private var found: [Character: Int] = [:]
        /// How far each kind of emphasis was searched for an end without finding one.
        private var searched = [Int](repeating: 0, count: Inline.pairs.count)

        private init(_ text: [Character], references: Addresses, depth: Int, isInLink: Bool) {
            self.text = text
            self.references = references
            self.depth = depth
            self.isInLink = isInLink
        }

        private func inner(_ range: Range<Int>, isInLink: Bool? = nil) -> String {
            guard depth < Self.maximumDepth else { return RichTextDocument.escapeHTML(String(text[range])) }
            var part = Inline(Array(text[range]), references: references, depth: depth + 1, isInLink: isInLink ?? self.isInLink)
            return part.render()
        }

        private mutating func render() -> String {
            var html = ""
            var index = 0
            while index < text.count {
                let special: (html: String, end: Int)? = switch text[index] {
                case "\\":
                    index + 1 < text.count && (text[index + 1].isPunctuation || text[index + 1].isSymbol) ? (Self.escaped(text[index + 1]), index + 2) : nil
                case "\u{2028}": ("<br>", index + 1)
                case "`": code(at: index)
                case "&": entity(at: index)
                case "[", "!", "<": link(at: index)
                case "h", "H", "w", "W": address(at: index)
                case "*", "_", "~": emphasis(at: index)
                default: nil
                }
                html += special?.html ?? Self.escaped(text[index])
                index = special?.end ?? index + 1
            }
            return html
        }

        private static func escaped(_ character: Character) -> String { RichTextDocument.escapeHTML(String(character)) }

        private mutating func next(_ character: Character, from start: Int) -> Int? {
            if let known = found[character], known >= start { return known < text.count ? known : nil }
            let position = start < text.count ? text[start...].firstIndex(of: character) : nil
            found[character] = position ?? text.count
            return position
        }

        // MARK: Code and characters

        /// Code ends at as many backticks as it began with, so it may contain others.
        private mutating func code(at start: Int) -> (html: String, end: Int)? {
            var count = 1
            while start + count < text.count, text[start + count] == "`" { count += 1 }
            if closingBackticks == nil {
                var closing: [Int: Int] = [:], last: [Int: Int] = [:], position = text.count - 1
                while position >= 0 {
                    guard text[position] == "`" else { position -= 1; continue }
                    var first = position
                    while first > 0, text[first - 1] == "`" { first -= 1 }
                    let length = position - first + 1
                    closing[first] = last[length]
                    last[length] = first
                    position = first - 1
                }
                closingBackticks = closing
            }
            // Backticks that belong to nothing are shown together, not tried one by one.
            guard let end = closingBackticks?[start] else { return (String(repeating: "`", count: count), start + count) }
            var code = String(text[(start + count)..<end]).replacingOccurrences(of: Self.lineBreak, with: " ")
            // A space on both sides only keeps a backtick at the edge apart from the marks.
            if code.count > 2, code.hasPrefix(" "), code.hasSuffix(" "), !code.allSatisfy({ $0 == " " }) { code = String(code.dropFirst().dropLast()) }
            return ("<code>\(RichTextDocument.escapeHTML(code))</code>", end + count)
        }

        /// `&copy;` and `&#8212;`
        private func entity(at start: Int) -> (html: String, end: Int)? {
            let end = text[(start + 1)...].prefix(32).firstIndex { !$0.isASCII || !($0.isLetter || $0.isNumber || $0 == "#") }
            guard let end, text[end] == ";", end > start + 1, let scalar = HTMLEntities.scalar(for: String(text[(start + 1)..<end])) else { return nil }
            return (Self.escaped(Character(scalar)), end + 1)
        }

        // MARK: Emphasis

        private mutating func emphasis(at start: Int) -> (html: String, end: Int)? {
            for (pair, (mark, tag)) in Self.pairs.enumerated() where text[start...].starts(with: mark) {
                let first = start + mark.count
                guard first < text.count, !text[first].isWhitespace else { continue }
                // An underscore inside a word, as in `snake_case`, is a letter of it.
                if mark[0] == "_", start > 0, text[start - 1].isLetter || text[start - 1].isNumber { continue }
                var end = max(first + 1, searched[pair])
                while end + mark.count <= text.count {
                    if text[end...].starts(with: mark), !text[end - 1].isWhitespace {
                        let after = end + mark.count
                        let continuesWord = after < text.count && (text[after].isLetter || text[after].isNumber)
                        // A single mark does not end at the first half of a double one.
                        let isHalfOfDouble = mark.count == 1 && after < text.count && text[after] == mark[0]
                        if isHalfOfDouble { end += 2; continue }
                        // Of three marks in a row, the last two belong to the outer pair.
                        if mark.count == 2, after < text.count, text[after] == mark[0] { end += 1; continue }
                        if !(mark[0] == "_" && continuesWord) { return ("<\(tag)>\(inner(first..<end))</\(tag)>", after) }
                    }
                    end += 1
                }
                searched[pair] = end
            }
            return nil
        }

        // MARK: Links

        /// `[text](address)`, `[text][name]`, `![text](address)` and `<https://…>`. Only addresses
        /// that open a page or a mail become links.
        private mutating func link(at start: Int) -> (html: String, end: Int)? {
            if text[start] == "<" { return bracketed(at: start) }
            let open = text[start] == "!" ? start + 1 : start
            guard open < text.count, text[open] == "[", let close = closingBracket(of: open) else { return nil }
            var address: String?, end = close
            if close + 1 < text.count, text[close + 1] == "(" {
                guard let last = endOfTarget(from: close + 2) else { return nil }
                address = String(text[(close + 2)..<last]).split(separator: " ").first.map(String.init) ?? ""
                end = last
            } else {
                // `[text][name]`, `[name][]` or only `[name]`
                guard !references.isEmpty else { return nil }
                var name = (open + 1)..<close
                if close + 1 < text.count, text[close + 1] == "[", let last = closingBracket(of: close + 1) {
                    if last > close + 2 { name = (close + 2)..<last }
                    end = last
                }
                guard name.count <= 200, let known = references[References.key(String(text[name]))] else { return nil }
                address = known
            }
            let label = inner((open + 1)..<close, isInLink: true)
            guard !isInLink, let href = address.flatMap(Self.safeAddress) else { return (label, end + 1) }
            return ("<a href=\"\(href)\">\(label.isEmpty ? href : label)</a>", end + 1)
        }

        /// `<https://example.com>`, `<ada@example.com>`, `<br>` and `<!-- notes -->`
        private mutating func bracketed(at start: Int) -> (html: String, end: Int)? {
            if text[start...].starts(with: "<!--") {
                var position = start + 4
                while let end = next(">", from: position) {
                    if end >= start + 6, text[end - 1] == "-", text[end - 2] == "-" { return ("", end + 1) }
                    position = end + 1
                }
                return nil
            }
            guard let end = next(">", from: start), end - start < Self.longestTarget else { return nil }
            let address = String(text[(start + 1)..<end])
            if ["br", "br/", "br /"].contains(address.lowercased()) { return ("<br>", end + 1) }
            let isMail = !address.contains(":") && address.wholeMatch(of: /[^\s@<>\/]+@[^\s@<>\/]+\.[^\s@<>\/]+/) != nil
            guard !isInLink, let href = Self.safeAddress((isMail ? "mailto:" : "") + address) else { return nil }
            return ("<a href=\"\(href)\">\(RichTextDocument.escapeHTML(address))</a>", end + 1)
        }

        /// An address without any marks around it.
        private func address(at start: Int) -> (html: String, end: Int)? {
            guard !isInLink, start == 0 || !(text[start - 1].isLetter || text[start - 1].isNumber),
                  let prefix = ["https://", "http://", "www."].first(where: { prefix in text[start...].prefix(prefix.count).elementsEqual(prefix) { $0.lowercased() == String($1) } }) else { return nil }
            let last = text[start...].firstIndex { $0.isWhitespace || $0 == "<" || $0 == "\"" } ?? text.count
            let written = String(text[start..<last])
            let address = String(written[..<LinkCleaner.endOfAddress(written)])
            guard address.count > prefix.count, let href = Self.safeAddress((prefix == "www." ? "https://" : "") + address), URL(string: href)?.host()?.contains(".") == true || prefix != "www." else { return nil }
            return ("<a href=\"\(href)\">\(RichTextDocument.escapeHTML(address))</a>", start + address.count)
        }

        private mutating func closingBracket(of open: Int) -> Int? {
            if closingBrackets == nil {
                var closing: [Int: Int] = [:], waiting: [Int] = [], isEscaped = false
                for (index, character) in text.enumerated() {
                    if isEscaped { isEscaped = false; continue }
                    if character == "\\" { isEscaped = true } else if character == "[" { waiting.append(index) } else if character == "]", let last = waiting.popLast() { closing[last] = index }
                }
                closingBrackets = closing
            }
            return closingBrackets?[open]
        }

        /// Where the target of a link ends. An address may contain parentheses in pairs, as many of
        /// Wikipedia do, and the title in quotes after it any.
        private mutating func endOfTarget(from start: Int) -> Int? {
            guard next(")", from: start) != nil else { return nil }
            var nested = 0
            var quote: Character?
            for index in start..<max(start, min(text.count, start + Self.longestTarget)) {
                let character = text[index]
                if let open = quote {
                    if character == open { quote = nil }
                } else if character == "\"" || character == "'" {
                    if index > start, text[index - 1].isWhitespace { quote = character }
                } else if character == "(" {
                    nested += 1
                } else if character == ")" {
                    if nested == 0 { return index }
                    nested -= 1
                }
            }
            return nil
        }

        private static func safeAddress(_ address: String) -> String? {
            guard let url = URL(string: address), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return RichTextDocument.escapeHTML(address)
        }
    }
}

private extension ClosedRange where Bound == Int {
    func clamp(_ value: Int) -> Int { Swift.min(Swift.max(value, lowerBound), upperBound) }
}
