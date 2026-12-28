import Foundation

/// Decides whether clipboard text is source code.
///
/// The detector is deliberately conservative, because a card that is styled as code
/// when it is not is worse than a code fragment that stays plain: prose, notes, lists
/// and URL fragments must never be detected. Detection needs a code-specific signal —
/// a distinctive keyword, a brace pair, several operators, a code comment, a shell
/// variable, markup tags or an import line — plus enough evidence overall. Keywords or
/// operators alone are not enough: people write about `await`, and notes are full of
/// arrows. A known editor or terminal as the card's source app lowers the amount of
/// evidence required, but never removes the signal itself.
public struct CodeDetector: Sendable {
    /// Longest prefix of a text the detector looks at. The analysis is deterministic
    /// and bounded, so a pasted log or document costs the same as a snippet.
    public static let maximumAnalyzedLength = 2000
    public static let minimumLength = 6

    public init() {}

    /// The language `text` looks like, or `nil` when it should stay plain.
    public func detect(_ text: String, sourceApp: SourceAppInfo? = nil) -> CodeLanguage? {
        let beginning = text.prefix(Self.maximumAnalyzedLength)
        let sample = Sample(beginning)
        guard sample.bytes.count >= 2 else { return nil }
        if let language = Self.shebangLanguage(in: sample) { return language }
        if let language = Self.jsonLanguage(in: beginning, isCut: beginning.endIndex < text.endIndex) { return language }

        let signals = Signals(sample)
        if let language = signals.markupLanguage(in: sample) { return language }
        guard sample.bytes.count >= Self.minimumLength else { return nil }
        if signals.opensLikeSQL, SQLStatement.isValid(String(beginning)) { return .sql }
        if signals.bracePairs > 0, signals.isStyleSheet { return .css }

        let hasHint = Self.hasSourceHint(sourceApp)
        let total = signals.strong + signals.shaped + signals.neutral
        let enoughEvidence = hasHint ? total >= 2 : total >= 3 && signals.hasStructure
        let anchored = signals.strong >= 1 || signals.shaped >= 2
        guard enoughEvidence, anchored else { return nil }
        // C, Java, Rust, Go and PHP have no rules of their own here, and share words with those that do.
        guard !Self.otherLanguages.contains(where: sample.contains) else { return .generic }
        return Self.classify(signals)
    }

    /// Strongest signal first: a shebang names the interpreter, and a valid JSON
    /// document is not prose by any reading.
    private static func shebangLanguage(in sample: Sample) -> CodeLanguage? {
        guard sample.bytes.starts(with: "#!".utf8), let line = sample.lines.first else { return nil }
        let interpreter = String(decoding: sample.bytes[line], as: UTF8.self).lowercased()
        if interpreter.contains("python") { return .python }
        if interpreter.contains("swift") { return .swift }
        if interpreter.contains("node") || interpreter.contains("deno") { return .javascript }
        return .shell
    }

    private static func jsonLanguage(in beginning: Substring, isCut: Bool) -> CodeLanguage? {
        guard let first = beginning.first(where: { !$0.isWhitespace }), first == "{" || first == "[" else { return nil }
        let trimmed = beginning.trimmingCharacters(in: .whitespacesAndNewlines)
        // Of a long document only the beginning is here.
        if isCut { return JSONBeginning.isValid(trimmed) ? .json : nil }
        guard trimmed.last == (first == "{" ? "}" : "]"), trimmed.count >= 2 else { return nil }
        guard (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed])) != nil else {
            return nil
        }
        return .json
    }

    /// Editor and terminal bundle identifiers, exact or by prefix, that let weak
    /// evidence pass.
    static func hasSourceHint(_ sourceApp: SourceAppInfo?) -> Bool {
        guard let identifier = sourceApp?.bundleIdentifier else { return false }
        if editorBundleIdentifiers.contains(identifier) { return true }
        return editorBundleIdentifierPrefixes.contains { identifier.hasPrefix($0) }
    }

    private static let editorBundleIdentifiers: Set<String> = [
        "com.apple.dt.Xcode",
        "com.apple.Terminal",
        "com.apple.ScriptEditor2",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.google.android.studio",
        "com.sublimetext.4",
        "com.sublimetext.3",
        "com.panic.Nova",
        "com.macromates.TextMate",
        "com.github.atom",
        "dev.zed.Zed",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "org.gnu.Emacs"
    ]

    private static let editorBundleIdentifierPrefixes = [
        "com.jetbrains.",
        "com.todesktop."
    ]

    // MARK: - Classifying

    private static let otherLanguages: [StaticString] = [
        "#include", "#define ", "std::", "int main(", "void main(", "printf(\"", "using namespace ", "public class ", "public static void ",
        "private int ", "private String ", "System.out.", "Console.Write", "println!(", "let mut ", "pub fn ", "fn main(", "&mut ",
        "package main", " := ", "fmt.Print", "<?php"
    ]

    private static func classify(_ signals: Signals) -> CodeLanguage {
        let swift = signals.score(
            strong: ["func", "guard", "protocol", "extension", "throws", "mutating", "deinit", "typealias", "associatedtype"],
            common: ["struct", "enum", "self", "nil", "some", "any", "override", "convenience", "required", "lazy", "unowned", "indirect"]
        ) + (signals.uppercaseImportLines > 0 ? 2 : 0) + (signals.attributeCount > 0 ? 2 : 0) + (signals.arrowCount > 0 ? 2 : 0) + (signals.closureArguments > 0 ? 4 : 0)
        let python = signals.score(
            strong: ["def", "elif", "lambda", "except", "nonlocal", "none"],
            common: ["self", "pass", "raise", "assert", "yield", "with", "print", "range", "len", "global", "async", "await", "true", "false"]
        ) + (signals.hashCommentLines > 0 ? 1 : 0) + (signals.indentedAfterColon ? signals.bracePairs == 0 ? 4 : 1 : 0)
        let shell = signals.score(
            strong: ["fi", "esac", "done", "then", "echo", "sudo", "chmod", "grep", "awk", "sed", "curl", "mkdir", "export", "local", "readonly", "unset", "source"],
            common: ["do", "case", "while", "if", "for", "exit", "function"]
        ) + (signals.dollarVariables > 0 ? 3 : 0)
        let typescript = signals.score(
            strong: ["interface", "implements", "declare", "namespace", "readonly"],
            common: ["type", "enum", "public", "private", "protected", "abstract"]
        ) + (signals.typeAnnotationCount > 0 ? 2 : 0)
        let javascript = signals.score(
            strong: ["function", "const", "async", "await", "typeof", "instanceof", "console", "require", "module", "exports", "undefined", "document", "window", "super", "extends"],
            common: ["let", "var", "return", "if", "else", "for", "while", "do", "switch", "case", "break", "continue", "try", "catch", "finally", "throw", "import", "export", "from", "of", "in", "true", "false", "null", "this", "class", "new", "delete", "void", "yield"]
        )

        var best: (language: CodeLanguage, score: Int, priority: Int) = (.generic, 0, 0)
        let candidates: [(CodeLanguage, Int, Int)] = [
            (.shell, shell, 5),
            (.python, python, 4),
            (.swift, swift, 3),
            (.typescript, typescript, 2),
            (.javascript, javascript, 1)
        ]
        for candidate in candidates {
            if candidate.1 > best.score || (candidate.1 == best.score && candidate.1 > 0 && candidate.2 > best.priority) {
                best = (candidate.0, candidate.1, candidate.2)
            }
        }
        return best.score > 0 ? best.language : .generic
    }
}

// MARK: - Sample

/// The beginning of a text as one byte per character, which is all the shape of it takes and
/// many times faster to go through. Letters of other scripts stand in as `x` and `X`.
private struct Sample {
    let bytes: [UInt8]
    let lines: [Range<Int>]

    init(_ text: Substring) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            // Windows ends its lines with two characters.
            case 0x0D: bytes.append(0x0A)
            case 0x0A where bytes.last == 0x0A && text.utf8.contains(0x0D): break
            case 0..<0x80: bytes.append(UInt8(scalar.value))
            default:
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .titlecaseLetter: bytes.append(UInt8(ascii: "X"))
                case .lowercaseLetter, .modifierLetter, .otherLetter: bytes.append(UInt8(ascii: "x"))
                case .decimalNumber, .letterNumber, .otherNumber: bytes.append(UInt8(ascii: "0"))
                case .nonspacingMark, .spacingMark, .enclosingMark, .format: break
                case .spaceSeparator, .lineSeparator, .paragraphSeparator: bytes.append(0x20)
                default: bytes.append(0x01)
                }
            }
        }
        self.bytes = bytes
        var lines: [Range<Int>] = []
        var start = 0
        for index in bytes.indices where bytes[index] == 0x0A {
            lines.append(start..<index)
            start = index + 1
        }
        lines.append(start..<bytes.count)
        self.lines = lines
    }

    func contains(_ text: StaticString) -> Bool {
        bytes.withUnsafeBytes { memmem($0.baseAddress, $0.count, text.utf8Start, text.utf8CodeUnitCount) != nil }
    }
}

private extension UInt8 {
    var isLetter: Bool { (0x61...0x7A).contains(self | 0x20) }
    var isUppercase: Bool { (0x41...0x5A).contains(self) }
    var isLowercase: Bool { (0x61...0x7A).contains(self) }
    var isDigit: Bool { (0x30...0x39).contains(self) }
    var isWord: Bool { isLetter || isDigit || self == UInt8(ascii: "_") }
    var isBlank: Bool { self == 0x20 || self == 0x09 }
    var startsIdentifier: Bool { isLetter || self == UInt8(ascii: "_") || self == UInt8(ascii: "$") }
}

// MARK: - Signals

/// The counters one sample is judged by: code-specific signals ("strong"), signals
/// that only code shapes use ("shaped") and neutral layout signals ("neutral").
private struct Signals {
    private(set) var wordCounts: [String: Int] = [:]
    private(set) var bracePairs = 0
    private(set) var semicolonLines = 0
    private(set) var indentationRuns = 0
    private(set) var indentedAfterColon = false
    private(set) var operatorKinds = Set<UInt16>()
    private(set) var arrowCount = 0
    private(set) var attributeCount = 0
    private(set) var distinctiveKeywords = Set<String>()
    private(set) var codeCommentLines = 0
    private(set) var hashCommentLines = 0
    private(set) var dollarVariables = 0
    /// `$0` in the closures of Swift.
    private(set) var closureArguments = 0
    private(set) var assignmentLines = 0
    private(set) var tagCount = 0
    private(set) var closingTagCount = 0
    private(set) var tagNames = Set<String>()
    private(set) var importLines = 0
    private(set) var uppercaseImportLines = 0
    private(set) var statementLines = 0
    private(set) var typeAnnotationCount = 0
    private(set) var calls = 0
    private(set) var opensLikeSQL = false

    private let bytes: [UInt8]

    init(_ sample: Sample) {
        bytes = sample.bytes
        countSymbols()
        for (offset, line) in sample.lines.enumerated() { read(line, at: offset, of: sample.lines) }
    }

    // MARK: Symbols

    /// One pass over the characters collects the symbols; the lines are looked at one by one
    /// afterwards for layout and words.
    private mutating func countSymbols() {
        var openBraces = 0, closeBraces = 0, index = 0
        while index < bytes.count {
            let next = byte(index + 1)
            switch bytes[index] {
            case UInt8(ascii: "{"): openBraces += 1
            case UInt8(ascii: "}"): closeBraces += 1
            case UInt8(ascii: "$"):
                if next == UInt8(ascii: "0"), !byte(index + 2).isWord, !byte(index - 1).isWord, openBraces > closeBraces {
                    closureArguments += 1
                } else if isVariable(at: index) {
                    dollarVariables += 1
                }
            case UInt8(ascii: "<"):
                if !byte(index - 1).isWord, next.isLetter || next == UInt8(ascii: "/"), let tag = tag(at: index) {
                    tagCount += 1
                    if tag.isClosing { closingTagCount += 1 }
                    tagNames.insert(tag.name)
                    index = tag.end
                    continue
                }
                countOperator(at: index)
            case UInt8(ascii: "@"):
                if next.startsIdentifier { attributeCount += 1 }
            case UInt8(ascii: ":"):
                if isTypeAnnotation(at: index) { typeAnnotationCount += 1 }
                countOperator(at: index)
            case UInt8(ascii: "("), UInt8(ascii: "["):
                if isCall(at: index) { calls += 1 }
            case UInt8(ascii: "-"), UInt8(ascii: "="), UInt8(ascii: "!"), UInt8(ascii: ">"), UInt8(ascii: "&"), UInt8(ascii: "|"),
                 UInt8(ascii: "+"), UInt8(ascii: "*"), UInt8(ascii: "/"), UInt8(ascii: "%"), UInt8(ascii: "?"):
                countOperator(at: index)
            default: break
            }
            index += 1
        }
        bracePairs = min(openBraces, closeBraces)
    }

    private func byte(_ index: Int) -> UInt8 { bytes.indices.contains(index) ? bytes[index] : 0 }

    private static let operators: Set<UInt16> = Set(["->", "=>", "==", "!=", "<=", ">=", "&&", "||", "+=", "-=", "*=", "/=", "%=", "??", "?.", "::", "++", "--", "|="].map(pair))
    private static func pair(_ text: String) -> UInt16 { text.utf8.reduce(0) { $0 << 8 | UInt16($1) } }
    private static let arrow = pair("->"), fatArrow = pair("=>"), dashes = pair("--"), pluses = pair("++")

    private mutating func countOperator(at index: Int) {
        let kind = UInt16(bytes[index]) << 8 | UInt16(byte(index + 1))
        if kind == Self.arrow || kind == Self.fatArrow {
            operatorKinds.insert(Self.arrow)
            arrowCount += 1
        } else if kind == Self.dashes || kind == Self.pluses {
            // `--` between two words is a dash.
            if byte(index - 1).isWord || byte(index + 2).isWord { operatorKinds.insert(kind) }
        } else if Self.operators.contains(kind) {
            operatorKinds.insert(kind)
        } else if bytes[index] == UInt8(ascii: "|"), byte(index - 1) != UInt8(ascii: "|") {
            operatorKinds.insert(UInt16(UInt8(ascii: "|")))
        }
    }

    /// Whether `$` begins a variable of a shell rather than a price or a share: `$name`,
    /// `${name}`, `$(command)`, and `"$1"`, which scripts put into quotes.
    private func isVariable(at index: Int) -> Bool {
        guard !byte(index - 1).isWord else { return false }
        let next = byte(index + 1)
        if next == UInt8(ascii: "{") || next == UInt8(ascii: "(") { return true }
        if next.isDigit { return byte(index - 1) == UInt8(ascii: "\"") }
        guard next.startsIdentifier else { return false }
        let name = word(at: index + 1)
        let isShare = name.count <= 5 && name.allSatisfy(\.isUppercase)
        return !isShare || Self.environmentVariables.contains(String(decoding: name, as: UTF8.self))
    }

    private static let environmentVariables: Set<String> = ["HOME", "PATH", "USER", "SHELL", "PWD", "LANG", "TERM", "HOST", "PS1", "IFS", "CI"]

    /// Whether a bracket belongs to the word before it, as in `print(` or `items[`. "Item(s)" and
    /// "earlier work[1]" are spelling and a footnote.
    private func isCall(at index: Int) -> Bool {
        let next = byte(index + 1)
        guard byte(index - 1).isWord, next != 0, !next.isBlank else { return false }
        if bytes[index] == UInt8(ascii: "[") { return !next.isDigit }
        return !(next.isLowercase && byte(index + 2) == UInt8(ascii: ")") && byte(index + 3) != UInt8(ascii: ".") && [UInt8(ascii: "s"), UInt8(ascii: "n"), UInt8(ascii: "e")].contains(next))
    }

    private func word(at start: Int) -> ArraySlice<UInt8> {
        bytes[min(start, bytes.count)...].prefix { $0.isWord }
    }

    /// `target: Type` annotations with a lowercase target, the shape that tells
    /// TypeScript from JavaScript without tripping over "Note: The …".
    private func isTypeAnnotation(at index: Int) -> Bool {
        var start = index + 1
        while byte(start) == 0x20 { start += 1 }
        let type = word(at: start)
        guard type.count >= 2, type.first?.isUppercase == true || Self.typeWords.contains(String(decoding: type, as: UTF8.self)) else { return false }
        var target = index - 1
        while byte(target) == 0x20 { target -= 1 }
        guard byte(target).isWord else { return false }
        while byte(target - 1).isWord { target -= 1 }
        return bytes[target].isLowercase || bytes[target] == UInt8(ascii: "_")
    }

    private static let typeWords: Set<String> = [
        "string", "number", "boolean", "void", "any", "unknown", "never", "object", "int", "double", "float", "bool"
    ]

    /// One tag, from `<` to the closing `>`, with its name and whether it closes another.
    private func tag(at start: Int) -> (end: Int, name: String, isClosing: Bool)? {
        let isClosing = byte(start + 1) == UInt8(ascii: "/")
        let nameStart = start + (isClosing ? 2 : 1)
        var cursor = nameStart
        while byte(cursor).isLetter || byte(cursor).isDigit || "-:.".utf8.contains(byte(cursor)) { cursor += 1 }
        guard cursor > nameStart, cursor < bytes.count, bytes[cursor].isBlank || bytes[cursor] == 0x0A || ">/".utf8.contains(bytes[cursor]) else { return nil }
        let name = String(decoding: bytes[nameStart..<cursor], as: UTF8.self).lowercased()
        while cursor < bytes.count, bytes[cursor] != UInt8(ascii: ">") {
            if "\"'".utf8.contains(bytes[cursor]) {
                let quote = bytes[cursor]
                cursor += 1
                while cursor < bytes.count, bytes[cursor] != quote, bytes[cursor] != 0x0A { cursor += 1 }
            }
            cursor += 1
        }
        return cursor < bytes.count ? (cursor + 1, name, isClosing) : nil
    }

    // MARK: Lines

    private mutating func read(_ whole: Range<Int>, at offset: Int, of lines: [Range<Int>]) {
        guard let start = bytes[whole].firstIndex(where: { !$0.isBlank }), let last = bytes[whole].lastIndex(where: { !$0.isBlank }) else { return }
        let line = start...last
        let isIndented = bytes[whole.lowerBound] == 0x09 || start - whole.lowerBound >= 2
        if wordCounts.isEmpty { opensLikeSQL = Self.queryWords.contains(String(decoding: word(at: start), as: UTF8.self).lowercased()) || (bytes[start] == UInt8(ascii: "-") && byte(start + 1) == UInt8(ascii: "-")) }
        countWords(in: line)
        // One in the middle of a line is as common in a sentence.
        if bytes[last] == UInt8(ascii: ";") { semicolonLines += 1 }
        if isIndented, offset > 0 { indentationRuns += 1 }
        if starts("//", at: start) || starts("/*", at: start) || starts("<!--", at: start) {
            codeCommentLines += 1
        } else if bytes[start] == UInt8(ascii: "#"), !["#!", "#include", "#import", "#define", "#pragma"].contains(where: { starts($0, at: start) }) {
            hashCommentLines += 1
        }
        countImport(in: line)
        if hasAssignment(in: line) { assignmentLines += 1 }
        if bytes[last] == UInt8(ascii: ":"), let next = lines.dropFirst(offset + 1).first(where: { bytes[$0].contains { !$0.isBlank } }),
           bytes[next.lowerBound] == 0x09 || (byte(next.lowerBound) == 0x20 && byte(next.lowerBound + 1) == 0x20) { indentedAfterColon = true }
        if looksLikeStatement(line, isIndented: isIndented) { statementLines += 1 }
    }

    private static let queryWords: Set<String> = ["select", "insert", "update", "delete", "create", "alter", "drop", "with"]

    private func starts(_ text: String, at index: Int) -> Bool { bytes[index...].starts(with: text.utf8) }

    private mutating func countWords(in line: ClosedRange<Int>) {
        var index = line.lowerBound
        while index <= line.upperBound {
            guard bytes[index].isWord else { index += 1; continue }
            let word = word(at: index)
            let text = String(decoding: word, as: UTF8.self)
            wordCounts[text.lowercased(), default: 0] += 1
            // In a sentence a keyword is followed by punctuation, is part of a compound or
            // begins with a capital.
            if Self.distinctive.contains(text), !".,!?-/)'`".utf8.contains(byte(word.endIndex)), !"-/'`".utf8.contains(byte(index - 1)) {
                distinctiveKeywords.insert(text)
            }
            index = word.endIndex
        }
    }

    /// A line that brings in a module. "From Anna", "use the blue one" and "import duties are high"
    /// begin with the same words.
    private mutating func countImport(in line: ClosedRange<Int>) {
        if starts("#include", at: line.lowerBound) || starts("#import", at: line.lowerBound) { importLines += 1; return }
        guard ["import ", "from ", "using ", "use ", "package "].contains(where: { starts($0, at: line.lowerBound) }) else { return }
        let words = bytes[line].split(whereSeparator: \.isBlank).map { String(decoding: $0, as: UTF8.self) }
        guard words.count >= 2, let last = bytes[line].last else { return }
        let isShort = words.count == 2 && !".!?,".utf8.contains(last)
        let isImport = switch words[0] {
        case "import": isShort || words.contains("as") || (words.contains("from") && bytes[line].contains { "\"'".utf8.contains($0) }) || "{*\"'(".contains(words[1].prefix(1))
        case "from": words.contains("import")
        case "using", "use": last == UInt8(ascii: ";") && words.count <= 4
        default: isShort
        }
        guard isImport else { return }
        importLines += 1
        // `import Foundation`: a capitalised module without a `from`, which is how Swift does it
        // and JavaScript does not.
        if words[0] == "import", words[1].first?.isUppercase == true, !words.contains("from") { uppercaseImportLines += 1 }
    }

    /// `x = value` without `==`, `<=`, `+=` and friends, with or without spaces.
    private func hasAssignment(in line: ClosedRange<Int>) -> Bool {
        line.contains { index in
            guard bytes[index] == UInt8(ascii: "=") else { return false }
            var before = index - 1, after = index + 1
            while before > line.lowerBound, bytes[before].isBlank { before -= 1 }
            while after < line.upperBound, bytes[after].isBlank { after += 1 }
            return before >= line.lowerBound && bytes[before].isWord && after <= line.upperBound && bytes[after] != UInt8(ascii: "=")
        }
    }

    /// A statement-shaped line: it opens with a lowercase keyword and goes on the way code does.
    /// A list may well say "for Anna (my sister)" or "if needed:".
    private func looksLikeStatement(_ line: ClosedRange<Int>, isIndented: Bool) -> Bool {
        let first = word(at: line.lowerBound)
        guard !first.isEmpty, bytes[line.lowerBound].isLowercase, !".,-/'!?".utf8.contains(byte(first.endIndex)) else { return false }
        let keyword = String(decoding: first, as: UTF8.self)
        guard Self.statementKeywords.contains(keyword) else { return false }
        let rest = bytes[min(first.endIndex, line.upperBound + 1)..<(line.upperBound + 1)]
        let last = bytes[line.upperBound]
        if last == UInt8(ascii: "{") || last == UInt8(ascii: ";") || rest.contains(UInt8(ascii: "=")) { return true }
        if rest.indices.contains(where: { (bytes[$0] == UInt8(ascii: "(") || bytes[$0] == UInt8(ascii: "[")) && isCall(at: $0) }) { return true }
        let words = rest.split(separator: 0x20)
        switch keyword {
        case "if", "while", "switch", "catch":
            if words.first?.first == UInt8(ascii: "("), last == UInt8(ascii: ")") { return true }
        case "let", "var", "const", "static", "public", "private", "protected", "internal":
            // `var name: String`
            if (2...5).contains(words.count), words.dropLast().contains(where: { $0.last == UInt8(ascii: ":") }) { return true }
        default: break
        }
        if last == UInt8(ascii: ":") {
            if keyword == "for" { return words.contains { $0.elementsEqual("in".utf8) } }
            if keyword == "if" || keyword == "while" || keyword == "elif" { return rest.contains { "<>.\"'".utf8.contains($0) } || words.count == 1 && isIndented }
            return rest.count == 1 && ["else", "try", "finally", "default"].contains(keyword)
        }
        // `return a + b`, and `return x` or `pass` inside of something.
        guard ["return", "yield", "raise", "throw", "pass", "break", "continue", "fi", "done", "esac"].contains(keyword) else { return false }
        return rest.contains { "+*<>&|\"'{".utf8.contains($0) } || (isIndented && words.count <= 1)
    }

    // MARK: Style sheets

    /// A selector with at least one property that style sheets have in its braces.
    var isStyleSheet: Bool {
        guard let start = bytes.firstIndex(where: { $0 > 0x20 }),
              !["interface", "type", "struct", "enum", "class", "const", "let", "var", "export", "function", "func", "return", "if"].contains(String(decoding: word(at: start), as: UTF8.self))
        else { return false }
        return bytes.indices.contains { index in
            guard bytes[index] == UInt8(ascii: "{") else { return false }
            var before = index - 1, name = index + 1
            while byte(before).isBlank || byte(before) == 0x0A { before -= 1 }
            guard byte(before).isWord || "])*".utf8.contains(byte(before)) else { return false }
            while byte(name).isBlank || byte(name) == 0x0A { name += 1 }
            var end = name
            while byte(end).isLowercase || byte(end) == UInt8(ascii: "-") { end += 1 }
            var colon = end
            while byte(colon).isBlank { colon += 1 }
            guard end > name, byte(colon) == UInt8(ascii: ":") else { return false }
            let property = String(decoding: bytes[name..<end], as: UTF8.self)
            guard property.hasPrefix("--") || property.hasPrefix("-webkit-") || Self.styleProperties.contains(String(property.prefix { $0 != "-" })) else { return false }
            return bytes[colon...].first { ";{}".utf8.contains($0) } != UInt8(ascii: "{")
        }
    }

    /// The first words of common properties: `margin` stands for `margin-top` too.
    private static let styleProperties: Set<String> = [
        "align", "animation", "background", "border", "bottom", "box", "color", "content", "cursor", "display", "fill", "flex",
        "float", "font", "gap", "grid", "height", "justify", "left", "letter", "line", "list", "margin", "max", "min", "object",
        "opacity", "outline", "overflow", "padding", "pointer", "position", "right", "text", "top", "transform", "transition",
        "vertical", "visibility", "white", "width", "z"
    ]

    // MARK: Scores

    /// Something only the layout or the punctuation of code explains.
    var hasStructure: Bool {
        let others = [calls, bracePairs, semicolonLines, codeCommentLines, hashCommentLines, dollarVariables, closureArguments, assignmentLines, tagCount, importLines, statementLines]
        let hasOthers = others.contains { $0 > 0 }
        return hasOthers || (!distinctiveKeywords.isEmpty && !operatorKinds.isEmpty)
    }

    /// Points for having something once, twice and more often.
    private static func points(_ count: Int, _ one: Int, _ two: Int, _ more: Int) -> Int {
        switch count {
        case 0: 0
        case 1: one
        case 2: two
        default: more
        }
    }

    var strong: Int {
        Self.points(distinctiveKeywords.count, 1, 2, 3) + Self.points(bracePairs, 1, 2, 2) + Self.points(operatorKinds.count, 1, 2, 3)
            + Self.points(codeCommentLines, 2, 2, 2) + Self.points(dollarVariables, 2, 3, 3) + Self.points(tagCount, 0, 2, tagCount > 3 ? 3 : 2)
            + Self.points(importLines, 2, 2, 2) + Self.points(calls, 1, 1, 1) + Self.points(closureArguments, 2, 2, 2)
    }

    var shaped: Int {
        Self.points(statementLines, 2, 3, 3) + (indentedAfterColon ? 1 : 0) + Self.points(hashCommentLines, 1, 1, 1) + Self.points(assignmentLines, 1, 1, 1)
    }

    var neutral: Int {
        Self.points(semicolonLines, 1, 2, 2) + Self.points(indentationRuns, 1, 2, 2)
    }

    /// Markup, when the sample reads as a document rather than a comparison: at least
    /// two tags, with a closing tag, a known element or a doctype to anchor them.
    func markupLanguage(in sample: Sample) -> CodeLanguage? {
        guard tagCount >= 2 else { return nil }
        if sample.contains("<?xml") { return .xml }
        let known = tagNames.contains { Self.htmlElements.contains($0) } || sample.contains("<!DOCTYPE")
        guard closingTagCount >= 1 || known else { return nil }
        // Components inside a script are part of the script.
        if statementLines > 0, importLines > 0 || distinctiveKeywords.contains("const") { return nil }
        return known ? .html : .xml
    }

    func score(strong: Set<String>, common: Set<String>) -> Int {
        var score = 0
        for word in strong {
            let count = wordCounts[word] ?? 0
            if count > 0 { score += 3 + min(count - 1, 2) }
        }
        for word in common {
            let count = wordCounts[word] ?? 0
            if count > 0 { score += min(count, 2) }
        }
        return score
    }

    // MARK: Words

    /// Keywords that essentially never appear in running prose, per language family.
    /// Words English uses too — "guard", "protocol", "source", "local", "done", "pub" —
    /// are deliberately absent: they still count when classifying a text the detector
    /// has already accepted, but never what makes it code.
    private static let distinctive: Set<String> = [
        "func", "mutating", "deinit", "typealias", "associatedtype", "fileprivate", "rethrows",
        "struct", "enum",
        "def", "elif", "nonlocal", "lambda",
        "fi", "esac", "chmod", "grep", "awk", "sed", "mkdir", "readonly", "unset", "sudo", "echo",
        "const", "typeof", "instanceof", "namespace", "undefined", "async", "await",
        "typedef", "sizeof", "goto", "fn", "impl", "mut"
    ]

    /// Words that are keywords as the first token of a statement; the line shape then
    /// decides whether the line is code. Prose sentences keep their capitalised first
    /// word, which is what keeps "If you can, please" out of the code lines.
    private static let statementKeywords: Set<String> = [
        "if", "else", "elif", "for", "while", "repeat", "switch", "case", "default", "return", "break", "continue",
        "func", "def", "function", "class", "struct", "enum", "protocol", "extension", "interface", "impl",
        "import", "from", "use", "package", "using", "require",
        "let", "var", "const", "static", "final", "public", "private", "protected", "internal",
        "async", "await", "try", "catch", "finally", "throw", "throws", "defer", "guard", "yield",
        "lambda", "with", "raise", "assert", "pass", "global", "nonlocal",
        "print", "range", "len", "echo", "sudo", "export", "local", "source", "printf",
        "do", "then", "fi", "done", "esac"
    ]

    /// Elements that read as HTML rather than XML or a generic tag.
    private static let htmlElements: Set<String> = [
        "html", "head", "body", "div", "span", "p", "a", "img", "br", "ul", "ol", "li", "table", "tr", "td", "th",
        "h1", "h2", "h3", "h4", "h5", "h6", "button", "form", "input", "script", "style", "section", "article",
        "nav", "footer", "header", "meta", "link", "title", "strong", "em", "code", "pre", "blockquote", "main", "aside"
    ]
}
