import AppKit

/// A text view that can live inside of SwiftUI however long its text is.
///
/// While a long text is laid out, its height is corrected again and again, and SwiftUI takes every
/// change of a frame for a reason to lay everything out once more. AppKit counts those rounds and
/// ends the application when there are more of them than views in the window, which opening the
/// editor on a few pages of formatted text was enough for. So only a few changes of the height are
/// let through at a time, more than typing ever makes, and the last of the others follows a moment
/// later.
class SteadyTextView: NSTextView {
    private static let changesAtOnce = 4
    private var changeCount = 0
    private var heldSize: NSSize?

    override func setFrameSize(_ newSize: NSSize) {
        guard window != nil, newSize.width == frame.width, newSize.height != frame.height else {
            // Newer than whatever is still waiting.
            heldSize = nil
            super.setFrameSize(newSize)
            return
        }
        guard changeCount < Self.changesAtOnce else {
            heldSize = newSize
            return
        }
        if changeCount == 0 {
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.letHeldSizeThrough() }
            }
        }
        changeCount += 1
        super.setFrameSize(newSize)
    }

    private func letHeldSizeThrough() {
        changeCount = 0
        guard let size = heldSize else { return }
        heldSize = nil
        setFrameSize(size)
    }
}
