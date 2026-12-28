import AppKit
import SwiftUI
import KopiCore

/// Panel that hosts the clipboard interface.
///
/// A borderless panel cannot become key by default, and the panel has to take the
/// keyboard so typing and the shortcuts work as soon as it opens.
///
/// It takes the keyboard without making Kopi the active application. Activating used to
/// push the application in front aside, which could take its place back while the panel was
/// still opening; the panel then stayed without a keyboard, and the next request to open
/// it closed it instead.
class KopiPanel: NSPanel {
    /// Folding away, and done with the keyboard: a click on what is left of the panel must not bring
    /// it back.
    private var isLeaving = false
    /// The key that is down. One pressed together with ⌘ is not kept, since macOS never says that it
    /// is up again.
    private var heldKey: UInt16?
    override var canBecomeKey: Bool { !isLeaving }
    override var canBecomeMain: Bool { false }

    /// The panel reaches the display's top edge on a notched display, inside the strip
    /// macOS normally keeps for the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// The card sits inside the panel with room around it for its shadow.
    static func make() -> KopiPanel {
        let panel = KopiPanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
        panel.configure()
        return panel
    }

    static let style: NSWindow.StyleMask = [.borderless, .fullSizeContentView, .nonactivatingPanel]

    func configure() {
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        worksWhenModal = true
        animationBehavior = .none
        ignoresMouseEvents = false
    }

    /// Shows the panel above whatever is in front, and gives it the keyboard.
    func present() {
        isLeaving = false
        if !isKeyWindow { heldKey = nil }
        orderFrontRegardless()
        makeKey()
    }

    /// Gives the keyboard back to the application in front while the panel is still folding away, so
    /// that a quick ⌘V does not end up in here.
    ///
    /// macOS only hands it back for a window that leaves the screen. The panel does that and returns
    /// at once without the keyboard, which is drawn as a single change and cannot be seen.
    ///
    /// The key that closed the panel has to be up first. Its end belongs in here: there are web pages
    /// that send a message or close a dialog when Return or Esc is let go.
    func giveUpKeyboard() {
        isLeaving = true
        guard isKeyWindow, heldKey == nil else { return }
        orderOut(nil)
        orderFrontRegardless()
    }

    var isHoldingKey: Bool { isKeyWindow && heldKey != nil }

    /// Returns once the key that closed the panel is up, for a panel that has folded away before that.
    /// Somebody who keeps it down for longer means it, or has something lying on the keyboard.
    func keyIsUp() async {
        let end = ContinuousClock.now + .seconds(1)
        while isHoldingKey, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(8)) }
    }

    /// Told by whoever handles the keys, because those that mean something never get as far as this.
    func keyWentDown(_ event: NSEvent) { heldKey = event.modifierFlags.contains(.command) ? nil : event.keyCode }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        guard let heldKey else { return }
        // Once ⌘ is down as well, no application is told any more that the key is up, and the shortcut
        // that begins there is meant for the one in front.
        guard event.type == .keyUp && event.keyCode == heldKey || event.type == .flagsChanged && event.modifierFlags.contains(.command) else { return }
        self.heldKey = nil
        if isLeaving { giveUpKeyboard() }
    }
}

/// Transient message shown near the top of the display, for example after a paste that
/// could only be copied. It never takes focus and never accepts clicks.
@MainActor
final class PanelToastController {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    var usesDepthEffects = true
    /// Replaced in tests, which must not show anything.
    var makePanel: @MainActor () -> NSPanel = {
        NonActivatingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }

    func show(_ message: String, on display: PanelDisplayGeometry) {
        let panel = ensurePanel()
        let content = NSHostingView(rootView: PanelToastView(message: message).environment(\.kopiDepthEnabled, usesDepthEffects))
        // The panel is placed by its frame; the view must not resize it to its own idea.
        content.sizingOptions = []
        panel.contentView = content
        let size = PanelToastView.size(of: message)
        let width = max(200, size.width + 4)
        let height = max(38, size.height + 2)
        Announcement.post(message)
        panel.setFrame(
            CGRect(
                x: (display.frame.midX - width / 2).rounded(),
                y: display.panelTopY - height - 14,
                width: width,
                height: height
            ),
            display: false
        )
        panel.orderFront(nil)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.duration(of: message))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// Long enough to be read: about fifteen letters a second, after a moment to notice it.
    static func duration(of message: String) -> Duration { .seconds(max(2.4, 1 + Double(message.count) / 15)) }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = makePanel()
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        self.panel = panel
        return panel
    }
}

/// Panel that never becomes key, so a message can be shown while another application
/// keeps the keyboard.
final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Contents of the transient message.
struct PanelToastView: View {
    /// A longer message goes on in the next line.
    private static let maximumTextWidth: CGFloat = 420

    let message: String

    /// Room the message needs with all of its lines.
    @MainActor
    static func size(of message: String) -> CGSize {
        NSHostingController(rootView: PanelToastView(message: message)).sizeThatFits(in: CGSize(width: maximumTextWidth + 60, height: 400))
    }

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.kopiMovesInDepth) private var movesInDepth
    @StateObject private var isDown = PanelState(false)

    var body: some View {
        // It folds down from the edge it hangs under.
        toast
            .turned(isDown.value || !movesInDepth ? 0 : -80, axis: (x: 1, y: 0, z: 0), anchor: .top)
            .opacity(isDown.value || !movesInDepth ? 1 : 0)
            .onAppear { withAnimation(KopiDepth.settle) { isDown.value = true } }
    }

    private var toast: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(KopiTheme.accent)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(KopiTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 1)
                )
        )
        .padding(2)
    }
}
