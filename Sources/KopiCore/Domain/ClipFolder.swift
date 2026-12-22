import Foundation

/// Stable identity of a folder of the collection.
public struct ClipFolderID: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init() { rawValue = UUID().uuidString }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A named place on the collection shelf, with a colour and a symbol to know it by.
public struct ClipFolder: Sendable, Hashable, Identifiable, Codable {
    public enum Tint: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        case teal, blue, purple, pink, red, orange, yellow, green, gray
        public var id: String { rawValue }
        public var displayName: String { rawValue.capitalized }
    }

    /// Symbols offered for a folder, all of which exist on macOS 14.
    public static let symbols = [
        "folder", "briefcase", "house", "star", "heart", "bookmark", "tag", "doc.text",
        "chevron.left.forwardslash.chevron.right", "terminal", "link", "envelope", "cart", "creditcard",
        "airplane", "graduationcap", "paintbrush", "photo", "person.2", "lightbulb"
    ]
    public static let maximumNameLength = 40

    public let id: ClipFolderID
    public var name: String
    public var tint: Tint
    public var symbol: String

    public init(id: ClipFolderID = ClipFolderID(), name: String, tint: Tint = .teal, symbol: String = ClipFolder.symbols[0]) {
        self.id = id
        self.name = name
        self.tint = tint
        self.symbol = symbol
    }

    /// The name as it is stored: without space around it, and never longer than a chip can show.
    public var normalizedName: String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumNameLength))
    }
}
