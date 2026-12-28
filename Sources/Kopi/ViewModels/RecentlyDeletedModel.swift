import Foundation
import KopiCore

/// Cards that were deleted and can still be brought back.
@MainActor
final class RecentlyDeletedModel: ObservableObject {
    /// The cards deleted last. There may be more than somebody would look through.
    @Published private(set) var items: [DeletedClipboardItem] = []
    @Published private(set) var totalCount = 0
    static let shownCount = 300
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?

    private let store: HistoryStore
    /// Called after cards came back, so the panel shows them.
    var onRestore: ([ClipboardItemID]) async -> Void = { _ in }
    /// Called after cards were removed for good; `nil` for all of them.
    var onRemove: ([ClipboardItemID]?) -> Void = { _ in }

    init(store: HistoryStore) { self.store = store }

    func load() async {
        let loaded = (try? await store.trashedItems(limit: Self.shownCount)) ?? []
        let count = (try? await store.trashCount()) ?? loaded.count
        if items != loaded { items = loaded }
        if totalCount != count { totalCount = count }
    }

    func restore(_ itemIDs: [ClipboardItemID]) async {
        await run {
            let restored = try await self.store.restoreFromTrash(itemIDs)
            await self.onRestore(restored)
        }
    }

    func removeForGood(_ itemIDs: [ClipboardItemID]) async {
        await run {
            try await self.store.removeFromTrash(itemIDs)
            self.onRemove(itemIDs)
        }
    }

    func empty() async {
        await run {
            try await self.store.emptyTrash()
            self.onRemove(nil)
        }
    }

    private func run(_ work: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        message = nil
        do { try await work() } catch { message = userFacingDescription(error) }
        await load()
        isBusy = false
    }
}
