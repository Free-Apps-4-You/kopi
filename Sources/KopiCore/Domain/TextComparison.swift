import Foundation

/// The difference between two texts, line by line.
public struct TextComparison: Sendable, Hashable {
    public enum Change: Sendable, Hashable { case same, removed, added }

    public struct Line: Sendable, Hashable, Identifiable {
        public let id: Int
        public let change: Change
        public let text: String
    }

    /// More lines than this are not compared: working out the difference of two very long,
    /// unrelated texts takes longer than anybody waits.
    public static let lineLimit = 2_000

    public let lines: [Line]
    public let isCut: Bool

    public init(_ old: String, _ new: String) {
        func split(_ text: String) -> [String] { text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) }
        let allBefore = split(old), allAfter = split(new)
        isCut = allBefore.count > Self.lineLimit || allAfter.count > Self.lineLimit
        let before = Array(allBefore.prefix(Self.lineLimit)), after = Array(allAfter.prefix(Self.lineLimit))
        var removed = Set<Int>(), added = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var lines: [Line] = []
        var left = 0, right = 0
        while left < before.count || right < after.count {
            if left < before.count, removed.contains(left) {
                lines.append(Line(id: lines.count, change: .removed, text: before[left]))
                left += 1
            } else if right < after.count, added.contains(right) {
                lines.append(Line(id: lines.count, change: .added, text: after[right]))
                right += 1
            } else {
                lines.append(Line(id: lines.count, change: .same, text: right < after.count ? after[right] : before[left]))
                left += 1
                right += 1
            }
        }
        self.lines = lines
    }

    public var removedCount: Int { lines.count { $0.change == .removed } }
    public var addedCount: Int { lines.count { $0.change == .added } }
    public var isIdentical: Bool { removedCount == 0 && addedCount == 0 }
}
