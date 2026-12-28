import Foundation

/// Derives plain text from the rich flavours of a copy.
///
/// A card must be searchable and its excerpt readable even when the pasteboard only
/// carries HTML or RTF, so Kopi extracts the plain text itself. The extraction is
/// deliberately small: it needs the text of what was copied, never a document model,
/// which is why it stays in the core next to the capture pipeline instead of pulling
/// a text system into it.
public enum PlainTextExtraction {
    static func plainText(fromHTML html: String) -> String {
        var scanner = HTMLTextScanner(html)
        return trimmed(scanner.text())
    }

    /// As much of some markup as it takes for a text of about `length` bytes, or `nil` when that is
    /// all of it. Elements that are open at the end are closed by whoever reads it.
    public static func beginning(ofHTML html: String, length: Int) -> String? {
        // Style sheets and long tags aside, no text is longer than its markup.
        guard html.utf8.count > length else { return nil }
        var scanner = HTMLTextScanner(html)
        _ = scanner.text(limit: length)
        return scanner.rest == 0 ? nil : String(decoding: html.utf8.dropLast(scanner.rest), as: UTF8.self)
    }

    static func plainText(fromRTF rtf: Data) -> String {
        var scanner = RTFTextScanner(rtf)
        return trimmed(scanner.text())
    }

    /// Drops the white space at the end of every line and the empty lines around the text.
    /// White space at the start of a line stays: it can be meaningful in code.
    private static func trimmed(_ text: [UInt8]) -> String {
        var output: [UInt8] = []
        output.reserveCapacity(text.count)
        for byte in text {
            guard byte == 0x0A else { output.append(byte); continue }
            while let last = output.last, last == 0x20 || last == 0x09 { output.removeLast() }
            if !output.isEmpty { output.append(byte) }
        }
        while let last = output.last, last == 0x20 || last == 0x09 || last == 0x0A { output.removeLast() }
        return String(decoding: output, as: UTF8.self)
    }
}
