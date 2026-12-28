import Foundation

/// One pasteboard flavour: a type identifier and the bytes it carries.
public struct PasteboardFlavour: Sendable, Hashable, Identifiable {
    public let type: String
    public let data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }

    /// Flavour whose bytes are the UTF-8 encoding of `string`.
    public init(type: String, string: String) {
        self.init(type: type, data: Data(string.utf8))
    }

    public var id: String { type }

    /// The bytes decoded as UTF-8, when the flavour is text at all. The character with the number
    /// zero is left out: it means nothing in a text, and the database would end the text there.
    public var string: String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return data.contains(0) ? text.replacingOccurrences(of: "\0", with: "") : text
    }
}

/// One pasteboard item: the alternate representations of a single copied thing.
public struct PasteboardItemSnapshot: Sendable, Hashable {
    public let flavours: [PasteboardFlavour]

    public init(flavours: [PasteboardFlavour]) {
        self.flavours = flavours
    }

    public var isEmpty: Bool { flavours.isEmpty }

    public func flavours(ofType type: String) -> [PasteboardFlavour] {
        flavours.filter { $0.type == type }
    }

    public func data(for type: String) -> Data? {
        flavours.first { $0.type == type && !$0.data.isEmpty }?.data
    }

    public func string(for type: String) -> String? {
        flavours.first { $0.type == type && !$0.data.isEmpty }?.string
    }

    public func hasData(for type: String) -> Bool {
        flavours.contains { $0.type == type && !$0.data.isEmpty }
    }
}

/// Immutable, AppKit-free snapshot of a pasteboard read.
///
/// `changeCount` is the pasteboard generation observed when the read started.
/// Comparing it with the live counter afterwards is what lets the capture loop
/// reject a snapshot the clipboard changed underneath.
public struct PasteboardSnapshot: Sendable, Hashable {
    public let changeCount: Int
    public let items: [PasteboardItemSnapshot]

    public init(changeCount: Int, items: [PasteboardItemSnapshot]) {
        self.changeCount = changeCount
        self.items = items
    }

    public var isEmpty: Bool { items.allSatisfy(\.isEmpty) }

    public func data(for type: String) -> Data? {
        items.lazy.compactMap { $0.data(for: type) }.first
    }

    public func string(for type: String) -> String? {
        items.lazy.compactMap { $0.string(for: type) }.first
    }

    /// One decoded value per item that carries `type`, in pasteboard order.
    public func strings(for type: String) -> [String] {
        items.compactMap { $0.string(for: type) }
    }
}

/// Content Kopi places on the pasteboard: one item per copied thing, in order.
public struct PasteboardWriteRequest: Sendable, Hashable {
    public let items: [PasteboardItemSnapshot]

    public init(items: [PasteboardItemSnapshot]) {
        self.items = items
    }

    /// Request for a single pasteboard item.
    public init(flavours: [PasteboardFlavour]) {
        self.init(items: [PasteboardItemSnapshot(flavours: flavours)])
    }

    public var isEmpty: Bool { items.allSatisfy(\.isEmpty) }

    public var flavours: [PasteboardFlavour] {
        items.flatMap(\.flavours)
    }
}

/// Pasteboard access used by the capture pipeline.
///
/// Clipboard observation never talks to `NSPasteboard` directly: ``NSPasteboardAccess``
/// adapts it, tests supply their own implementation, and the service only sees
/// immutable snapshots.
public protocol PasteboardAccessing: Sendable {
    /// Monotonic generation counter. The clipboard has new content whenever it moves.
    var changeCount: Int { get }

    /// Whether the application that wrote the current content marked it as confidential
    /// or temporary. Answered from the offered types alone, without reading the content.
    var isConfidential: Bool { get }

    /// Whether nothing is offered at all, as in the moment between an application clearing the
    /// pasteboard and filling it. Both belong to one generation.
    var isEmpty: Bool { get }

    /// The types offered now. More may join them within the same generation.
    var offeredTypes: [String] { get }

    /// Whether the content was copied on another device of the user and came over by itself.
    var isFromAnotherDevice: Bool { get }

    /// Reads the flavours Kopi understands. The result records the generation that
    /// was current when the read started.
    func readSnapshot() throws -> PasteboardSnapshot

    /// Replaces the pasteboard contents with `request` and returns the new generation.
    @discardableResult
    func write(_ request: PasteboardWriteRequest) throws -> Int

    /// Empties the pasteboard and returns the new generation.
    @discardableResult
    func clear() -> Int
}

extension PasteboardAccessing {
    public var isConfidential: Bool { false }
    public var isEmpty: Bool { false }
    public var offeredTypes: [String] { [] }
    public var isFromAnotherDevice: Bool { false }
}

/// Types an application adds to a copy that clipboard managers must leave alone:
/// passwords, one-time codes and content that is only on the clipboard for a moment.
///
/// The names are the convention documented at nspasteboard.org, together with the
/// private ones applications used before it existed.
public enum ConfidentialPasteboardMarker {
    /// The type Kopi marks its own copies of passwords with.
    public static let concealed = "org.nspasteboard.ConcealedType"

    public static let types: Set<String> = [
        concealed,
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
        "com.typeit4me.clipping",
        "Pasteboard generator type",
        "net.antelle.keeweb"
    ]
}

/// Failure modes of pasteboard access.
public enum PasteboardAccessError: Error, Sendable, Equatable {
    /// The system reports that Kopi may not read the pasteboard. Repeating the read
    /// is pointless until the user allows access again.
    case accessDenied
    case readFailed(String)
    case writeFailed(String)
}
