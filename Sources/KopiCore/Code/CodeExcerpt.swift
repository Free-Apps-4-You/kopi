import Foundation

/// The beginning of a piece of code the way a card shows it: on its lines, which the ordinary
/// excerpt runs together, and moved to the left as far as it goes.
public struct CodeExcerpt: Sendable, Hashable {
    /// More than a card has room for.
    static let lineLimit = 12
    static let characterLimit = 600

    public let text: String
    public let highlight: CodeHighlight

    init(_ code: String, language: CodeLanguage) {
        text = Self.compact(code)
        highlight = CodeTokenizer.highlight(text, language: language)
    }

    /// Leaves out empty lines and the indentation all lines share, and halves wide indentation:
    /// a card is about thirty characters wide.
    static func compact(_ code: String) -> String {
        var lines: [(indentation: Int, text: Substring)] = []
        var length = 0
        for line in code.split(whereSeparator: \.isNewline) where length < characterLimit && lines.count < lineLimit {
            let text = line.drop { $0 == " " || $0 == "\t" }
            guard !text.isEmpty else { continue }
            let indentation = line[..<text.startIndex].reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            lines.append((indentation, text.prefix(characterLimit - length)))
            length += text.count
        }
        let shared = sharedIndentation(of: lines)
        let isWide = lines.allSatisfy { max(0, $0.indentation - shared).isMultiple(of: 4) }
        return lines.map { line in
            let indentation = max(0, line.indentation - shared)
            return String(repeating: " ", count: isWide ? indentation / 2 : indentation) + line.text.replacingOccurrences(of: "\t", with: " ")
        }
        .joined(separator: "\n")
    }

    private static func sharedIndentation(of lines: [(indentation: Int, text: Substring)]) -> Int {
        guard let first = lines.first, let second = lines.dropFirst().first else { return lines.first?.indentation ?? 0 }
        let others = lines.dropFirst().map(\.indentation).min() ?? 0
        guard first.indentation == 0, others > 0 else { return min(first.indentation, others) }
        // A selection usually begins behind the indentation of its first line, which then says
        // nothing. When that line opens what the others are in, they stay one step behind it.
        let isOpen = ":{([,=\\".contains(first.text.last { !$0.isWhitespace } ?? " ") || ".?|&".contains(second.text.first ?? " ")
        let isClosed = lines.dropFirst().contains { $0.indentation == others && "})]".contains($0.text.first ?? " ") }
        return isOpen && !isClosed ? max(0, others - (others.isMultiple(of: 4) ? 4 : 2)) : others
    }
}
