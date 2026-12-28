import Foundation

/// Reads the text out of copied markup, the way the page showed it.
///
/// White space of the source is only layout, blocks stand on lines of their own, the cells of
/// a table keep their columns, and nothing of the markup itself is left. It goes through the
/// bytes once, whatever they are: a page can put anything on the clipboard.
struct HTMLTextScanner {
    private let bytes: [UInt8]
    private var index = 0
    private var output: [UInt8] = []
    /// Where the current line, or the current cell, began in the output.
    private var lineStart = 0
    /// What has to come before further text, if there is any.
    private var needsBreak = false
    private var needsSpace = false
    private var tables: [Table] = []
    private var layouts: [Layout] = []
    /// Marks that do not occur any more, so nothing looks for them twice.
    private var missingMarks: Set<UInt8> = []

    private struct Table {
        var isInRow = false
        var isInCell = false
        var cellCount = 0
        /// Length of the output where the open cell began.
        var cellStart = 0
    }

    /// An open element that decides whether white space counts, as `pre` does.
    private struct Layout {
        let name: String
        let preservesSpace: Bool
        /// How many elements of the same name are open since.
        var depth = 1
    }

    init(_ html: String) {
        bytes = Array(html.utf8)
        output.reserveCapacity(bytes.count / 4)
    }

    /// How much of the markup was not read.
    var rest: Int { bytes.count - index }

    /// The text in UTF-8, up to the word that reaches `limit`.
    mutating func text(limit: Int = .max) -> [UInt8] {
        while index < bytes.count, output.count < limit {
            switch bytes[index] {
            case UInt8(ascii: "<"): readMarkup()
            case UInt8(ascii: "&"): readEntity()
            case let byte where Self.isSpace(byte): readSpace(byte)
            // A space that keeps two words together is still a space.
            case 0xC2 where index + 1 < bytes.count && bytes[index + 1] == 0xA0:
                append(CollectionOfOne(0x20))
                index += 2
            default:
                let start = index
                repeat { index += 1 } while index < bytes.count && !Self.endsRun(bytes[index])
                append(bytes[start..<index])
            }
        }
        return output
    }

    // MARK: - Output

    private mutating func append(_ text: some Collection<UInt8>) {
        if needsBreak { newLine() } else if needsSpace { output.append(0x20) }
        needsSpace = false
        output.append(contentsOf: text)
    }

    private mutating func newLine() {
        output.append(0x0A)
        beginLine()
    }

    private mutating func beginLine() {
        lineStart = output.count
        needsBreak = false
        needsSpace = false
    }

    /// `br`, or the end of a line in `pre`.
    private mutating func lineBreak() {
        if needsBreak { newLine() }
        newLine()
    }

    /// The edge of a block. Several of them in a row are one new line.
    private mutating func blockEdge() {
        needsSpace = false
        if output.count > lineStart { needsBreak = true }
    }

    private mutating func readSpace(_ byte: UInt8) {
        index += 1
        // What stands between the cells is the layout of the markup, not content.
        if let table = tables.last, !table.isInCell { return }
        appendSpace(byte)
    }

    private mutating func appendSpace(_ byte: UInt8) {
        guard layouts.last?.preservesSpace == true else {
            if output.count > lineStart, !needsBreak { needsSpace = true }
            return
        }
        switch byte {
        case 0x0A: lineBreak()
        case 0x0D:
            if index < bytes.count, bytes[index] == 0x0A { index += 1 }
            lineBreak()
        default: append(CollectionOfOne(byte))
        }
    }

    // MARK: - Markup

    private mutating func readMarkup() {
        let next = index + 1 < bytes.count ? bytes[index + 1] : 0
        let isClosing = next == UInt8(ascii: "/")
        let nameStart = index + (isClosing ? 2 : 1)
        if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") { return skipDeclaration() }
        guard nameStart < bytes.count, Self.isLetter(bytes[nameStart]) else {
            // Not markup, as in "a < b".
            append(CollectionOfOne(bytes[index]))
            index += 1
            return
        }
        var nameEnd = nameStart
        while nameEnd < bytes.count, !Self.isSpace(bytes[nameEnd]), bytes[nameEnd] != UInt8(ascii: "/"), bytes[nameEnd] != UInt8(ascii: ">") { nameEnd += 1 }
        let name = lowercased(nameStart..<nameEnd)
        let end = endOfTag(from: nameEnd)
        index = min(end + 1, bytes.count)
        read(tag: name, isClosing: isClosing, attributes: nameEnd..<end)
    }

    private mutating func read(tag name: String, isClosing: Bool, attributes: Range<Int>) {
        if !isClosing, Self.elementsWithoutText.contains(name) { return skipContents(of: name) }
        trackLayout(name, isClosing: isClosing, attributes: attributes)
        if readTable(name, isClosing: isClosing) { return }
        if name == "br" {
            lineBreak()
        } else if Self.blocks.contains(name) {
            blockEdge()
            // The line break after `<pre>` belongs to the markup.
            if name == "pre", !isClosing {
                if index < bytes.count, bytes[index] == 0x0D { index += 1 }
                if index < bytes.count, bytes[index] == 0x0A { index += 1 }
            }
        }
    }

    /// Comments, document types and conditions. A comment goes on until it is closed, whatever
    /// markup it mentions; one that never is ends like any other tag.
    private mutating func skipDeclaration() {
        let isComment = index + 3 < bytes.count && bytes[index + 2] == UInt8(ascii: "-") && bytes[index + 3] == UInt8(ascii: "-")
        if isComment, !missingMarks.contains(UInt8(ascii: "-")) {
            // `<!-->` is a whole comment.
            var position = index + 2
            while position + 2 < bytes.count {
                if bytes[position] == UInt8(ascii: "-"), bytes[position + 1] == UInt8(ascii: "-"), bytes[position + 2] == UInt8(ascii: ">") {
                    index = position + 3
                    return
                }
                position += 1
            }
            missingMarks.insert(UInt8(ascii: "-"))
        }
        while index < bytes.count, bytes[index] != UInt8(ascii: ">") { index += 1 }
        index = min(index + 1, bytes.count)
    }

    /// Position of the `>` that closes a tag. Those inside a quoted value do not.
    private mutating func endOfTag(from start: Int) -> Int {
        var position = start
        var expectsValue = false
        while position < bytes.count {
            let byte = bytes[position]
            if byte == UInt8(ascii: ">") { return position }
            if byte == UInt8(ascii: "=") {
                expectsValue = true
            } else if !Self.isSpace(byte) {
                if expectsValue, byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'"), let close = closingQuote(byte, after: position) { position = close }
                expectsValue = false
            }
            position += 1
        }
        return position
    }

    private mutating func closingQuote(_ quote: UInt8, after position: Int) -> Int? {
        guard !missingMarks.contains(quote) else { return nil }
        if let close = bytes[(position + 1)...].firstIndex(of: quote) { return close }
        missingMarks.insert(quote)
        return nil
    }

    /// Goes to the closing tag of an element whose contents are not text.
    private mutating func skipContents(of name: String) {
        let closing = Array("</\(name)".utf8)
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<"), matches(closing, at: index) { return }
            index += 1
        }
    }

    // MARK: - White space

    /// Follows the elements that say whether white space counts, by name or by style.
    private mutating func trackLayout(_ name: String, isClosing: Bool, attributes: Range<Int>) {
        if isClosing {
            guard let position = layouts.lastIndex(where: { $0.name == name }) else { return }
            layouts[position].depth -= 1
            if layouts[position].depth == 0 { layouts.removeSubrange(position...) }
            return
        }
        guard !Self.elementsWithoutEnd.contains(name) else { return }
        let preserves = preservesSpace(attributes) ?? (name == "pre" || name == "textarea" ? true : nil)
        if let preserves, preserves != (layouts.last?.preservesSpace ?? false), layouts.count < 32 {
            layouts.append(Layout(name: name, preservesSpace: preserves))
        } else if let position = layouts.lastIndex(where: { $0.name == name }) {
            layouts[position].depth += 1
        }
    }

    /// What `white-space` or `white-space-collapse` says in a style, if it says anything.
    private func preservesSpace(_ attributes: Range<Int>) -> Bool? {
        var result: Bool?
        var position = attributes.lowerBound
        while position + Self.whiteSpace.count < attributes.upperBound {
            guard bytes[position] | 0x20 == UInt8(ascii: "w"), matches(Self.whiteSpace, at: position) else { position += 1; continue }
            position += Self.whiteSpace.count
            while position < attributes.upperBound, bytes[position] != UInt8(ascii: ":"), bytes[position] != UInt8(ascii: ";") { position += 1 }
            repeat { position += 1 } while position < attributes.upperBound && Self.isSpace(bytes[position])
            let start = min(position, attributes.upperBound)
            while position < attributes.upperBound, Self.isLetter(bytes[position]) || bytes[position] == UInt8(ascii: "-") { position += 1 }
            switch lowercased(start..<max(start, min(position, attributes.upperBound))) {
            case "pre", "pre-wrap", "pre-line", "break-spaces", "preserve", "preserve-breaks", "preserve-spaces": result = true
            case "normal", "nowrap", "collapse", "initial": result = false
            default: break
            }
        }
        return result
    }

    // MARK: - Tables

    /// Keeps the cells of a table apart: a tab between the cells of a row and a line for every
    /// row, which is what spreadsheets exchange. Reports whether the tag belongs to a table.
    private mutating func readTable(_ name: String, isClosing: Bool) -> Bool {
        if name == "table", !isClosing {
            // A table in the middle of a line begins below it.
            if needsBreak || output.count > lineStart { newLine() }
            tables.append(Table())
            return true
        }
        guard let last = tables.indices.last else { return false }
        switch name {
        case "table":
            endRow()
            tables.removeLast()
        case "tr":
            endRow()
            tables[last].isInRow = !isClosing
        case "td", "th":
            endCell()
            guard !isClosing else { break }
            if tables[last].cellCount > 0 { output.append(0x09) }
            tables[last].isInRow = true
            tables[last].cellCount += 1
            beginCell()
        case "caption":
            // A line of its own above the rows.
            endCell()
            if isClosing { newLine() } else { beginCell() }
        default: return false
        }
        return true
    }

    private mutating func beginCell() {
        beginLine()
        tables[tables.count - 1].isInCell = true
        tables[tables.count - 1].cellStart = output.count
    }

    /// The closing tags of paragraphs inside a cell end its text, not the row.
    private mutating func endCell() {
        guard let table = tables.last, table.isInCell else { return }
        tables[tables.count - 1].isInCell = false
        while output.count > table.cellStart, let last = output.last, Self.isSpace(last) { output.removeLast() }
        beginLine()
    }

    private mutating func endRow() {
        endCell()
        guard let table = tables.last else { return }
        if table.isInRow, table.cellCount > 0 { newLine() }
        tables[tables.count - 1].isInRow = false
        tables[tables.count - 1].cellCount = 0
    }

    // MARK: - Entities

    private mutating func readEntity() {
        var end = index + 1
        while end < bytes.count, end - index <= 32, Self.isLetter(bytes[end]) || Self.isDigit(bytes[end]) || bytes[end] == UInt8(ascii: "#") { end += 1 }
        guard end < bytes.count, bytes[end] == UInt8(ascii: ";"), end > index + 1,
              let scalar = HTMLEntities.scalar(for: String(decoding: bytes[(index + 1)..<end], as: UTF8.self)) else {
            append(CollectionOfOne(bytes[index]))
            index += 1
            return
        }
        index = end + 1
        switch scalar.value {
        case 0x09, 0x0A, 0x0D, 0x20: appendSpace(UInt8(scalar.value))
        // Nothing a text can show.
        case 0..<0x20, 0x7F: break
        case 0xA0, 0x2000...0x200A: append(CollectionOfOne(0x20))
        default: append(UTF8.encode(scalar) ?? UTF8.encodedReplacementCharacter)
        }
    }

    // MARK: - Bytes

    private func lowercased(_ range: Range<Int>) -> String {
        String(unsafeUninitializedCapacity: range.count) { buffer in
            for (offset, position) in range.enumerated() {
                let byte = bytes[position]
                buffer.initializeElement(at: offset, to: (0x41...0x5A).contains(byte) ? byte | 0x20 : byte)
            }
            return range.count
        }
    }

    /// Compares with lowercase ASCII, whatever the case of the markup.
    private func matches(_ text: [UInt8], at position: Int) -> Bool {
        guard position + text.count <= bytes.count else { return false }
        return text.indices.allSatisfy { offset in
            let byte = bytes[position + offset]
            return ((0x41...0x5A).contains(byte) ? byte | 0x20 : byte) == text[offset]
        }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
    private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte | 0x20) }
    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    private static func endsRun(_ byte: UInt8) -> Bool { byte == UInt8(ascii: "<") || byte == UInt8(ascii: "&") || byte == 0xC2 || isSpace(byte) }

    private static let whiteSpace = Array("white-space".utf8)
    private static let elementsWithoutText: Set<String> = ["script", "style", "title", "template", "iframe", "noframes", "noembed"]
    private static let elementsWithoutEnd: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"
    ]
    private static let blocks: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "dd", "details", "div", "dl", "dt", "fieldset", "figcaption",
        "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "legend", "li", "main", "menu",
        "nav", "ol", "optgroup", "option", "p", "pre", "section", "summary", "table", "tr", "ul"
    ]
}

/// The characters HTML has names for.
enum HTMLEntities {
    /// `name` is what stands between `&` and `;`.
    static func scalar(for name: String) -> Unicode.Scalar? {
        guard name.hasPrefix("#") else { return (named[name] ?? named[name.lowercased()]).flatMap(Unicode.Scalar.init) }
        let digits = name.dropFirst()
        let value = digits.hasPrefix("x") || digits.hasPrefix("X") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        guard let value else { return nil }
        // Pages that were written on Windows number the characters of its code page.
        if (0x80...0x9F).contains(value) { return windowsCharacters[Int(value) - 0x80] }
        return Unicode.Scalar(value) ?? "\u{FFFD}"
    }

    private static let windowsCharacters: [Unicode.Scalar] = Array(
        "\u{20AC}\u{81}\u{201A}\u{192}\u{201E}\u{2026}\u{2020}\u{2021}\u{2C6}\u{2030}\u{160}\u{2039}\u{152}\u{8D}\u{17D}\u{8F}\u{90}\u{2018}\u{2019}\u{201C}\u{201D}\u{2022}\u{2013}\u{2014}\u{2DC}\u{2122}\u{161}\u{203A}\u{153}\u{9D}\u{17E}\u{178}"
            .unicodeScalars)

    private static let named: [String: UInt32] = {
        var result: [String: UInt32] = [:]
        // A number starts a run of names for the characters from there on.
        var next: UInt32 = 0
        for word in names.split(whereSeparator: \.isWhitespace) {
            if let number = UInt32(word) { next = number; continue }
            result[String(word)] = next
            next += 1
        }
        return result
    }()

    private static let names = """
    9 Tab NewLine 33 excl quot num dollar percnt amp apos lpar rpar ast plus comma 46 period sol 58 colon semi lt equals gt quest commat
    91 lsqb bsol rsqb Hat lowbar grave 91 lbrack 93 rbrack 123 lcub verbar rcub 123 lbrace vert rbrace
    160 nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot
    cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave
    Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute
    acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml
    divide oslash ugrave uacute ucirc uuml yacute thorn yuml
    338 OElig oelig 352 Scaron scaron 376 Yuml 402 fnof 710 circ 732 tilde
    913 Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho 931 Sigma Tau Upsilon Phi Chi Psi Omega
    945 alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigmaf sigma tau upsilon phi chi psi omega
    977 thetasym upsih 982 piv 8194 ensp emsp 8199 numsp puncsp thinsp hairsp 8204 zwnj zwj lrm rlm 8211 ndash mdash horbar
    8216 lsquo rsquo sbquo 8220 ldquo rdquo bdquo 8224 dagger Dagger bull 8230 hellip 8240 permil 8242 prime Prime 8249 lsaquo rsaquo
    8254 oline 8260 frasl 8364 euro 8465 image 8472 weierp 8476 real 8482 trade 8501 alefsym 8592 larr uarr rarr darr harr 8629 crarr
    8656 lArr uArr rArr dArr hArr 8704 forall 8706 part exist 8709 empty 8711 nabla isin notin 8715 ni 8719 prod 8721 sum minus
    8727 lowast 8730 radic 8733 prop infin 8736 ang 8743 and or cap cup int 8756 there4 8764 sim 8773 cong 8776 asymp 8800 ne equiv
    8804 le ge 8834 sub sup nsub 8838 sube supe 8853 oplus 8855 otimes 8869 perp 8901 sdot 8968 lceil rceil lfloor rfloor
    9674 loz 9733 starf star 9742 phone 9824 spades 9827 clubs 9829 hearts diams 10003 check 10007 cross 10216 lang rang
    """
}
