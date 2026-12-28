import Foundation

/// Minimal RTF reader: enough of the format to recover the text of a copied document
/// without pulling AppKit into the core.
struct RTFTextScanner {
    private let bytes: [UInt8]
    /// Files are plain ASCII by the rules. Some programs write UTF-8 all the same.
    private let isUTF8: Bool
    private var index = 0
    private var output: [UInt8] = []
    private var group = Group()
    private var outerGroups: [Group] = []
    private var documentEncoding = String.Encoding.windowsCP1252
    private var fontEncodings: [Int: String.Encoding] = [:]
    private var defaultFont: Int?
    /// Characters in the encoding of the font, which only mean something together.
    private var pendingBytes: [UInt8] = []
    private var pendingSurrogate: UInt16?
    /// Characters that stand in for the Unicode one before them and are left out.
    private var fallbacksToSkip = 0

    /// What holds until the closing brace.
    private struct Group {
        /// Nothing has been read of it, so its first word says what it is for.
        var isNew = false
        var isSkipped = false
        var isFontTable = false
        var isHidden = false
        var font: Int?
        /// How many characters replace a Unicode one for older programs.
        var fallbackCount = 1
    }

    init(_ rtf: Data) {
        bytes = [UInt8](rtf)
        isUTF8 = String(data: rtf, encoding: .utf8) != nil
        output.reserveCapacity(bytes.count / 2)
    }

    /// The text in UTF-8.
    mutating func text() -> [UInt8] {
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case UInt8(ascii: "{"):
                flush()
                fallbacksToSkip = 0
                outerGroups.append(group)
                group.isNew = true
            case UInt8(ascii: "}"):
                flush()
                fallbacksToSkip = 0
                group = outerGroups.popLast() ?? Group()
            case UInt8(ascii: "\\"): readControl()
            // Lines of the file are its layout. Only a control word ends a paragraph.
            case 0x0A, 0x0D, 0x00: break
            default: readCharacter(byte)
            }
        }
        flush()
        return output
    }

    // MARK: - Output

    private var isSilent: Bool { group.isSkipped || group.isFontTable || group.isHidden }

    private mutating func readCharacter(_ byte: UInt8) {
        group.isNew = false
        if fallbacksToSkip > 0 { fallbacksToSkip -= 1; return }
        guard !isSilent else { return }
        if byte >= 0x80, !isUTF8 { pendingBytes.append(byte); return }
        // The second half of a Japanese or Chinese character can look like a letter.
        if !pendingBytes.isEmpty, isWithinCharacter { pendingBytes.append(byte); return }
        flush()
        output.append(byte)
    }

    private mutating func append(_ text: String) {
        if fallbacksToSkip > 0 { fallbacksToSkip -= 1; return }
        flush()
        if !isSilent { output.append(contentsOf: text.utf8) }
    }

    /// Turns the bytes read so far into text.
    private mutating func flush() {
        pendingSurrogate = nil
        guard !pendingBytes.isEmpty else { return }
        let encoding = (group.font ?? defaultFont).flatMap { fontEncodings[$0] } ?? documentEncoding
        let text = String(data: Data(pendingBytes), encoding: encoding) ?? String(data: Data(pendingBytes), encoding: .windowsCP1252)
            ?? String(data: Data(pendingBytes), encoding: .isoLatin1) ?? ""
        pendingBytes.removeAll(keepingCapacity: true)
        output.append(contentsOf: text.utf8)
    }

    /// Whether the last of the pending bytes is the first half of a character.
    private var isWithinCharacter: Bool {
        let encoding = (group.font ?? defaultFont).flatMap { fontEncodings[$0] } ?? documentEncoding
        guard Self.wideEncodings.contains(encoding) else { return false }
        var position = 0
        while position < pendingBytes.count {
            let byte = pendingBytes[position]
            let isKana = encoding == Self.encoding(codePage: 932) && (0xA0...0xDF).contains(byte)
            position += byte >= 0x81 && !isKana ? 2 : 1
        }
        return position > pendingBytes.count
    }

    // MARK: - Control sequences

    private mutating func readControl() {
        guard index < bytes.count else { return }
        let byte = bytes[index]
        if Self.isLetter(byte) { return readControlWord() }
        index += 1
        switch byte {
        case UInt8(ascii: "*"):
            // A destination programs may leave out when they do not know it.
            if group.isNew { group.isSkipped = true }
        case UInt8(ascii: "\\"), UInt8(ascii: "{"), UInt8(ascii: "}"): readCharacter(byte)
        case UInt8(ascii: "'"): readHexEscape()
        case UInt8(ascii: "~"): append(" ")
        case UInt8(ascii: "_"): append("-")
        case 0x0A, 0x0D:
            if byte == 0x0D, index < bytes.count, bytes[index] == 0x0A { index += 1 }
            append("\n")
        // `\-` shows where a word may be divided, and the others say nothing about the text.
        default: break
        }
    }

    private mutating func readControlWord() {
        let start = index
        while index < bytes.count, Self.isLetter(bytes[index]) { index += 1 }
        let word = String(decoding: bytes[start..<index], as: UTF8.self)
        let numberStart = index
        if index + 1 < bytes.count, bytes[index] == UInt8(ascii: "-"), Self.isDigit(bytes[index + 1]) { index += 1 }
        while index < bytes.count, Self.isDigit(bytes[index]) { index += 1 }
        let number = index > numberStart ? Int(String(decoding: bytes[numberStart..<index], as: UTF8.self)) : nil
        // A space after a control word only delimits it and is not part of the text.
        if index < bytes.count, bytes[index] == 0x20 { index += 1 }

        let opensGroup = group.isNew
        group.isNew = false
        if opensGroup, Self.ignoredDestinations.contains(word) { group.isSkipped = true }
        apply(word, number)
    }

    private mutating func apply(_ word: String, _ number: Int?) {
        switch word {
        case "par", "line", "page", "sect", "row", "nestrow", "softline", "column": append("\n")
        case "tab", "cell", "nestcell": append("\t")
        case "u": appendUnicode(number ?? 0)
        case "uc": group.fallbackCount = min(max(number ?? 1, 0), 32)
        case "bin": index = min(index + max(number ?? 0, 0), bytes.count)
        case "v": group.isHidden = number != 0
        case "emdash": append("\u{2014}")
        case "endash": append("\u{2013}")
        case "lquote": append("\u{2018}")
        case "rquote": append("\u{2019}")
        case "ldblquote": append("\u{201C}")
        case "rdblquote": append("\u{201D}")
        case "bullet": append("\u{2022}")
        case "emspace", "enspace", "qmspace": append(" ")
        case "zwj": append("\u{200D}")
        case "zwnj": append("\u{200C}")
        case "ltrmark": append("\u{200E}")
        case "rtlmark": append("\u{200F}")
        case "fonttbl": group.isFontTable = true
        case "f": flush(); group.font = number
        case "plain": flush(); group.font = nil; group.isHidden = false
        case "deff": defaultFont = number
        case "fcharset": if group.isFontTable, let font = group.font, let number { fontEncodings[font] = Self.encoding(characterSet: number) }
        case "ansicpg": documentEncoding = number.flatMap(Self.encoding(codePage:)) ?? documentEncoding
        case "mac": documentEncoding = .macOSRoman
        case "pc": documentEncoding = Self.encoding(codePage: 437) ?? documentEncoding
        case "pca": documentEncoding = Self.encoding(codePage: 850) ?? documentEncoding
        default: break
        }
    }

    private mutating func readHexEscape() {
        var value: UInt8 = 0
        for _ in 0..<2 {
            guard index < bytes.count, let digit = Character(Unicode.Scalar(bytes[index])).hexDigitValue else { return }
            value = value << 4 | UInt8(digit)
            index += 1
        }
        if fallbacksToSkip > 0 { fallbacksToSkip -= 1; return }
        group.isNew = false
        guard !isSilent, value >= 0x20 || value == 0x09 else { return }
        pendingBytes.append(value)
    }

    /// Non-BMP characters arrive as two `\u` escapes, so a high surrogate is held until
    /// the escape that completes it.
    private mutating func appendUnicode(_ value: Int) {
        let high = pendingSurrogate
        flush()
        fallbacksToSkip = group.fallbackCount
        let code = value < 0 ? value + 65_536 : value
        guard !isSilent, (1...0xFFFF).contains(code) else { return }
        let unit = UInt16(code)
        if UTF16.isLeadSurrogate(unit) {
            pendingSurrogate = unit
        } else if UTF16.isTrailSurrogate(unit) {
            guard let high else { return }
            output.append(contentsOf: String(decoding: [high, unit], as: UTF16.self).utf8)
        } else if let scalar = Unicode.Scalar(unit) {
            output.append(contentsOf: String(scalar).utf8)
        }
    }

    // MARK: - Tables

    private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte | 0x20) }
    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

    private static let ignoredDestinations: Set<String> = [
        "annotation", "background", "colorschememapping", "colortbl", "dat", "expandedcolortbl", "filetbl", "fldinst",
        "footer", "footerf", "footerl", "footerr", "footnote", "generator", "header", "headerf",
        "headerl", "headerr", "info", "latentstyles", "listtable", "listoverridetable", "nonesttables", "nonshppict", "object",
        "pict", "revtbl", "rsidtbl", "shppict", "stylesheet", "tc", "themedata", "xe", "xml"
    ]

    private static func encoding(codePage: Int) -> String.Encoding? {
        switch codePage {
        case 1252: return .windowsCP1252
        case 10_000: return .macOSRoman
        case 65_001: return .utf8
        default:
            let encoding = CFStringConvertWindowsCodepageToEncoding(UInt32(clamping: codePage))
            guard encoding != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        }
    }

    /// The encoding a font names by its number for a script.
    private static func encoding(characterSet: Int) -> String.Encoding? {
        let codePages = [0: 1252, 77: 10_000, 128: 932, 129: 949, 134: 936, 136: 950, 161: 1253, 162: 1254, 163: 1258,
                         177: 1255, 178: 1256, 186: 1257, 204: 1251, 222: 874, 238: 1250, 254: 437, 255: 850]
        return codePages[characterSet].flatMap(encoding(codePage:))
    }

    /// Encodings with characters of two bytes.
    private static let wideEncodings = Set([932, 936, 949, 950].compactMap(encoding(codePage:)))
}
