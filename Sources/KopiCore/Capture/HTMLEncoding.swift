import Foundation

/// Brings copied HTML into UTF-8, which is what everything else here reads and writes.
///
/// Most applications offer it that way. Older ones and some converters use UTF-16 or the
/// encoding the markup names, and their copies would otherwise be stored without any text.
enum HTMLEncoding {
    static func utf8(_ data: Data) -> Data {
        guard let encoding = foreignEncoding(of: data), let text = String(data: data, encoding: encoding) else { return data }
        // The markup must not go on naming the encoding it came in.
        let named = text.replacingOccurrences(of: #"(charset\s*=\s*["']?)[A-Za-z0-9_:-]+"#, with: "$1utf-8", options: [.regularExpression, .caseInsensitive])
        return Data((named.hasPrefix("\u{FEFF}") ? String(named.dropFirst()) : named).utf8)
    }

    /// `nil` for UTF-8.
    private static func foreignEncoding(of data: Data) -> String.Encoding? {
        let start = [UInt8](data.prefix(256))
        if start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF]) { return .utf16 }
        // Markup begins with characters of ASCII, every other byte of which is zero in UTF-16.
        if start.count >= 4, start[1] == 0, start[3] == 0 { return .utf16LittleEndian }
        if start.count >= 4, start[0] == 0, start[2] == 0 { return .utf16BigEndian }
        guard String(data: data, encoding: .utf8) == nil else { return nil }
        let head = String(decoding: data.prefix(2_048), as: UTF8.self)
        if let match = head.range(of: #"charset\s*=\s*["']?[A-Za-z0-9_:-]+"#, options: [.regularExpression, .caseInsensitive]) {
            let name = head[match].split(separator: "=").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) } ?? ""
            let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if encoding != kCFStringEncodingInvalidId, encoding != CFStringBuiltInEncodings.UTF8.rawValue {
                return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
            }
        }
        return .windowsCP1252
    }
}
