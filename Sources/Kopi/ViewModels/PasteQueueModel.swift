import Combine
import Foundation
import KopiCore

/// The paste queue: cards are lined up in the panel or by copying, and one shortcut pastes
/// them in turn.
///
/// With permission to paste, the shortcut does all of it. Without, it puts the next card on the
/// clipboard, and ⌘V pastes that.
@MainActor
final class PasteQueueModel: ObservableObject {
    @Published private(set) var queue = PasteQueue()
    /// What the waiting cards are, once somebody looks at them.
    @Published private(set) var cards: [ClipboardItemID: ClipboardItemSummary] = [:]
    /// Told what happened, for a message on screen.
    var announce: (String) -> Void = { _ in }
    var sender = PasteSender()
    /// Copies a snippet whose blanks fill themselves in, such as the date, and reports whether the
    /// card was one. Nobody can be asked for the others in the middle of pasting.
    var copySnippet: (ClipboardItemID) async throws -> Bool = { _ in false }

    private let store: HistoryStore
    private let service: ClipboardService
    private let captureStatus: ClipboardCaptureStatus
    private var captureSubscription: AnyCancellable?
    private var isPasting = false
    /// Presses of the shortcut that are still to be answered.
    private var presses = 0
    /// An application reads the clipboard a moment after ⌘V reached it. The next card must not take
    /// the place of this one before that.
    var settlingTime = Duration.milliseconds(300)

    init(store: HistoryStore, service: ClipboardService, captureStatus: ClipboardCaptureStatus) {
        self.store = store
        self.service = service
        self.captureStatus = captureStatus
        captureSubscription = captureStatus.$latestCapture.compactMap { $0 }.sink { [weak self] signal in
            MainActor.assumeIsolated {
                guard let self, self.queue.collectsCopies else { return }
                self.queue.append([signal.summary.id])
            }
        }
    }

    func add(_ itemIDs: [ClipboardItemID]) { queue.append(itemIDs) }
    func remove(_ entryID: UUID) { queue.remove(entryID) }
    func move(_ entryID: UUID, by places: Int) { queue.move(entryID, by: places) }
    func reverse() { queue.reverse() }

    func loadCards() async {
        var loaded: [ClipboardItemID: ClipboardItemSummary] = [:]
        for itemID in Set(queue.entries.map(\.itemID)) { loaded[itemID] = (try? await store.summary(for: itemID)) ?? nil }
        guard !Task.isCancelled, cards != loaded else { return }
        cards = loaded
    }
    func forget(_ itemIDs: [ClipboardItemID]) { queue.removeCards(Set(itemIDs)) }
    func clear() { queue.clear() }

    /// Lets go of cards that expired, or were cleared, while they waited.
    func forgetMissingCards() async {
        var missing: Set<ClipboardItemID> = []
        for itemID in Set(queue.entries.map(\.itemID)) where await !exists(itemID) { missing.insert(itemID) }
        if !missing.isEmpty { queue.removeCards(missing) }
    }

    private func exists(_ itemID: ClipboardItemID) async -> Bool { (try? await store.summary(for: itemID)) ?? nil != nil }

    /// While this is on, everything copied joins the queue.
    func setCollects(_ collects: Bool) {
        guard queue.collectsCopies != collects else { return }
        queue.collectsCopies = collects
        if collects, captureStatus.state == .paused(.captureDisabled) { announce("Saving copies is paused. Resume it, and what you copy joins the queue") }
    }

    /// Pastes the card whose turn it is. Whoever presses the shortcut again before that is done gets
    /// the next one right after it.
    func pasteNext(shortcut: String) async {
        presses = min(presses + 1, 20)
        guard !isPasting else { return }
        isPasting = true
        defer { isPasting = false }
        while presses > 0 {
            presses -= 1
            if await pasteOne(shortcut: shortcut), presses > 0 || !queue.isEmpty { try? await Task.sleep(for: settlingTime) }
        }
    }

    /// Reports whether something was pasted.
    private func pasteOne(shortcut: String) async -> Bool {
        // Held keys would turn ⌘V into another shortcut, so they have to be up first. Until then the
        // clipboard is left as it is: it may still hold the card before.
        if sender.isAllowed() { await sender.waitForKeys() }
        // Pasting begins, so collecting is over: the cards pasted now must not line up again.
        queue.collectsCopies = false
        while let entry = queue.takeNext() {
            // A card may have been deleted, or expired, while it waited.
            guard await exists(entry.itemID) else { continue }
            let place = "\(queue.takenCount) of \(queue.totalCount)"
            do {
                let copy = try await copySnippet(entry.itemID) ? CardCopy(state: OwnCopyState(itemID: entry.itemID, changeCount: 0))
                    : try await service.copyCard(entry.itemID)
                let didPaste = await sender.paste()
                let rest = queue.isEmpty ? "Queue finished" : "\(shortcut) for the next one"
                if !copy.isComplete { announce(copy.message) }
                else { announce(didPaste ? "Pasted \(place). \(rest)" : "\(place) is on the clipboard. Press ⌘V, then \(rest.lowercasedFirst)") }
                return didPaste
            } catch {
                announce("\(place) skipped. \(userFacingDescription(error))")
            }
            return false
        }
        announce("The paste queue is empty")
        presses = 0
        return false
    }
}

private extension String {
    /// For the second half of a sentence. A shortcut such as ⌃⌥V stays as it is.
    var lowercasedFirst: String { self == "Queue finished" ? "you are done" : self }
}
