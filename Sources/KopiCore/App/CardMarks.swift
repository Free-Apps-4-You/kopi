import Foundation

/// Cards chosen to be handled together, in the order they were chosen.
public struct CardMarks: Sendable, Hashable {
    public private(set) var itemIDs: [ClipboardItemID] = []
    /// The card a range starts from.
    private var anchor: ClipboardItemID?

    public init() {}

    public var isEmpty: Bool { itemIDs.isEmpty }
    public var count: Int { itemIDs.count }
    public func contains(_ itemID: ClipboardItemID) -> Bool { itemIDs.contains(itemID) }

    public mutating func toggle(_ itemID: ClipboardItemID) {
        if let index = itemIDs.firstIndex(of: itemID) { itemIDs.remove(at: index) } else { itemIDs.append(itemID) }
        anchor = itemIDs.isEmpty ? nil : itemID
    }

    /// Adds everything between the card chosen last and this one, in the order of the grid.
    /// - Parameter origin: Where the range starts when nothing was chosen yet.
    public mutating func extend(to itemID: ClipboardItemID, from origin: ClipboardItemID?, in order: [ClipboardItemID]) {
        guard let end = order.firstIndex(of: itemID) else { return }
        let start = (anchor ?? origin).flatMap { order.firstIndex(of: $0) } ?? end
        let range = start <= end ? Array(order[start...end]) : order[end...start].reversed()
        for id in range where !itemIDs.contains(id) { itemIDs.append(id) }
        anchor = itemID
    }

    public mutating func markAll(_ order: [ClipboardItemID]) {
        for id in order where !itemIDs.contains(id) { itemIDs.append(id) }
        anchor = order.last
    }

    /// Drops cards that are not on show any more: nothing may happen to a card nobody sees.
    public mutating func keep(only visible: Set<ClipboardItemID>) {
        guard !itemIDs.allSatisfy(visible.contains) else { return }
        itemIDs.removeAll { !visible.contains($0) }
        if let anchor, !visible.contains(anchor) { self.anchor = itemIDs.last }
    }

    public mutating func clear() { self = CardMarks() }
}
