import Foundation

/// Keeps asset files alive between being written and being referenced by a card.
///
/// Files are shared by content, so a capture can be handed a file that a deletion is
/// about to remove: the deleted card's row is gone, and the new card's row does not
/// exist yet. A lease covers that gap. Leasing and removing take the same lock, so a
/// file is either leased before it could be removed, or already gone and written again.
final class AssetLeases: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func retain(_ relativePath: String) {
        lock.withLock { counts[relativePath, default: 0] += 1 }
    }

    func release(_ relativePath: String) {
        lock.withLock {
            guard let count = counts[relativePath] else { return }
            counts[relativePath] = count > 1 ? count - 1 : nil
        }
    }

    /// Runs `remove` while nobody holds, or can take, a lease on the file.
    @discardableResult
    func removeUnlessLeased(_ relativePath: String, _ remove: () -> Bool) -> Bool {
        lock.withLock { counts[relativePath] == nil && remove() }
    }
}
