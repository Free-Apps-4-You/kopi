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
    /// Told what happened, for a message on screen.
    var announce: (String) -> Void = { _ in }
    var sender = PasteSender()

    private let store: HistoryStore
    private let service: ClipboardService
    private var captureSubscription: AnyCancellable?
    private var isPasting = false

    init(store: HistoryStore, service: ClipboardService, captureStatus: ClipboardCaptureStatus) {
        self.store = store
        self.service = service
        captureSubscription = captureStatus.$latestCapture.compactMap { $0 }.sink { [weak self] signal in
            MainActor.assumeIsolated {
                guard let self, self.queue.collectsCopies else { return }
                self.queue.append([signal.summary.id])
            }
        }
    }

    func add(_ itemIDs: [ClipboardItemID]) { queue.append(itemIDs) }
    func remove(_ entryID: UUID) { queue.remove(entryID) }
    func forget(_ itemIDs: [ClipboardItemID]) { queue.removeCards(Set(itemIDs)) }
    func clear() { queue.clear() }

    /// While this is on, everything copied joins the queue.
    func setCollects(_ collects: Bool) {
        guard queue.collectsCopies != collects else { return }
        queue.collectsCopies = collects
    }

    func pasteNext(shortcut: String) async {
        guard !isPasting else { return }
        isPasting = true
        defer { isPasting = false }
        // Pasting begins, so collecting is over: the cards pasted now must not line up again.
        queue.collectsCopies = false
        while let entry = queue.takeNext() {
            // A card may have been deleted, or expired, while it waited.
            guard (try? await store.summary(for: entry.itemID)) ?? nil != nil else { continue }
            let place = "\(queue.takenCount) of \(queue.totalCount)"
            do {
                let copy = try await service.copyCard(entry.itemID)
                let didPaste = await sender.paste()
                let rest = queue.isEmpty ? "Queue finished" : "\(shortcut) for the next one"
                if !copy.isComplete { announce(copy.message) }
                else { announce(didPaste ? "Pasted \(place). \(rest)" : "\(place) is on the clipboard. Press ⌘V, then \(rest.lowercasedFirst)") }
            } catch {
                announce("\(place) skipped. \(userFacingDescription(error))")
            }
            return
        }
        announce("The paste queue is empty")
    }
}

private extension String {
    /// For the second half of a sentence. A shortcut such as ⌃⌥V stays as it is.
    var lowercasedFirst: String { self == "Queue finished" ? "you are done" : self }
}
