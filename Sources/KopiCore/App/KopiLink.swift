import Foundation

/// What another application can ask of Kopi through a `kopi://` address.
public enum KopiLink: Sendable, Hashable {
    case open
    case search(String)

    /// Longer than anybody searches for; a link is not trusted to be reasonable.
    static let maximumSearchLength = 200

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "kopi" else { return nil }
        switch (url.host() ?? "").lowercased() {
        case "", "open":
            self = .open
        case "search":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let text = items.first { ["text", "q", "query"].contains($0.name.lowercased()) }?.value ?? ""
            let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            self = line.isEmpty ? .open : .search(String(line.prefix(Self.maximumSearchLength)))
        default:
            return nil
        }
    }
}
