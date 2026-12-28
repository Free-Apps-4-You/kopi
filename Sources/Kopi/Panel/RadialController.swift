import AppKit
import SwiftUI
import KopiCore

/// Which cards are on the wheel.
enum RadialSource: String, CaseIterable, Identifiable {
    case recent, pinned, collection
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self { case .recent: "clock"; case .pinned: "pin.fill"; case .collection: "tray.full.fill" }
    }

    var emptyMessage: String {
        switch self {
        case .recent: "Copy something to get started."
        case .pinned: "No pinned cards yet"
        case .collection: "The collection is empty"
        }
    }

    func query(page: HistoryPage) -> HistoryQuery {
        switch self {
        case .recent: HistoryQuery(includesCollection: false, page: page)
        case .pinned: HistoryQuery(scope: .pinned, sort: .recentlyPinned, page: page)
        case .collection: HistoryQuery(scope: .collection, page: page)
        }
    }
}

@MainActor
final class RadialState: ObservableObject {
    @Published var source = RadialSource.recent
    @Published var options = RadialOptions.default
    /// The card is also pasted, not only copied.
    @Published var pastesDirectly = false
    @Published var items: [ClipboardItemSummary] = []
    @Published var selected: Int?
    @Published var controlsY = RadialGeometry.dockCenterY
    @Published var page = 0
    /// The page whose cards are on the wheel, which follows `page` once they are loaded.
    @Published var shownPage = 0
    @Published var usesDepthEffects = true
    /// The wheel stays open without the key being held.
    @Published var isLatched = false
    @Published var totalCount = 0
    @Published var loading = false
    @Published var presented = false
    @Published var trigger = RadialTrigger.optionSpace
    @Published var message = "No cards here yet"
    var pageCount: Int { max(1, (totalCount + options.segmentCount - 1) / options.segmentCount) }
    var selectedItem: ClipboardItemSummary? {
        guard let selected, items.indices.contains(selected), !loading else { return nil }
        return items[selected]
    }
}

/// A held Carbon shortcut avoids requesting Input Monitoring just to open the ring.
@MainActor
final class RadialController {
    private let store: HistoryStore
    private let service: ClipboardService
    private let previews: PreviewStore
    private weak var clipboardPanel: PanelController?
    private let hotkey = GlobalHotKey(identifier: 2)
    let state = RadialState()
    let toast = PanelToastController()
    private var window: KopiPanel?
    /// Replaced in tests, which must neither show anything nor take the keyboard.
    var makePanel: @MainActor () -> KopiPanel = KopiPanel.make
    private var timer: Timer?
    private var monitor: Any?
    private var resignObserver: (any NSObjectProtocol)?
    private var target: NSRunningApplication?
    private var generation = UUID()
    private var loadTask: Task<Void, Never>?
    private var lastScroll = Date.distantPast
    private(set) var center = NSPoint.zero
    private var activationPoint = NSPoint.zero
    private var lastPointer = NSPoint.zero
    private(set) var isOpen = false
    /// Replaced in tests, which cannot move the pointer.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// Kept in the state alone: the wheel explains itself differently while nothing is held.
    private var isLatched: Bool {
        get { state.isLatched }
        set { state.isLatched = newValue }
    }
    private var keyboardWatch = KeyboardWatch()
    private var openedAt = Date.distantPast
    private var keepsSelection = false
    private var cache: [CacheKey: HistoryPageResult] = [:]
    private struct CacheKey: Hashable {
        let source: RadialSource
        let page: Int
    }
    var pasteSender = PasteSender()
    /// Points on screen for one point of the wheel's own geometry.
    private var scale: CGFloat { CGFloat(state.options.size.scale) }

    init(store: HistoryStore, service: ClipboardService, previews: PreviewStore, panel: PanelController) {
        self.store = store
        self.service = service
        self.previews = previews
        clipboardPanel = panel
    }

    func configure(enabled: Bool, trigger: RadialTrigger, usesDepthEffects: Bool, options: RadialOptions, pastesDirectly: Bool) {
        if state.options != options {
            finish(commit: false)
            state.options = options
        }
        state.pastesDirectly = pastesDirectly
        if state.usesDepthEffects != usesDepthEffects { state.usesDepthEffects = usesDepthEffects }
        toast.usesDepthEffects = usesDepthEffects
        if !enabled || state.trigger != trigger { finish(commit: false) }
        state.trigger = trigger
        let registered = hotkey.register(enabled ? trigger.hotkey : nil,
            onPress: { [weak self] in self?.press() },
            onRelease: { [weak self] in self?.release() })
        if enabled && !registered {
            toast.show("Radial shortcut \(trigger.title) is already in use", on: ScreenGeometry.displayUnderPointer())
        }
    }

    /// The panel is about to open, and there is only one keyboard for both.
    func makeWay() { finish(commit: false, restoreFocus: false) }

    /// From a button, with no key to let go of, so the wheel stays until it is used.
    func show() {
        open()
        isLatched = isOpen
    }

    /// A second press takes what is selected on a wheel that stayed open.
    func press() {
        if isOpen, isLatched { finish(commit: true) } else { open() }
    }

    func release() {
        guard isOpen, !isLatched else { return }
        if RadialHold.staysOpen(after: Date().timeIntervalSince(openedAt), hasSelection: state.selected != nil) {
            isLatched = true
            PanelDiagnostics.event("Radial picker stays open after a tap")
        } else {
            finish(commit: true)
        }
    }

    private func open() {
        guard !isOpen, clipboardPanel?.isVisible != true else { return }
        isOpen = true
        isLatched = false
        openedAt = Date()
        keyboardWatch = KeyboardWatch()
        PanelDiagnostics.event("Opening radial picker")
        generation = UUID()
        cache.removeAll()
        target = NSWorkspace.shared.frontmostApplication
        state.source = .recent
        state.page = 0
        state.shownPage = 0
        state.totalCount = 0
        state.items = []
        state.selected = nil
        state.controlsY = RadialGeometry.dockCenterY
        state.presented = false
        let pointer = self.pointer()
        let screen = ScreenGeometry.screen(at: pointer) ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 800)
        let width = CGFloat(RadialGeometry.windowWidth) * scale
        let height = CGFloat(RadialGeometry.windowHeight) * scale
        let above = CGFloat(RadialGeometry.wheelCenterY) * scale
        let below = height - above
        center = NSPoint(x: min(max(pointer.x, bounds.minX + width / 2), bounds.maxX - width / 2),
                         y: min(max(pointer.y, bounds.minY + below), bounds.maxY - above))
        let window = self.window ?? makePanel()
        self.window = window
        window.contentView = RadialWindowContent(rootView: RadialView(state: state, previews: previews,
            choose: { [weak self] index in self?.finish(commit: true, chosen: index) },
            page: { [weak self] delta in self?.switchPage(delta) },
            show: { [weak self] source in self?.show(source) },
            cancel: { [weak self] in self?.finish(commit: false) }))
        window.setFrame(NSRect(x: center.x - width / 2, y: center.y - below, width: width, height: height), display: true)
        window.present()
        activationPoint = pointer
        lastPointer = pointer
        load()
        state.presented = true
        (window.contentView as? RadialWindowContent)?.setPresented(true)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardDidLeave() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown { return self.handleKey(event) ? nil : event }
            if event.type == .rightMouseDown { self.finish(commit: false); return nil }
            if event.type == .leftMouseDown, event.window !== self.window {
                self.finish(commit: false, restoreFocus: false); return event
            }
            if event.type == .leftMouseDown, event.window === self.window {
                let pointer = self.pointer()
                let x = (pointer.x - self.center.x) / self.scale
                let y = (pointer.y - self.center.y) / self.scale
                let dockTop = CGFloat(self.state.controlsY - RadialGeometry.wheelCenterY - 36)
                let dockBottom = CGFloat(RadialGeometry.windowHeight - RadialGeometry.wheelCenterY)
                let inDock = abs(x) < 180 && y < -dockTop && y > -dockBottom
                let inCancel = hypot(x, y) < RadialGeometry.cancelRadius
                if hypot(x, y) > RadialGeometry.outerRadius * RadialGeometry.hoverScale + 1 && !inDock && !inCancel {
                    self.finish(commit: false); return nil
                }
            }
            if event.type == .scrollWheel {
                guard event.momentumPhase.isEmpty else { return nil }
                let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                let delta = horizontal ? event.scrollingDeltaX : event.scrollingDeltaY
                if abs(delta) > 1, Date().timeIntervalSince(self.lastScroll) > 0.2 {
                    self.lastScroll = Date()
                    self.switchPage(delta < 0 ? 1 : -1)
                }
                return nil
            }
            return event
        }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSelection() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The wheel closes when the user goes somewhere else, not because the application behind
    /// it reached for the keyboard while the shortcut is still held.
    private func keyboardDidLeave() {
        let opening = openedAt
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardWatch.settlingTime) { [weak self] in
            guard let self, self.isOpen, self.openedAt == opening, self.window?.isKeyWindow == false else { return }
            if self.keyboardWatch.response(closesOnOutsideClick: true) == .takeBack {
                self.window?.present()
            } else {
                self.finish(commit: false, restoreFocus: false)
            }
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        window?.keyWentDown(event)
        // Letters by what the key types without ⌥, which is often still held and turns them into
        // other characters.
        switch PanelKeyBindings.shortcutKeyCode(event.keyCode, characters: event.charactersIgnoringModifiers ?? "") {
        case 53: finish(commit: false)
        case 36, 76: finish(commit: true)
        case 123: switchPage(-1)
        case 124: switchPage(1)
        case 48: selectNext(backwards: event.modifierFlags.contains(.shift))
        case 15 where state.trigger != .optionR || isLatched: show(.recent)
        case 35: show(.pinned)
        case 8: show(.collection)
        case 125, 126: selectNext(backwards: event.keyCode == 126)
        default:
            // By their place too: some layouts need ⇧ for the digits of the top row. The others are
            // those of a number pad.
            let digit = PanelKeyBindings.digitKeyCodes.firstIndex(of: event.keyCode).map { $0 + 1 } ?? event.charactersIgnoringModifiers?.first?.wholeNumberValue
            if let number = digit,
               (1...state.options.segmentCount).contains(number), state.items.indices.contains(number - 1), !state.loading {
                state.selected = number - 1
                lastPointer = pointer()
            } else { return false }
        }
        return true
    }

    func updateSelection() {
        guard !state.loading else { return }
        let pointer = self.pointer()
        guard hypot(pointer.x - lastPointer.x, pointer.y - lastPointer.y) > 0.5 else { return }
        lastPointer = pointer
        let selection = selection(at: pointer)
        if state.selected != selection { state.selected = selection }
    }

    private func selection(at pointer: NSPoint) -> Int? {
        let x = (pointer.x - center.x) / scale
        let y = (pointer.y - center.y) / scale
        let isAtOrigin = hypot(pointer.x - activationPoint.x, pointer.y - activationPoint.y) < state.options.activationDistance
        let controlsBoundary = CGFloat(state.controlsY - RadialGeometry.wheelCenterY - 36)
        return isAtOrigin || y < -controlsBoundary ? nil
            : RadialSelection.index(x: x, y: y, count: state.items.count, previous: state.selected, cancelRadius: state.options.cancelRadius)
    }

    private func selectNext(backwards: Bool) {
        guard !state.loading, !state.items.isEmpty else { return }
        let count = state.items.count
        let index = state.selected ?? (backwards ? 0 : -1)
        state.selected = (index + (backwards ? count - 1 : 1)) % count
        lastPointer = pointer()
    }

    private func show(_ source: RadialSource) {
        guard state.source != source else { return }
        state.source = source
        state.page = 0
        load()
    }

    func switchPage(_ delta: Int) {
        guard !state.loading else { return }
        let page = min(max(state.page + delta, 0), state.pageCount - 1)
        guard page != state.page else { return }
        state.page = page
        keepsSelection = state.selected != nil
        load()
    }

    private func load() {
        loadTask?.cancel()
        generation = UUID()
        let token = generation
        let query = state.source.query(page: HistoryPage(offset: state.page * state.options.segmentCount, limit: state.options.segmentCount))
        let key = CacheKey(source: state.source, page: state.page)
        state.selected = nil
        state.loading = true
        lastPointer = pointer()
        if let cached = cache[key] { apply(cached); return }
        loadTask = Task { @MainActor [weak self, store] in
            do {
                let result = try await store.page(query)
                guard let self, self.isOpen, self.generation == token, !Task.isCancelled else { return }
                self.cache[key] = result
                self.apply(result)
            } catch {
                guard let self, self.isOpen, self.generation == token else { return }
                self.state.items = []
                self.state.totalCount = 0
                self.state.loading = false
                self.state.message = "Couldn’t load cards. Reopen to retry."
            }
        }
    }

    private func apply(_ result: HistoryPageResult) {
        state.shownPage = state.page
        state.items = result.items
        state.totalCount = result.totalCount
        state.loading = false
        state.message = state.source.emptyMessage
        // Leafing through the pages with the pointer resting on a card means the card that comes to
        // lie under it. Without a selection, letting go would copy nothing.
        if keepsSelection { state.selected = selection(at: pointer()) }
        keepsSelection = false
    }

    private func finish(commit: Bool, restoreFocus: Bool = true, chosen: Int? = nil) {
        guard isOpen else { return }
        if commit {
            if let chosen { state.selected = chosen } else { updateSelection() }
        }
        let item = commit ? state.selectedItem : nil
        PanelDiagnostics.event("Closing radial picker: \(item != nil ? "copying" : (commit ? "nothing selected" : "cancelled"))")
        isOpen = false
        generation = UUID()
        loadTask?.cancel()
        timer?.invalidate(); timer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }; resignObserver = nil
        state.presented = false
        (window?.contentView as? RadialWindowContent)?.setPresented(false)
        let window = window
        if restoreFocus { window?.giveUpKeyboard() }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let delay: Duration = reduced || !restoreFocus ? .zero : .milliseconds(110)
        let closing = generation
        let target = target
        // The card is on the clipboard before the wheel has faded. Whoever lets go and presses ⌘V
        // right away does not wait for that.
        let copying = item.map { item in
            Task { @MainActor [service, clipboardPanel, pastes = state.pastesDirectly] () throws -> CardCopy? in
                guard let clipboardPanel else { return try await service.copyCard(item.id) }
                return try await clipboardPanel.copyFromOutside(item.id, thenPaste: pastes)
            }
        }
        Task { @MainActor [self] in
            if delay != .zero { try? await Task.sleep(for: delay) }
            await window?.keyIsUp()
            let canRestore = generation == closing && !isOpen
            if canRestore { window?.orderOut(nil) }
            guard let copying else {
                if canRestore, restoreFocus, NSApp.isActive, let target, target.processIdentifier != ProcessInfo.processInfo.processIdentifier { target.activate() }
                return
            }
            do {
                // Asked for its blanks in the panel, which has the keyboard now.
                guard let copy = try await copying.value else { return }
                if generation == closing, !isOpen, restoreFocus, NSApp.isActive, let target, !target.isTerminated { target.activate() }
                if state.pastesDirectly, copy.isComplete, generation == closing, !isOpen, restoreFocus {
                    try? await Task.sleep(for: .milliseconds(60))
                    if !isOpen, await pasteSender.paste() { return }
                }
                toast.show(copy.message, on: ScreenGeometry.displayUnderPointer())
            } catch {
                toast.show(userFacingDescription(error), on: ScreenGeometry.displayUnderPointer())
            }
        }
    }
}
