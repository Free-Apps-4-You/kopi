import Foundation

/// Accepts what a person types into the link editor and turns it into a URL.
public enum LinkInput {
    /// Trims the text, supplies the scheme when none was typed, and rejects
    /// anything that cannot address a resource.
    public static func normalizedURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let candidate = hasScheme(trimmed) && !startsWithHostAndPort(trimmed) ? trimmed : scheme(for: trimmed) + trimmed
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            return nil
        }
        if scheme == "http" || scheme == "https" {
            // `12:30` is a time of day.
            guard let host = url.host(), !host.isEmpty, candidate == trimmed || !host.allSatisfy(\.isNumber) else { return nil }
        }
        return url
    }

    /// Nearly every page is served with `https`. The servers people run on their own computer and
    /// at home seldom are, and an address with an `@` is one to write to.
    private static func scheme(for address: String) -> String {
        if address.hasPrefix("//") { return "https:" }
        let host = address.prefix { !"/?#".contains($0) }
        let parts = host.split(separator: "@", omittingEmptySubsequences: false)
        if parts.count == 2, host.endIndex == address.endIndex, !parts[0].isEmpty, !parts[0].contains(":"), parts[1].contains(".") { return "mailto:" }
        let name = (host.hasPrefix("[") ? host.prefix { $0 != "]" } : host.prefix { $0 != ":" }).lowercased()
        let isLocal = ["localhost", "0.0.0.0", "[::1"].contains(name) || name.hasSuffix(".localhost") || name.hasSuffix(".local")
            || name.wholeMatch(of: /(127|10|192\.168|172\.(1[6-9]|2\d|3[01]))(\.\d{1,3}){1,3}/) != nil
        return isLocal ? "http://" : "https://"
    }

    private static func hasScheme(_ text: String) -> Bool {
        guard let separator = text.range(of: ":") else { return false }
        let scheme = text[text.startIndex ..< separator.lowerBound]
        guard let first = scheme.first, first.isLetter else { return false }
        return scheme.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
    }

    /// Schemes whose address may be nothing but digits.
    private static let numericSchemes: Set<String> = ["tel", "sms", "facetime", "facetime-audio", "callto", "sip", "sips"]

    /// Whether what stands before the colon is a server and what follows its port, as in
    /// `example.com:8443/docs` or `localhost:3000`. Both look like a scheme otherwise.
    private static func startsWithHostAndPort(_ text: String) -> Bool {
        guard let separator = text.firstIndex(of: ":"),
              !numericSchemes.contains(text[..<separator].lowercased()) else { return false }
        let port = text[text.index(after: separator)...].prefix { !"/?#".contains($0) }
        return !port.isEmpty && port.allSatisfy { $0.isASCII && $0.isNumber } && (Int(port) ?? .max) <= 65_535
    }
}
