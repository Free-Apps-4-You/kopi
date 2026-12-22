import Foundation
import KopiCore

/// Cards that were deleted and can still be brought back.
@MainActor
final class RecentlyDeletedModel: ObservableObject {
    @Published private(set) var items: [DeletedClipboardItem] = []
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?

    private let store: HistoryStore
    /// Called after cards came back, so the panel shows them.
    var onRestore: ([ClipboardItemID]) async -> Void = { _ in }

    init(store: HistoryStore) { self.store = store }

    func load() async {
        let loaded = (try? await store.trashedItems()) ?? []
        if items != loaded { items = loaded }
    }

    func restore(_ itemIDs: [ClipboardItemID]) async {
        await run {
            let restored = try await self.store.restoreFromTrash(itemIDs)
            await self.onRestore(restored)
        }
    }

    func removeForGood(_ itemIDs: [ClipboardItemID]) async {
        await run { try await self.store.removeFromTrash(itemIDs) }
    }

    func empty() async {
        await run { try await self.store.emptyTrash() }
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
