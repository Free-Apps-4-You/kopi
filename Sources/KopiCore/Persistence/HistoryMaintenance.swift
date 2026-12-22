import Foundation

/// Runs retention while Kopi stays open, in addition to the startup and
/// retention-change passes.
public actor HistoryMaintenance {
    /// Cleanup periodicity required by the persistence design.
    public static let defaultInterval = Duration.seconds(300)

    private let store: HistoryStore
    private let interval: Duration
    private var loop: Task<Void, Never>?
    private var storageLimit = StorageLimit.unlimited
    private var deletedCardRetention = DeletedCardRetention.oneDay

    public init(store: HistoryStore, interval: Duration = HistoryMaintenance.defaultInterval) {
        self.store = store
        self.interval = interval
    }

    deinit {
        loop?.cancel()
    }

    public var isRunning: Bool {
        loop != nil
    }

    /// The rules the user chose. They hold from the next pass on; ``applyRules(now:)`` makes one.
    public func setRules(storageLimit: StorageLimit, deletedCardRetention: DeletedCardRetention) {
        self.storageLimit = storageLimit
        self.deletedCardRetention = deletedCardRetention
    }

    /// Lets go of deleted cards whose time is over, and of the oldest cards beyond the storage
    /// limit. Reports whether cards of the history were removed.
    @discardableResult
    public func applyRules(now: Date = Date()) async -> Bool {
        // The footer offers to undo a deletion for a moment even when none are kept.
        let lifetime = max(deletedCardRetention.lifetime, 60)
        try? await store.emptyTrash(deletedBefore: now.addingTimeInterval(-lifetime))
        guard let limit = storageLimit.byteCount else { return false }
        return (try? await store.enforceStorageLimit(limit))?.isEmpty == false
    }

    /// - Parameter onRemoval: Called after a pass that removed cards, so whatever shows
    ///   them can catch up.
    public func start(interval: Duration? = nil, onRemoval: (@Sendable () async -> Void)? = nil) {
        guard loop == nil else { return }
        let period = interval ?? self.interval
        let store = self.store
        loop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: period)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                let report = try? await store.runCleanup(trigger: .periodic)
                let removedMore = await self?.applyRules() ?? false
                if removedMore || (report?.removedItemCount ?? 0) > 0 { await onRemoval?() }
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// One maintenance pass, for callers that schedule cleanup themselves.
    @discardableResult
    public func runCleanup(trigger: HistoryCleanupTrigger = .periodic, now: Date = Date()) async throws -> HistoryCleanupReport {
        try await store.runCleanup(trigger: trigger, now: now)
    }
}
