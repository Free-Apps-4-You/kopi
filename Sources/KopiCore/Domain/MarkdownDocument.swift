import Foundation

/// Turns Markdown into HTML: headings, paragraphs, lists and check lists, quotes, code,
/// tables, rules, links and emphasis.
///
/// Markup inside the text is escaped and pictures become links, so nothing in it is ever run
/// or loaded from the network while it is shown.
public enum MarkdownDocument {
    public static func html(from markdown: String) -> String {
        var parser = BlockParser(lines: markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"))
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(style)</head><body>\(parser.parse())</body></html>"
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
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return (level, text.trimmingCharacters(in: .whitespaces))
    }

    // MARK: - Blocks

    private struct BlockParser {
        let lines: [String]
        var index = 0

        init(lines: [String]) { self.lines = lines }

        mutating func parse() -> String {
            var html = ""
            while index < lines.count {
                let line = lines[index]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { index += 1; continue }
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { html += code(fence: String(trimmed.prefix(3))); continue }
                if let heading = MarkdownDocument.heading(trimmed) {
                    html += "<h\(heading.level)>\(Inline.html(heading.text))</h\(heading.level)>"
                    index += 1
                    continue
                }
                if Self.isRule(trimmed) { html += "<hr>"; index += 1; continue }
                if trimmed.hasPrefix(">") { html += quote(); continue }
                if Self.marker(of: line) != nil { html += list(); continue }
                if let table = table() { html += table; continue }
                html += paragraph()
            }
            return html
        }

        private static func isRule(_ line: String) -> Bool {
            let marks = line.filter { !$0.isWhitespace }
            guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
            return marks.allSatisfy { $0 == first }
        }

        private mutating func code(fence: String) -> String {
            index += 1
            var body: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                body.append(lines[index])
                index += 1
            }
            index += 1
            return "<pre><code>\(RichTextDocument.escapeHTML(body.joined(separator: "\n")))</code></pre>"
        }

        private mutating func quote() -> String {
            var inner: [String] = []
            while index < lines.count {
                let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix(">") else { break }
                let content = trimmed.dropFirst()
                inner.append(String(content.first == " " ? content.dropFirst() : content))
                index += 1
            }
            var parser = BlockParser(lines: inner)
            return "<blockquote>\(parser.parse())</blockquote>"
        }

        private struct Marker {
            let indent: Int
            let isOrdered: Bool
            let text: String
        }

        private static func marker(of line: String) -> Marker? {
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let rest = line.drop { $0 == " " || $0 == "\t" }
            if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
                return Marker(indent: indent, isOrdered: false, text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
            }
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count) else { return nil }
            let after = rest.dropFirst(digits.count)
            guard let end = after.first, ".)".contains(end), after.dropFirst().first == " " else { return nil }
            return Marker(indent: indent, isOrdered: true, text: after.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }

        private mutating func list() -> String {
            guard index < lines.count, let first = Self.marker(of: lines[index]) else { return "" }
            let tag = first.isOrdered ? "ol" : "ul"
            var html = "<\(tag)>"
            while index < lines.count, let item = Self.marker(of: lines[index]), item.indent >= first.indent, item.isOrdered == first.isOrdered || item.indent > first.indent {
                if item.indent > first.indent + 1 {
                    // A deeper list belongs to the item before it.
                    html += list()
                    continue
                }
                index += 1
                html += "<li>\(Self.itemHTML(item.text))</li>"
            }
            return html + "</\(tag)>"
        }

        private static func itemHTML(_ text: String) -> String {
            for (mark, box) in [("[ ] ", "☐ "), ("[x] ", "☑ "), ("[X] ", "☑ ")] where text.hasPrefix(mark) {
                return box + Inline.html(String(text.dropFirst(mark.count)))
            }
            return Inline.html(text)
        }

        private static func cells(_ line: String) -> [String] {
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("|") { line.removeFirst() }
            if line.hasSuffix("|") { line.removeLast() }
            return line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }

        private mutating func table() -> String? {
            guard lines[index].contains("|"), index + 1 < lines.count else { return nil }
            let divider = Self.cells(lines[index + 1])
            guard lines[index + 1].contains("-"), divider.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) else { return nil }
            let head = Self.cells(lines[index])
            var html = "<table><tr>" + head.map { "<th>\(Inline.html($0))</th>" }.joined() + "</tr>"
            index += 2
            while index < lines.count, lines[index].contains("|"), !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                let row = Self.cells(lines[index])
                html += "<tr>" + head.indices.map { "<td>\(Inline.html($0 < row.count ? row[$0] : ""))</td>" }.joined() + "</tr>"
                index += 1
            }
            return html + "</table>"
        }

        private mutating func paragraph() -> String {
            var text: [String] = []
            while index < lines.count {
                let line = lines[index]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let startsBlock = trimmed.isEmpty || trimmed.hasPrefix("```") || trimmed.hasPrefix(">")
                    || MarkdownDocument.heading(trimmed) != nil || Self.isRule(trimmed) || Self.marker(of: line) != nil
                guard !startsBlock || text.isEmpty else { break }
                // Two spaces at the end ask for a line of its own.
                text.append(Inline.html(trimmed) + (line.hasSuffix("  ") ? "<br>" : ""))
                index += 1
            }
            return "<p>\(text.joined(separator: " "))</p>"
        }
    }

    // MARK: - Text

    private enum Inline {
        static func html(_ text: String) -> String { render(Array(text)) }

        private static let pairs: [(mark: [Character], tag: String)] = [
            (["*", "*"], "strong"), (["_", "_"], "strong"), (["~", "~"], "s"), (["*"], "em"), (["_"], "em")
        ]

        private static func render(_ text: [Character]) -> String {
            var html = ""
            var index = 0
            while index < text.count {
                let character = text[index]
                if character == "\\", index + 1 < text.count, text[index + 1].isPunctuation || text[index + 1].isSymbol {
                    html += escaped(text[index + 1])
                    index += 2
                    continue
                }
                if character == "`", let end = text[(index + 1)...].firstIndex(of: "`"), end > index + 1 {
                    html += "<code>\(RichTextDocument.escapeHTML(String(text[(index + 1)..<end])))</code>"
                    index = end + 1
                    continue
                }
                if let link = link(in: text, at: index) {
                    html += link.html
                    index = link.end
                    continue
                }
                if let emphasis = emphasis(in: text, at: index) {
                    html += emphasis.html
                    index = emphasis.end
                    continue
                }
                html += escaped(character)
                index += 1
            }
            return html
        }

        private static func escaped(_ character: Character) -> String { RichTextDocument.escapeHTML(String(character)) }

        private static func emphasis(in text: [Character], at start: Int) -> (html: String, end: Int)? {
            for (mark, tag) in pairs where text[start...].starts(with: mark) {
                let first = start + mark.count
                guard first < text.count, !text[first].isWhitespace else { continue }
                // An underscore inside a word, as in `snake_case`, is a letter of it.
                if mark[0] == "_", start > 0, text[start - 1].isLetter || text[start - 1].isNumber { continue }
                var end = first + 1
                while end + mark.count <= text.count {
                    if text[end...].starts(with: mark), !text[end - 1].isWhitespace {
                        let after = end + mark.count
                        let continuesWord = after < text.count && (text[after].isLetter || text[after].isNumber)
                        // A single mark does not end at the first half of a double one.
                        let isHalfOfDouble = mark.count == 1 && after < text.count && text[after] == mark[0]
                        if isHalfOfDouble { end += 2; continue }
                        // Of three marks in a row, the last two belong to the outer pair.
                        if mark.count == 2, after < text.count, text[after] == mark[0] { end += 1; continue }
                        if !(mark[0] == "_" && continuesWord) {
                            return ("<\(tag)>\(render(Array(text[first..<end])))</\(tag)>", after)
                        }
                    }
                    end += 1
                }
            }
            return nil
        }

        /// `[text](address)`, `![text](address)` and `<https://…>`. Only addresses that open a
        /// page or a mail become links.
        private static func link(in text: [Character], at start: Int) -> (html: String, end: Int)? {
            if text[start] == "<", let end = text[start...].firstIndex(of: ">") {
                let address = String(text[(start + 1)..<end])
                guard let href = safeAddress(address) else { return nil }
                return ("<a href=\"\(href)\">\(RichTextDocument.escapeHTML(address))</a>", end + 1)
            }
            let open = text[start] == "!" ? start + 1 : start
            guard open < text.count, text[open] == "[" else { return nil }
            var depth = 0
            var close = open
            while close < text.count {
                if text[close] == "[" { depth += 1 }
                if text[close] == "]" { depth -= 1; if depth == 0 { break } }
                close += 1
            }
            guard close + 1 < text.count, text[close + 1] == "(", let end = text[(close + 1)...].firstIndex(of: ")") else { return nil }
            let target = String(text[(close + 2)..<end]).split(separator: " ").first.map(String.init) ?? ""
            let label = render(Array(text[(open + 1)..<close]))
            guard let href = safeAddress(target) else { return (label, end + 1) }
            return ("<a href=\"\(href)\">\(label.isEmpty ? href : label)</a>", end + 1)
        }

        private static func safeAddress(_ address: String) -> String? {
            guard let url = URL(string: address), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return RichTextDocument.escapeHTML(address)
        }
    }
}
