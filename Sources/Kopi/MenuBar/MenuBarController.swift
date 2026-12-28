import AppKit
import Foundation
import KopiCore

/// Menu bar item: a left click opens the panel, a right click opens the menu with the last
/// copies, Open, Clear History, Settings and Quit.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let toggle: () -> Void
    private let open: () -> Void
    private let togglePause: () -> Void
    private let pauseFor: (TimeInterval) -> Void
    private let recentCopies: () async -> [ClipboardItemSummary]
    private let thumbnail: (ClipboardItemSummary) async -> CGImage?
    private let use: (ClipboardItemID) -> Void
    private let queue: PasteQueueModel
    private let pasteNext: () -> Void
    private let showQueue: () -> Void
    private let openRecentlyDeleted: () -> Void
    private let clearHistory: () -> Void
    private let openSettings: () -> Void
    private let quit: () -> Void

    private var hotkey: HotkeyDefinition?
    private var isPaused = false
    private var pausedUntil: Date?
    private var pasteQueueHotkey: HotkeyDefinition?
    private let tooltipOwner = UUID()
    private var tooltipText = "Kopi — click to show or hide"
    private var tooltipTracking: NSTrackingArea?
    private var isPreparingMenu = false
    private var thumbnailTask: Task<Void, Never>?

    init(
        toggle: @escaping () -> Void,
        open: @escaping () -> Void,
        togglePause: @escaping () -> Void,
        pauseFor: @escaping (TimeInterval) -> Void,
        recentCopies: @escaping () async -> [ClipboardItemSummary],
        thumbnail: @escaping (ClipboardItemSummary) async -> CGImage?,
        use: @escaping (ClipboardItemID) -> Void,
        queue: PasteQueueModel,
        pasteNext: @escaping () -> Void,
        showQueue: @escaping () -> Void,
        openRecentlyDeleted: @escaping () -> Void,
        clearHistory: @escaping () -> Void,
        openSettings: @escaping () -> Void,
        quit: @escaping () -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.toggle = toggle
        self.open = open
        self.togglePause = togglePause
        self.pauseFor = pauseFor
        self.recentCopies = recentCopies
        self.thumbnail = thumbnail
        self.use = use
        self.queue = queue
        self.pasteNext = pasteNext
        self.showQueue = showQueue
        self.openRecentlyDeleted = openRecentlyDeleted
        self.clearHistory = clearHistory
        self.openSettings = openSettings
        self.quit = quit
        super.init()
        statusItem.button?.image = Self.symbol("doc.on.clipboard")
        statusItem.button?.toolTip = nil
        let tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil)
        statusItem.button?.addTrackingArea(tracking)
        tooltipTracking = tracking
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        _ = statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc(mouseEntered:) private func tooltipEntered(_ event: NSEvent) {
        guard statusItem.menu == nil else { return }
        KopiTooltipPresenter.shared.request(tooltipText, owner: tooltipOwner)
    }
    @objc(mouseExited:) private func tooltipExited(_ event: NSEvent) {
        KopiTooltipPresenter.shared.hide(owner: tooltipOwner)
    }

    var containsPointer: Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return rect.contains(NSEvent.mouseLocation)
    }

    func update(captureState: ClipboardCaptureState, settings: KopiSettings) {
        hotkey = settings.activeHotkey
        pasteQueueHotkey = settings.pasteQueueHotkey
        isPaused = captureState == .paused(.captureDisabled)
        pausedUntil = isPaused ? settings.capturePausedUntil : nil
        statusItem.button?.image = Self.symbol("doc.on.clipboard")
        // A dimmed mark shows at a glance that copies are not being saved.
        statusItem.button?.appearsDisabled = isPaused
        tooltipText = Self.tooltip(for: captureState)
        if let pausedUntil { tooltipText += " until \(Self.time(pausedUntil))" }
    }

    private static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    // MARK: - Clicking

    /// A plain click opens the panel; a secondary or control click opens the menu
    /// under the status item.
    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else {
            toggle()
            return
        }
        let requestsMenu = event.type == .rightMouseUp
            || event.type == .rightMouseDown
            || event.modifierFlags.contains(.control)
            || event.clickCount > 1
        if requestsMenu {
            guard !isPreparingMenu else { return }
            isPreparingMenu = true
            KopiTooltipPresenter.shared.hideAll()
            Task { @MainActor in
                let cards = await recentCopies()
                // A menu goes on until it is closed. Opened from within a task, everything else that
                // waits for the main thread would wait for that as well.
                RunLoop.main.perform { MainActor.assumeIsolated { self.presentMenu(with: cards) } }
            }
        } else {
            toggle()
        }
    }

    private func presentMenu(with cards: [ClipboardItemSummary]) {
        isPreparingMenu = false
        guard let button = statusItem.button else { return }
        // Let NSStatusItem place and track its own menu. A manual popUp above the
        // button is clamped to the screen and can turn into a clipped, scrolling menu.
        let menu = makeMenu(recentCopies: cards)
        menu.delegate = self
        statusItem.menu = menu
        button.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        thumbnailTask?.cancel()
        // Restore the ordinary click-to-toggle action after native menu tracking ends.
        statusItem.menu = nil
        statusItem.button?.highlight(false)
    }

    // MARK: - Menu

    func makeMenu(recentCopies cards: [ClipboardItemSummary]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let openItem = NSMenuItem(title: "Open Kopi", action: #selector(openSelected), keyEquivalent: "")
        openItem.target = self
        if let hotkey {
            openItem.keyEquivalent = hotkey.keyLabel.lowercased()
            openItem.keyEquivalentModifierMask = Self.eventModifiers(from: hotkey.modifiers)
        }
        menu.addItem(openItem)

        menu.addItem(.separator())

        addRecentCopies(cards, to: menu)

        if isPaused {
            let resume = NSMenuItem(title: "Resume Saving Copies", action: #selector(togglePauseSelected), keyEquivalent: "")
            resume.target = self
            menu.addItem(resume)
            if let pausedUntil {
                let note = NSMenuItem(title: "Paused until \(Self.time(pausedUntil))", action: nil, keyEquivalent: "")
                note.isEnabled = false
                menu.addItem(note)
            }
        } else {
            let pauseItem = NSMenuItem(title: "Pause Saving Copies", action: nil, keyEquivalent: "")
            let durations = NSMenu()
            durations.autoenablesItems = false
            for minutes in [5, 15, 60] {
                let item = NSMenuItem(title: minutes == 60 ? "For 1 Hour" : "For \(minutes) Minutes", action: #selector(pauseForSelected(_:)), keyEquivalent: "")
                item.tag = minutes
                item.target = self
                durations.addItem(item)
            }
            durations.addItem(.separator())
            let open = NSMenuItem(title: "Until I Resume", action: #selector(togglePauseSelected), keyEquivalent: "")
            open.target = self
            durations.addItem(open)
            pauseItem.submenu = durations
            menu.addItem(pauseItem)
        }

        addQueueItems(to: menu)

        let deletedItem = NSMenuItem(title: "Recently Deleted…", action: #selector(recentlyDeletedSelected), keyEquivalent: "")
        deletedItem.target = self
        menu.addItem(deletedItem)

        let clearItem = NSMenuItem(title: "Clear History…", action: #selector(clearHistorySelected), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsSelected), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = .command
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Kopi", action: #selector(quitSelected), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = .command
        quitItem.target = self
        menu.addItem(quitItem)
        return menu
    }

    /// The cards copied last, to have one of them again without opening the panel.
    private func addRecentCopies(_ cards: [ClipboardItemSummary], to menu: NSMenu) {
        guard !cards.isEmpty else { return }
        menu.addItem(.sectionHeader(title: "Recent Copies"))
        let items = Self.items(for: cards, target: self, action: #selector(recentCopySelected(_:)))
        items.forEach(menu.addItem)
        menu.addItem(.separator())
        // Pictures follow while the menu is open already.
        thumbnailTask = Task { @MainActor [thumbnail] in
            for (card, item) in zip(cards, items) where card.kind == .image {
                guard let picture = await thumbnail(card), !Task.isCancelled else { continue }
                let scale = min(40 / CGFloat(picture.width), 24 / CGFloat(picture.height))
                item.image = NSImage(cgImage: picture, size: NSSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale))
            }
        }
    }

    static func items(for cards: [ClipboardItemSummary], target: AnyObject, action: Selector) -> [NSMenuItem] {
        cards.enumerated().map { index, card in
            let item = NSMenuItem(title: title(of: card), action: action, keyEquivalent: index < 9 ? "\(index + 1)" : "")
            item.representedObject = card.id.rawValue
            item.target = target
            item.image = ClipboardColor.parse(card.excerpt).map(swatch) ?? AppIcons.menuImage(for: card.sourceApp?.bundleIdentifier)
                ?? NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
            return item
        }
    }

    /// One line, short enough for a menu.
    static func title(of card: ClipboardItemSummary) -> String {
        let title = card.displayTitle.split(whereSeparator: \.isNewline).joined(separator: " ")
        return title.count > 46 ? title.prefix(45).trimmingCharacters(in: .whitespaces) + "…" : title
    }

    private static func swatch(_ color: ClipboardColor) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            NSColor(srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255, alpha: color.alpha).setFill()
            shape.fill()
            NSColor.tertiaryLabelColor.setStroke()
            shape.stroke()
            return true
        }
    }

    /// The paste queue, for whoever collects copies without opening the panel.
    private func addQueueItems(to menu: NSMenu) {
        menu.addItem(.separator())
        let waiting = queue.queue.entries.count
        let collect = NSMenuItem(title: queue.queue.collectsCopies ? "Stop Collecting for the Paste Queue" : "Collect Copies for the Paste Queue",
                                 action: #selector(collectSelected), keyEquivalent: "")
        collect.target = self
        menu.addItem(collect)
        if waiting > 0 {
            let next = NSMenuItem(title: "Paste Next (\(waiting) waiting)", action: #selector(pasteNextSelected), keyEquivalent: "")
            if let pasteQueueHotkey {
                next.keyEquivalent = pasteQueueHotkey.keyLabel.lowercased()
                next.keyEquivalentModifierMask = Self.eventModifiers(from: pasteQueueHotkey.modifiers)
            }
            next.target = self
            menu.addItem(next)
            let show = NSMenuItem(title: "Show the Paste Queue…", action: #selector(showQueueSelected), keyEquivalent: "")
            show.target = self
            menu.addItem(show)
            let clear = NSMenuItem(title: "Empty the Paste Queue", action: #selector(clearQueueSelected), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }
        menu.addItem(.separator())
    }

    /// The mark in the menu bar.
    ///
    /// It is the same glyph as the application icon, drawn as a template image so
    /// macOS paints it in the colour of the menu bar and inverts it when the item
    /// is highlighted. A build without a bundle falls back to the system symbol.
    private static func symbol(_ name: String) -> NSImage? {
        if let bundled = Bundle.main.image(forResource: "MenuBarTemplate") {
            // The mark is drawn at thirty-two pixels and shown at sixteen points,
            // which is the size a menu bar item expects.
            bundled.size = NSSize(width: 16, height: 16)
            bundled.isTemplate = true
            return bundled
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Kopi")
        image?.isTemplate = true
        return image
    }

    /// The tooltip only reports a capture loop that is not saving copies.
    private static func tooltip(for state: ClipboardCaptureState) -> String {
        switch state {
        case .running, .idle:
            return "Kopi — click to show or hide"
        case .paused, .blocked:
            return "Kopi — \(state.displayName)"
        }
    }

    private static func eventModifiers(from modifiers: HotkeyModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        return flags
    }

    // MARK: - Actions

    @objc private func openSelected() { open() }
    @objc private func togglePauseSelected() { togglePause() }
    @objc private func pauseForSelected(_ sender: NSMenuItem) { pauseFor(TimeInterval(sender.tag * 60)) }
    @objc private func collectSelected() { queue.setCollects(!queue.queue.collectsCopies) }
    @objc private func pasteNextSelected() { pasteNext() }
    @objc private func showQueueSelected() { showQueue() }
    @objc private func recentCopySelected(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        use(ClipboardItemID(rawValue: id))
    }
    @objc private func clearQueueSelected() { queue.clear() }
    @objc private func recentlyDeletedSelected() { openRecentlyDeleted() }
    @objc private func clearHistorySelected() { clearHistory() }
    @objc private func openSettingsSelected() { openSettings() }
    @objc private func quitSelected() { quit() }
}
