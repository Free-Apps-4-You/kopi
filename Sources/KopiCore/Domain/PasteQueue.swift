import Foundation

/// Cards waiting to be pasted one after another.
public struct PasteQueue: Sendable, Hashable {
    /// One place in the queue. The same card may be in it more than once.
    public struct Entry: Sendable, Hashable, Identifiable {
        public let id: UUID
        public let itemID: ClipboardItemID

        public init(id: UUID = UUID(), itemID: ClipboardItemID) {
            self.id = id
            self.itemID = itemID
        }
    }

    public private(set) var entries: [Entry] = []
    /// How many were taken since the queue was last empty, for "2 of 5".
    public private(set) var takenCount = 0
    /// New copies join the queue by themselves.
    public var collectsCopies = false

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    /// Whether there is anything to show for it: cards, or the wait for some.
    public var isActive: Bool { !entries.isEmpty || collectsCopies }
    public var totalCount: Int { takenCount + entries.count }

    public mutating func append(_ itemIDs: [ClipboardItemID]) {
        if entries.isEmpty { takenCount = 0 }
        entries.append(contentsOf: itemIDs.map { Entry(itemID: $0) })
    }

    /// The card whose turn it is, which leaves the queue.
    public mutating func takeNext() -> Entry? {
        guard !entries.isEmpty else { return nil }
        takenCount += 1
        return entries.removeFirst()
    }

    /// Puts an entry back in front, when it could not be pasted after all.
    public mutating func putBack(_ entry: Entry) {
        takenCount = max(0, takenCount - 1)
        entries.insert(entry, at: 0)
    }

    public mutating func remove(_ entryID: UUID) { entries.removeAll { $0.id == entryID } }

    /// Moves an entry towards the front, for a negative number of places, or the end.
    public mutating func move(_ entryID: UUID, by places: Int) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return }
        let entry = entries.remove(at: index)
        entries.insert(entry, at: min(max(index + places, 0), entries.count))
    }

    /// The card copied last first, which is the order things are often needed in.
    public mutating func reverse() { entries.reverse() }

    /// A deleted card cannot be pasted any more.
    public mutating func removeCards(_ itemIDs: Set<ClipboardItemID>) { entries.removeAll { itemIDs.contains($0.itemID) } }

    public mutating func clear() { self = PasteQueue() }
}
