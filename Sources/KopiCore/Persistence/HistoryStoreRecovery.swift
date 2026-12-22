import Foundation
import GRDB

extension HistoryStore {
    private static let damagedMarker = "damaged"

    /// Opens the history, setting a database file that SQLite cannot read aside instead of
    /// refusing to start.
    ///
    /// Nothing is deleted: the damaged file keeps its content under a new name beside the
    /// new, empty history, so it can still be recovered by other means.
    public static func openRecovering(
        path: String,
        assetStore: AssetStore,
        now: Date = Date()
    ) throws -> (store: HistoryStore, damagedFile: URL?) {
        do {
            return (try HistoryStore(path: path, assetStore: assetStore), nil)
        } catch let error as DatabaseError where [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode) {
            let original = URL(fileURLWithPath: path)
            let name = "\(original.deletingPathExtension().lastPathComponent)-\(damagedMarker)-\(Int(now.timeIntervalSince1970)).\(original.pathExtension)"
            let damaged = original.deletingLastPathComponent().appendingPathComponent(name)
            // The write-ahead log belongs to the file and moves along with it.
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
                try FileManager.default.moveItem(atPath: path + suffix, toPath: damaged.path + suffix)
            }
            return (try HistoryStore(path: path, assetStore: assetStore), damaged)
        }
    }

    /// Whether a history that was set aside is still there. Its images and pinned files
    /// look like leftovers to the current history, so nothing may be swept meanwhile.
    public nonisolated var hasDamagedHistoryAside: Bool {
        let url = URL(fileURLWithPath: path)
        let prefix = "\(url.deletingPathExtension().lastPathComponent)-\(Self.damagedMarker)-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        return names.contains { $0.hasPrefix(prefix) }
    }
}
