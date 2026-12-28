import AppKit
import Combine

/// Tells when ⌘Z or ⇧⌘Z changed a text.
///
/// A text view reports what is typed to its delegate, but not what is undone. Without this the
/// draft behind an editor kept the text the user had just taken back, and saved that.
@MainActor
final class UndoObserver {
    private let subscription: AnyCancellable

    /// - Parameter undoManager: Asked each time, because a text view only has one while it is in a
    ///   window.
    init(undoManager: @escaping @MainActor () -> UndoManager?, changed: @escaping @MainActor () -> Void) {
        let center = NotificationCenter.default
        subscription = center.publisher(for: .NSUndoManagerDidUndoChange).merge(with: center.publisher(for: .NSUndoManagerDidRedoChange)).sink { notification in
            nonisolated(unsafe) let sender = notification.object
            MainActor.assumeIsolated {
                guard let manager = undoManager(), sender as? UndoManager === manager else { return }
                changed()
            }
        }
    }
}
