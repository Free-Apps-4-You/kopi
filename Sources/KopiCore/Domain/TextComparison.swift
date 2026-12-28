import Foundation

/// The difference between two texts, line by line.
public struct TextComparison: Sendable, Hashable {
    public enum Change: Sendable, Hashable { case same, removed, added }

    public struct Line: Sendable, Hashable, Identifiable {
        public let id: Int
        public let change: Change
        public let text: String
    }

    /// What is shown of a comparison: a line, or how many equal ones were left out.
    public enum Row: Sendable, Hashable, Identifiable {
        case line(Line)
        case equalLines(count: Int, first: Int)

        public var id: Int {
            switch self { case .line(let line): line.id; case .equalLines(_, let first): first }
        }
    }

    /// More lines than this are not compared: working out the difference of two very long,
    /// unrelated texts takes longer than anybody waits. Equal lines at the beginning and at the
    /// end do not count, so two versions of a long text are compared where they differ.
    public static let lineLimit = 2_000

    public let lines: [Line]
    /// Not all of what differs was compared.
    public let isCut: Bool

    public init(_ old: String, _ new: String) {
        func split(_ text: String) -> [String] { text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) }
        let allBefore = split(old), allAfter = split(new)
        let shorter = min(allBefore.count, allAfter.count)
        var start = 0
        while start < shorter, allBefore[start] == allAfter[start] { start += 1 }
        var end = 0
        while end < shorter - start, allBefore[allBefore.count - 1 - end] == allAfter[allAfter.count - 1 - end] { end += 1 }
        let changedBefore = allBefore[start..<(allBefore.count - end)], changedAfter = allAfter[start..<(allAfter.count - end)]
        isCut = changedBefore.count > Self.lineLimit || changedAfter.count > Self.lineLimit
        let before = Array(changedBefore.prefix(Self.lineLimit)), after = Array(changedAfter.prefix(Self.lineLimit))
        var removed = Set<Int>(), added = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var lines = allBefore[..<start].enumerated().map { Line(id: $0.offset, change: .same, text: $0.element) }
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
        // What was left out in the middle is missing, so the end would only be misleading.
        if !isCut { for text in allBefore[(allBefore.count - end)...] { lines.append(Line(id: lines.count, change: .same, text: text)) } }
        self.lines = lines
    }

    /// The changes with a few lines around them, and the number of equal lines in between.
    public func rows(context: Int = 3) -> [Row] {
        var isShown = [Bool](repeating: false, count: lines.count)
        for (index, line) in lines.enumerated() where line.change != .same {
            for near in max(0, index - context)...min(lines.count - 1, index + context) { isShown[near] = true }
        }
        var rows: [Row] = []
        var index = 0
        while index < lines.count {
            let first = index
            while index < lines.count, !isShown[index] { index += 1 }
            // Saying that one line was left out takes as much room as the line.
            if index - first > 1 { rows.append(.equalLines(count: index - first, first: first)) } else if index > first { rows.append(.line(lines[first])) }
            while index < lines.count, isShown[index] {
                rows.append(.line(lines[index]))
                index += 1
            }
        }
        return rows
    }

    public var removedCount: Int { lines.count { $0.change == .removed } }
    public var addedCount: Int { lines.count { $0.change == .added } }
    public var isIdentical: Bool { removedCount == 0 && addedCount == 0 }
}
