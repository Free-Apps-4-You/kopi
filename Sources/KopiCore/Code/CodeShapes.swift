import Foundation

/// Whether a text is how a JSON document begins, for documents that are not read to their end.
enum JSONBeginning {
    private enum Expected { case value, valueOrEnd, key, keyOrEnd, colon, commaOrEnd }

    static func isValid(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        var index = 0
        var expected = Expected.value
        var isObject: [Bool] = []
        var members = 0

        /// Position after a string, or `nil` when the text ends inside it.
        func endOfString(_ start: Int) -> Int? {
            var position = start + 1
            while position < bytes.count {
                if bytes[position] == UInt8(ascii: "\\") { position += 1 } else if bytes[position] == UInt8(ascii: "\"") { return position + 1 }
                position += 1
            }
            return nil
        }

        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x20 || (0x09...0x0D).contains(byte) { index += 1; continue }
            switch (expected, byte) {
            case (.value, UInt8(ascii: "{")), (.valueOrEnd, UInt8(ascii: "{")):
                isObject.append(true)
                expected = .keyOrEnd
                index += 1
            case (.value, UInt8(ascii: "[")), (.valueOrEnd, UInt8(ascii: "[")):
                isObject.append(false)
                expected = .valueOrEnd
                index += 1
            case (.commaOrEnd, UInt8(ascii: "}")), (.keyOrEnd, UInt8(ascii: "}")):
                guard isObject.popLast() == true, !isObject.isEmpty else { return false }
                expected = .commaOrEnd
                index += 1
            case (.commaOrEnd, UInt8(ascii: "]")), (.valueOrEnd, UInt8(ascii: "]")):
                guard isObject.popLast() == false, !isObject.isEmpty else { return false }
                expected = .commaOrEnd
                index += 1
            case (.commaOrEnd, UInt8(ascii: ",")):
                members += 1
                expected = isObject.last == true ? .key : .value
                index += 1
            case (.colon, UInt8(ascii: ":")):
                expected = .value
                index += 1
            case (.key, UInt8(ascii: "\"")), (.keyOrEnd, UInt8(ascii: "\"")):
                guard let end = endOfString(index) else { return members > 0 }
                expected = .colon
                index = end
            case (.value, UInt8(ascii: "\"")), (.valueOrEnd, UInt8(ascii: "\"")):
                // A single string can be longer than what was read.
                guard let end = endOfString(index) else { return members > 0 || isObject.last == true }
                expected = .commaOrEnd
                index = end
            case (.value, _), (.valueOrEnd, _):
                let end = bytes[index...].firstIndex { !((0x30...0x39).contains($0) || (0x61...0x7A).contains($0 | 0x20) || "+-.".utf8.contains($0)) } ?? bytes.count
                let word = String(decoding: bytes[index..<end], as: UTF8.self)
                guard end == bytes.count || ["true", "false", "null"].contains(word) || (Double(word) != nil && word.first?.isLetter == false) else { return false }
                expected = .commaOrEnd
                index = end
            default:
                return false
            }
        }
        return members > 0
    }
}

/// A statement that begins and goes on like SQL. "Select a date from the list" does so too, hence
/// it takes capitals or the punctuation of a query.
enum SQLStatement {
    static func isValid(_ sample: String) -> Bool {
        func matches(_ pattern: String, _ options: String.CompareOptions = []) -> Bool {
            sample.range(of: pattern, options: options.union(.regularExpression)) != nil
        }
        return matches(statement, .caseInsensitive) && (matches(capitals) || matches(punctuation, .caseInsensitive))
    }

    private static let statement = #"^\s*(--[^\n]*\n\s*)*(select\s[\s\S]+?\sfrom\s|insert\s+into\s|update\s+\S+\s+set\s|delete\s+from\s|(create|alter|drop)\s+(or\s+replace\s+|unique\s+|temp(orary)?\s+)*(table|view|index|database|function|procedure|trigger|schema)\s|with\s+\w+\s+as\s*\()"#
    private static let capitals = #"\b(SELECT[\s\S]+?FROM|INSERT\s+INTO|UPDATE\s+\S+\s+SET|DELETE\s+FROM|(CREATE|ALTER|DROP)\s+[A-Z ]*(TABLE|VIEW|INDEX|DATABASE|FUNCTION|PROCEDURE|TRIGGER|SCHEMA)|WITH\s+\w+\s+AS)\b"#
    private static let punctuation = #"^\s*select\s+(distinct\s+)?(\*|\w+\.\w+|count\s*\()|\bwhere\s+[\w.]+\s*(=|<|>|!=|<>|in\s*\(|like\s+'|is\s+(not\s+)?null)|\bvalues\s*\(|\bset\s+\w+\s*=|\(\s*\w+\s+(int|integer|text|varchar|serial|bigint|boolean|timestamp|date|uuid)\b"#
}
