import AppKit
import Combine
import QuartzCore
import SwiftUI
import KopiCore

/// Commands the panel content asks of the window layer.
///
/// The closures capture the controller
/// weakly, so the hosted view never keeps its own window alive.
struct PanelCommands: Sendable {
    var copy: @MainActor (ClipboardItemID) -> Void
    var open: @MainActor (ClipboardItemID) -> Void = { _ in }
    var reveal: @MainActor (ClipboardItemID) -> Void = { _ in }
    var dismiss: @MainActor () -> Void
    var openSettings: @MainActor () -> Void
}

/// The panel window: placement, activation, focus restoration, shortcuts and dismissal.
@MainActor
final class PanelController: NSObject {
    private let model: PanelViewModel
    private let service: ClipboardService
    private let settings: KopiSettingsStore
    private let toast = PanelToastController()

    private var panel: KopiPanel?
    private var placement: PanelPlacement?
    private var keyMonitor: Any?
    private var globalClickMonitor: Any?
    private var paddingClickMonitor: Any?
    private var previousApplication: NSRunningApplication?
    private var isOpening = false
    private var isClosing = false
    private var visibilityGeneration = UUID()
    private var presentationIntent = WindowPresentationIntent()
    private var authenticationSubscription: AnyCancellable?
    private var keyboardWatch = KeyboardWatch()
    private var dismissCompletions: [@MainActor () -> Void] = []
    var isPointerOverMenuBarItem: (() -> Bool)?

    /// Called after the panel becomes visible or is dismissed, so the hover monitor can
    /// pause and resume.
    var onVisibilityChange: ((Bool) -> Void)?

    init(model: PanelViewModel, service: ClipboardService, settings: KopiSettingsStore) {
        self.model = model
        self.service = service
        self.settings = settings
        super.init()
        // macOS takes the keyboard to ask for Touch ID or a password, and then returns it to
        // the application in front, which is not Kopi.
        authenticationSubscription = model.passwords.$isBusy
            .removeDuplicates()
            .dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.confirmKeyboard() }
            }
    }

    var isVisible: Bool { isOpening || (!isClosing && (panel?.isVisible ?? false)) }

    /// Builds the panel ahead of the first reveal, so the first hover or hot key opening
    /// is as fast as every later one.
    func prepare() {
        _ = ensurePanel()
    }

    /// Draws the loaded cards once while nobody is waiting, so the first opening is as
    /// quick as every later one.
    ///
    /// A window only prepares its drawing when it is on screen. This one is shown for a
    /// moment beyond the edge of every display, fully transparent, and never takes the
    /// keyboard.
    func prerender() {
        guard !isVisible, !isClosing, let panel else { return }
        let generation = visibilityGeneration
        position(panel)
        let edge = NSScreen.screens.map(\.frame.minX).min() ?? 0
        panel.setFrameOrigin(NSPoint(x: edge - panel.frame.width - 1000, y: panel.frame.minY))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
        // An opening that began meanwhile has placed and shown the panel itself.
        guard visibilityGeneration == generation else { return }
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    // MARK: - Opening and closing

    /// The shortcut and the menu bar item. A panel that is on screen but has lost the
    /// keyboard is brought back rather than closed: whoever asks for Kopi wants to see it.
    func toggle() {
        if isVisible, isOpening || panel?.isKeyWindow == true {
            dismiss(reason: "toggled")
        } else {
            summon(from: "shortcut or menu bar")
        }
    }

    /// Opens the panel, or brings back one that is already open without the keyboard.
    private func summon(from source: String) {
        guard isVisible else {
            open(from: source)
            return
        }
        PanelDiagnostics.event("Brought back from \(source)")
        panel?.present()
        focusSearchField()
    }

    /// Opens the panel from the hot key or the menu bar item.
    ///
    /// The window is ordered front on the next main-actor turn: the opening token has
    /// been published before that, so SwiftUI commits the content's reset state while
    /// the panel is still hidden. Once the shell is front, the reveal token starts the
    /// content's entrance.
    func open(from source: String = "application") {
        guard !isVisible else {
            summon(from: source)
            return
        }
        guard presentationIntent.requestPanel() else {
            PanelDiagnostics.event("Not opened from \(source): Settings is about to open")
            return
        }
        PanelDiagnostics.event("Opening from \(source)")
        let generation = UUID()
        visibilityGeneration = generation
        isOpening = true
        isClosing = false
        captureFrontmostApplication()
        keyboardWatch = KeyboardWatch()
        model.panelDidOpen()
        let panel = ensurePanel()
        position(panel)
        panel.contentView?.layoutSubtreeIfNeeded()
        addMonitors()
        onVisibilityChange?(true)
        Task { @MainActor [self] in
            await model.settleBeforeReveal()
            guard visibilityGeneration == generation, isOpening else { return }
            let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let duration = reducedMotion ? 0 : settings.settings.animationSpeed.openingDuration
            panel.alphaValue = 1
            // Before the animation, which finishes at once under Reduce Motion: the entrance
            // has to have begun before it can be over.
            model.panelDidReveal()
            // Started before the window is ordered front: the other way round, the finished
            // panel could be on screen for one frame before it began to unfold.
            WindowTransition.animate(panel.contentView, opening: true, fromTop: true, duration: duration, sourceWidth: placement?.triggerRect.width,
                                     inDepth: settings.settings.usesDepthEffects) { [weak self] in
                guard let self, self.visibilityGeneration == generation else { return }
                self.isOpening = false
                self.model.entranceDidFinish(token: self.model.revealToken)
                self.confirmKeyboard()
            }
            panel.present()
            focusSearchField()
            // Reassert after status-menu tracking and the field editor have settled.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.visibilityGeneration == generation, self.isVisible else { return }
                panel.makeKey()
                self.focusSearchField()
            }
        }
    }

    /// Opens the panel because the pointer rested at the notch. The pointer is already
    /// over the trigger area, so the frontmost application is whichever one the user
    /// was working in.
    func openFromHover() {
        summon(from: "notch")
    }

    /// The keyboard can be elsewhere at two moments when losing it does not close the panel:
    /// while it is still unfolding, and while macOS asks for authentication. Afterwards the
    /// panel has to have it.
    private func confirmKeyboard() {
        guard let panel, isVisible, !isOpening, !panel.isKeyWindow, NSApp.keyWindow == nil else { return }
        PanelDiagnostics.event("Taking the keyboard back")
        panel.present()
        focusSearchField()
    }

    func dismiss(restoreFocus: Bool = true, reason: String = "closed") {
        PanelDiagnostics.event("Closing: \(reason)")
        if model.hasActiveEditor {
            panel?.present()
            model.requestLeavingEditor { [weak self] in self?.performDismiss(restoreFocus: true) }
            return
        }
        performDismiss(restoreFocus: restoreFocus)
    }

    /// Every Settings entry point uses this handoff, including an already-open
    /// Settings window. Keep the previous app's focus out of the transition.
    var isHandingOffToSettings: Bool { presentationIntent.isHandingOffToSettings }

    func shouldFocusSettingsOnReopen(settingsAreVisible: Bool) -> Bool {
        presentationIntent.shouldFocusSettingsOnReopen(settingsAreVisible: settingsAreVisible)
    }

    func showSettings(_ show: @escaping @MainActor () -> Void) {
        PanelDiagnostics.event("Settings handoff requested")
        model.requestLeavingEditor { [weak self] in
            guard let self else { return }
            self.model.passwords.lock()
            let request = self.presentationIntent.requestSettings()
            self.performDismiss(restoreFocus: false) { [weak self] in
                guard let self, self.presentationIntent.isCurrentSettingsRequest(request) else { return }
                // An existing Settings window can activate this accessory app.
                // Keep passive reopen/activation callbacks out of that handoff.
                self.panel?.orderOut(nil)
                show()
                self.panel?.orderOut(nil)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.presentationIntent.isCurrentSettingsRequest(request) else { return }
                    self.panel?.orderOut(nil)
                    self.presentationIntent.finishSettingsRequest(request)
                    PanelDiagnostics.event("Settings handoff finished; panel visible: \(self.panel?.isVisible ?? false)")
                }
            }
        }
    }

    private func performDismiss(restoreFocus: Bool, completion: (@MainActor () -> Void)? = nil) {
        KopiTooltipPresenter.shared.hideAll()
        // Kept across a dismissal that replaces this one: Settings waits for the panel to be
        // gone, and opening Kopi stays blocked until it has been told.
        if let completion { dismissCompletions.append(completion) }
        guard let panel else { finishDismissal(); return }
        let wasPresented = isOpening || isClosing || panel.isVisible
        let generation = UUID()
        visibilityGeneration = generation
        isOpening = false
        isClosing = true
        removeMonitors()
        model.panelDidClose()
        if restoreFocus { self.restoreFocus() }
        let duration = !wasPresented || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : settings.settings.animationSpeed.closingDuration
        WindowTransition.animate(panel.contentView, opening: false, fromTop: true, duration: duration, sourceWidth: placement?.triggerRect.width,
                                 inDepth: settings.settings.usesDepthEffects)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visibilityGeneration == generation else { return }
                panel.orderOut(nil)
                WindowTransition.clear(panel.contentView)
                PanelDiagnostics.event("Panel ordered out; visible: \(panel.isVisible)")
                panel.alphaValue = 1
                self.isClosing = false
                self.onVisibilityChange?(false)
                self.finishDismissal()
            }
        }
    }

    private func finishDismissal() {
        let completions = dismissCompletions
        dismissCompletions = []
        completions.forEach { $0() }
    }

    private func focusSearchField() {
        guard let panel, model.preview == nil, model.editor == nil,
              model.newItemDraft == nil,
              model.notes.preview == nil, model.passwords.draft == nil else { return }
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.identifier?.rawValue == "kopi.search" { return field }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        if let content = panel.contentView, let field = find(content) {
            panel.makeFirstResponder(field)
        }
    }

    // MARK: - Copying

    /// ⌘C: copies the card and leaves the panel open.
    func copy(_ itemID: ClipboardItemID) {
        Task { @MainActor in
            do {
                _ = try await service.copyToPasteboard(itemID)
                model.selectForPaste(itemID)
                model.markCopied(itemID)
                model.showStatus("Copied to clipboard")
            } catch {
                model.report(error: error)
            }
        }
    }

    /// ⌘O: opens a link in the browser, or a file in its application, and gets out of
    /// the way.
    func open(_ itemID: ClipboardItemID) {
        Task { @MainActor in
            let targets = await model.openTargets(of: itemID)
            guard !targets.isEmpty else {
                model.showStatus("Only links and files that still exist can be opened")
                return
            }
            dismiss(restoreFocus: false, reason: "opened the card")
            targets.forEach { NSWorkspace.shared.open($0) }
        }
    }

    func revealInFinder(_ itemID: ClipboardItemID) {
        Task { @MainActor in
            let targets = await model.openTargets(of: itemID)
            guard !targets.isEmpty else {
                model.showStatus("The original file is no longer there")
                return
            }
            dismiss(restoreFocus: false, reason: "showed the card in Finder")
            NSWorkspace.shared.activateFileViewerSelecting(targets)
        }
    }

    private func captureFrontmostApplication() {
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        previousApplication = application
    }

    /// The application in front stayed active while the panel was open, and gets the
    /// keyboard back by itself. Only if Kopi became active on the way, for example for its
    /// Settings window, does it have to step back, and not while that window is still open.
    private func restoreFocus() {
        guard NSApp.isActive, !NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && $0.canBecomeMain }) else { return }
        guard let application = previousApplication,
              !application.isTerminated,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        application.activate()
    }

    // MARK: - Window

    private func ensurePanel() -> KopiPanel {
        if let panel { return panel }
        let panel = KopiPanel.make()
        panel.delegate = self
        let commands = PanelCommands(
            copy: { [weak self] itemID in self?.copy(itemID) },
            open: { [weak self] itemID in self?.open(itemID) },
            reveal: { [weak self] itemID in self?.revealInFinder(itemID) },
            dismiss: { [weak self] in self?.dismiss() },
            openSettings: { [weak self] in self?.model.onSettingsRequested?() }
        )
        panel.contentView = WindowTransitionHost(rootView: PanelRootView(model: model, commands: commands))
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        let placement = PanelGeometry.bodyOnlyPlacement(for: ScreenGeometry.displayUnderPointer())
        self.placement = placement
        // Keep the captured window rectangular: physical camera hardware is not app content.
        model.setPanelAttachment(nil)
        panel.setFrame(placement.bodyRect.insetBy(dx: -KopiTheme.shadowInset, dy: -KopiTheme.shadowInset), display: false)
    }

    // MARK: - Monitors

    private func addMonitors() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                let box = MainThreadEvent(event: event)
                let consumed = MainActor.assumeIsolated {
                    guard let self else { return false }
                    return self.handleKeyDown(box.event)
                }
                return consumed ? nil : event
            }
        }
        installClickMonitors()
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        removeClickMonitors()
    }

    // MARK: - Outside clicks

    /// Installs the monitors that dismiss the panel on a click outside it, when the
    /// setting asks for that. The global monitor never sees the application's own
    /// events, so a click in the panel does not reach it; the local monitor adds the
    /// transparent margin the panel's shadow keeps around the visible surface.
    private func installClickMonitors() {
        guard settings.settings.dismissesOnOutsideClick else { return }
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dismissForOutsideClick()
                }
            }
        }
        if paddingClickMonitor == nil {
            paddingClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                let box = MainThreadEvent(event: event)
                let consumed = MainActor.assumeIsolated {
                    self?.handleLocalClick(box.event) ?? false
                }
                return consumed ? nil : event
            }
        }
    }

    private func removeClickMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        globalClickMonitor = nil
        if let paddingClickMonitor {
            NSEvent.removeMonitor(paddingClickMonitor)
        }
        paddingClickMonitor = nil
    }

    /// Follows the dismissal setting, which the user can change while the panel is open.
    func settingsDidChange() {
        guard isVisible else { return }
        if settings.settings.dismissesOnOutsideClick {
            installClickMonitors()
        } else {
            removeClickMonitors()
        }
    }

    /// A click in another application, anywhere on screen. The click already belongs to
    /// that application, so focus is not taken back from it.
    private func dismissForOutsideClick() {
        // The system authentication sheet is outside our process, but belongs to View/Save.
        if model.section == .passwords, model.passwords.isBusy { return }
        guard isPointerOverMenuBarItem?() != true else { return }
        guard !pointerIsInsideNotch else { return }
        guard isVisible, settings.settings.dismissesOnOutsideClick else { return }
        dismiss(restoreFocus: false, reason: "clicked in another application")
    }

    /// Settings belongs to this process, so neither the global click monitor nor
    /// application deactivation sees its clicks. Dismiss without consuming them or
    /// restoring the previous application's focus. Padding clicks are consumed.
    private func handleLocalClick(_ event: NSEvent) -> Bool {
        guard isVisible,
              let panel,
              settings.settings.dismissesOnOutsideClick
        else { return false }
        if let window = event.window, window !== panel {
            // Scope this to Settings: menus, sheets and authentication retain their
            // own event handling and must not accidentally dismiss a draft or reveal.
            guard window.delegate is SettingsWindowController else { return false }
            if model.section == .passwords, model.passwords.isBusy { return false }
            dismiss(restoreFocus: false, reason: "clicked in Settings")
            return false
        }
        guard event.window === panel else { return false }
        let point = panel.convertPoint(toScreen: event.locationInWindow)
        guard placement?.containsRevealTarget(point) != true,
              placement?.containsSurface(point) != true else {
            return false
        }
        dismiss(restoreFocus: true, reason: "clicked beside the panel")
        return true
    }

    /// The keyboard went somewhere else. Within Kopi, to Settings, a file chooser or an
    /// alert, that is part of what the user is doing. In another application it depends on
    /// whether the user went there; see ``KeyboardLoss``.
    private func keyboardDidLeave() {
        KopiTooltipPresenter.shared.hideAll()
        if model.section == .passwords, model.passwords.isBusy { return }
        model.passwords.lock()
        let generation = visibilityGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardWatch.settlingTime) { [weak self] in
            guard let self, let panel = self.panel, self.visibilityGeneration == generation, self.isVisible, !self.isOpening,
                  !panel.isKeyWindow, NSApp.keyWindow == nil else { return }
            switch self.keyboardWatch.response(closesOnOutsideClick: self.settings.settings.dismissesOnOutsideClick) {
            case .close:
                guard !self.pointerIsInsideNotch, self.isPointerOverMenuBarItem?() != true else { return }
                self.dismiss(restoreFocus: false, reason: "the user went to another application")
            case .stay:
                PanelDiagnostics.event("Staying open without the keyboard")
            case .takeBack:
                PanelDiagnostics.event("The application in front took the keyboard; taking it back")
                panel.present()
            }
        }
    }

    /// The camera housing belongs to the reveal interaction even though it lies
    /// outside the body-only window. Menu-bar activation there must not close it.
    private var pointerIsInsideNotch: Bool {
        placement?.containsRevealTarget(NSEvent.mouseLocation) == true
    }

    /// Handles one key press while the panel is open, returning whether it was consumed.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard event.window === panel else { return false }
        if model.showsSavePrompt { return false }
        // An input method that is composing text, as for Japanese or Chinese, owns every
        // key: Return and Space confirm a choice there, and the arrows move through them.
        if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if model.showsWelcome {
            // Any key a new user is likely to press moves on.
            guard [PanelKeyBindings.escapeKeyCode, PanelKeyBindings.returnKeyCode, PanelKeyBindings.keypadEnterKeyCode, PanelKeyBindings.spaceKeyCode]
                .contains(event.keyCode) else { return false }
            model.dismissWelcome()
            return true
        }
        if event.keyCode == 13, Self.modifiers(from: event.modifierFlags) == [.command] {
            dismiss(); return true
        }
        if model.newItemDraft != nil {
            if event.keyCode == PanelKeyBindings.escapeKeyCode { model.cancelNewItem(); return true }
            if event.keyCode == 9, Self.modifiers(from: event.modifierFlags) == [.command] {
                let types = Set((NSPasteboard.general.types ?? []).map(\.rawValue))
                let hasImage = ClipboardRepresentationKind.allCases.contains { $0.isImage && types.contains($0.pasteboardType) }
                if types.contains(ClipboardRepresentationKind.fileURL.pasteboardType) || hasImage || !isEditingText {
                    Task { await model.pasteIntoNewItem() }
                    return true
                }
            }
            // A draft owns editing shortcuts; never paste a background card by mistake.
            return false
        }
        if model.section == .passwords {
            if event.keyCode == PanelKeyBindings.escapeKeyCode {
                if model.passwords.draft != nil { model.passwords.cancel() } else { dismiss() }
                return true
            }
            return false
        }
        if model.section == .notes, event.keyCode == PanelKeyBindings.escapeKeyCode {
            if model.notes.preview != nil {
                model.notes.closePreview()
                return true
            }
        }
        if model.section == .notes {
            let notes = model.notes
            let action = PanelKeyBindings.action(for: PanelKeyEvent(
                keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                modifiers: Self.modifiers(from: event.modifierFlags),
                presentation: .grid,
                isTextEditing: isEditingText, hasVisibleCard: notes.pasteTarget != nil,
                visibleCardCount: notes.filteredNotes.count))
            switch action {
            case .copySelection: if let note = notes.pasteTarget { Task { await notes.copyText(of: note) } }
            case .togglePreview:
                if notes.preview != nil { notes.closePreview() }
                else if let note = notes.pasteTarget { Task { await notes.preparePreview(note) } }
            case .moveSelection(let direction):
                // Up and down stay with a preview, which may be scrolling.
                if notes.preview != nil, direction == .up || direction == .down { return false }
                notes.moveSelection(direction)
            case .openSelection:
                if let note = notes.pasteTarget {
                    dismiss(restoreFocus: false, reason: "opened the note")
                    Task { await notes.openInNotes(note) }
                }
            case .editSelection: break
            case .copyVisibleCard(let position): Task { await notes.copyText(of: notes.filteredNotes[position - 1]) }
            case .dismiss: dismiss()
            case .cancelEditor: notes.closePreview()
            default: return false
            }
            return true
        }
        let keyEvent = PanelKeyEvent(
            keyCode: event.keyCode,
            characters: event.charactersIgnoringModifiers ?? "",
            modifiers: Self.modifiers(from: event.modifierFlags),
            presentation: model.presentation,
            isTextEditing: isEditingText,
            hasVisibleCard: model.hasPasteTarget,
            visibleCardCount: model.visibleCards.count,
            isCollectionShown: model.isShowingCollection,
            canUndoDeletion: model.pendingDeletion != nil
        )
        switch PanelKeyBindings.action(for: keyEvent) {
        case .dismiss:
            dismiss()
        case .closePreview:
            model.closePreview()
        case .cancelEditor:
            model.cancelEditor()
        case .copySelection:
            if let itemID = model.pasteTarget { copy(itemID) }
        case .copySelectionAsPlainText:
            if let itemID = model.pasteTarget { Task { await model.copyPlainText(itemID) } }
        case .moveSelection(let direction):
            model.moveSelection(direction)
        case .deleteSelection:
            // Holding the key down must not run through the whole history.
            if !event.isARepeat, let itemID = model.pasteTarget { Task { await model.delete(itemID) } }
        case .undoDeletion:
            Task { await model.undoDeletion() }
        case .openSelection:
            if let itemID = model.pasteTarget { open(itemID) }
        case .togglePreview:
            if let itemID = model.pasteTarget {
                Task { await model.openPreview(itemID) }
            }
        case .editSelection:
            if let itemID = model.pasteTarget {
                Task { await model.beginEditing(itemID) }
            }
        case .togglePin:
            if let itemID = model.pasteTarget {
                Task { await model.togglePin(itemID) }
            }
        case .copyVisibleCard(let position):
            if model.visibleCards.indices.contains(position - 1) {
                copy(model.visibleCards[position - 1].id)
            }
        case .pasteIntoCollection:
            Task { await model.pasteClipboardIntoCollection() }
        case .none:
            return false
        }
        return true
    }

    /// Whether the keys belong to a text input.
    ///
    /// The search field takes the keyboard whenever the panel opens, so an empty one
    /// still counts as the grid: Return copies, Space previews and, on the collection,
    /// ⌘V collects. Once the field holds text the user is searching, and the keys are
    /// left to it — except Return, which copies in this panel by design. While a field
    /// is edited its window field editor is the first responder, which is why both are
    /// recognised here.
    private var isEditingText: Bool {
        guard let responder = panel?.firstResponder else { return false }
        if let textView = responder as? NSTextView {
            guard textView.isEditable else { return false }
            return !textView.isFieldEditor || !isIdleSearchField
        }
        if let textField = responder as? NSTextField, textField.isEditable {
            return !isIdleSearchField
        }
        return false
    }

    private var isIdleSearchField: Bool {
        model.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func modifiers(from flags: NSEvent.ModifierFlags) -> HotkeyModifiers {
        var modifiers: HotkeyModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        return modifiers
    }
}

extension PanelController: NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) {
        KeyboardOwner.shared.isKopi = true
    }

    func windowDidResignKey(_ notification: Notification) {
        KeyboardOwner.shared.isKopi = false
        keyboardDidLeave()
    }
}

/// Carries an event from an AppKit callback into the main actor. Local event monitors
/// already run on the main thread; this only satisfies the sendability requirement.
private struct MainThreadEvent: @unchecked Sendable {
    let event: NSEvent
}
