import AppKit
import Combine
import Foundation
import KopiCore

/// Entry point of the executable.
///
/// `swift run Kopi --selfcheck` stays headless and runs the core self-check;
/// `swift run Kopi --render-showcase <directory>` draws the interface into images
/// for the project website; plain `swift run Kopi` starts the menu bar application.
@main
enum KopiMain {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--selfcheck") {
            KopiSelfCheck.runHeadless()
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-showcase") {
            let directory = CommandLine.arguments.indices.contains(index + 1)
                ? URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            renderShowcase(into: directory)
            return
        }
        KopiApplication.run()
    }

    /// Draws the showcase pictures and returns when they are written.
    ///
    /// The run loop is turned by hand rather than through `NSApplication.run`, so the
    /// application is never activated and the user's keyboard and pointer stay where
    /// they are.
    @MainActor
    private static func renderShowcase(into directory: URL) {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let finished = DispatchSemaphore(value: 0)
        Task { @MainActor in
            do {
                try await ShowcaseRenderer.run(outputDirectory: directory)
            } catch {
                FileHandle.standardError.write(Data("Showcase rendering failed: \(error)\n".utf8))
            }
            finished.signal()
        }
        while finished.wait(timeout: .now() + 0.02) == .timedOut {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }
}

/// Starts Kopi as an accessory application: no Dock icon, a menu bar item and the
/// clipboard panel.
@MainActor
enum KopiApplication {
    /// `NSApplication` holds its delegate weakly, so the application keeps it here.
    private static let delegate = AppDelegate()

    static func run() {
        let application = KopiMainApplication.shared
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}

/// Keeps the text fields of Kopi and its capture service from using the clipboard at once.
final class KopiMainApplication: NSApplication {
    /// The keys of X, C and V, wherever the keyboard layout has those letters.
    private static let clipboardKeyCodes: Set<UInt16> = [7, 8, 9]
    /// Called after text was copied in one of the windows, with ⌘C or from a menu.
    var didCopyText: (@MainActor () -> Void)?

    override func sendEvent(_ event: NSEvent) {
        // The menu asks the clipboard already to find out whether ⌘V would do anything.
        guard event.type == .keyDown, event.modifierFlags.contains(.command),
              Self.clipboardKeyCodes.contains(event.keyCode) || ["x", "c", "v"].contains(event.charactersIgnoringModifiers?.lowercased()) else {
            return super.sendEvent(event)
        }
        PasteboardGate.shared.passOnMain { super.sendEvent(event) }
    }

    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        switch action {
        case #selector(NSText.copy(_:)), #selector(NSText.cut(_:)):
            var hasCopied = false
            let isDone = PasteboardGate.shared.passOnMain(copyingTo: .general, didCopy: { changeCount in
                hasCopied = true
                KeyboardOwner.shared.ownCopy = changeCount
            }) { super.sendAction(action, to: target, from: sender) }
            if hasCopied { didCopyText?() }
            return isDone
        case #selector(NSText.paste(_:)), #selector(NSTextView.pasteAsPlainText(_:)), #selector(NSTextView.pasteAsRichText(_:)):
            return PasteboardGate.shared.passOnMain { super.sendAction(action, to: target, from: sender) }
        default:
            return super.sendAction(action, to: target, from: sender)
        }
    }
}

/// Owns the windows and controllers, and follows the settings the user changes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var environment: AppEnvironment?
    private var panelController: PanelController?
    private var menuBarController: MenuBarController?
    private var settingsWindowController: SettingsWindowController?
    private var hotKey: GlobalHotKey?
    private var radialController: RadialController?
    private var hover: HoverRevealMonitor?
    private var pasteQueueHotKey: GlobalHotKey?
    private let plainPasteHotKey = GlobalHotKey(identifier: 4)
    private var isPastingPlain = false
    private var refusedHotkey: HotkeyDefinition?
    private var pasteQueueSubscription: AnyCancellable?
    private var pauseTimer: Task<Void, Never>?
    private let toast = PanelToastController()
    private var settingsSubscription: AnyCancellable?
    private var captureSubscription: AnyCancellable?
    /// A `kopi://` address that arrived before there was a history to show, which is how it goes
    /// when the address is what started Kopi.
    private var pendingLink: KopiLink?
    private var canShowHistory = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.make(settingsTarget: self, settingsAction: #selector(openSettings))
        do {
            let environment = try AppEnvironment.bootstrap()
            self.environment = environment
            start(environment)
        } catch {
            presentStartupFailure(error)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let environment else { return .terminateNow }
        if environment.panelModel.hasActiveEditor {
            panelController?.open()
            environment.panelModel.requestLeavingEditor { NSApp.terminate(nil) }
            return .terminateCancel
        }
        Task { @MainActor in
            await Self.finishShutdown(environment)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Ends the session, giving up after a moment so that quitting is always prompt.
    /// The session end is one small database write; a store busy with something else
    /// must never keep the application from quitting.
    private static func finishShutdown(_ environment: AppEnvironment) async {
        await GracefulShutdown.wait {
            await environment.shutdown()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        PanelDiagnostics.event("Application reopen requested; existing windows: \(flag)")
        if panelController?.isHandingOffToSettings == true { return true }
        if panelController?.shouldFocusSettingsOnReopen(settingsAreVisible: settingsWindowController?.isVisible == true) == true {
            settingsWindowController?.show()
        } else {
            panelController?.open()
        }
        return true
    }

    @objc private func openSettings() {
        environment?.panelModel.onSettingsRequested?()
    }

    // MARK: - Wiring

    private func start(_ environment: AppEnvironment) {
        let panelController = PanelController(
            model: environment.panelModel,
            service: environment.service,
            settings: environment.settings
        )
        panelController.prepare()
        radialController = RadialController(store: environment.store, service: environment.service, previews: environment.previews, panel: panelController)
        environment.showRadial = { [weak radialController] in radialController?.show() }
        panelController.willOpen = { [weak radialController] in radialController?.makeWay() }
        (NSApp as? KopiMainApplication)?.didCopyText = { [weak panelController] in panelController?.textWasCopied() }
        let settingsWindowController = SettingsWindowController(environment: environment)
        let hotKey = GlobalHotKey()
        let hover = HoverRevealMonitor()

        self.panelController = panelController
        self.settingsWindowController = settingsWindowController
        self.hotKey = hotKey
        self.hover = hover

        panelController.onVisibilityChange = { [weak hover] isVisible in
            hover?.setActive(!isVisible)
            if !isVisible {
                hover?.suppressUntilPointerLeaves()
            }
        }

        menuBarController = MenuBarController(
            toggle: { [weak panelController] in panelController?.toggle() },
            open: { [weak panelController] in panelController?.open(from: "menu") },
            togglePause: { [weak environment] in
                environment?.settings.update { $0.isCapturePaused ? $0.resumeCapture() : $0.pauseCapture() }
            },
            pauseFor: { [weak environment] duration in environment?.settings.update { $0.pauseCapture(for: duration) } },
            recentCopies: { [weak environment] in
                let query = HistoryQuery(page: HistoryPage(offset: 0, limit: 6))
                return (try? await environment?.store.page(query).items) ?? []
            },
            thumbnail: { [weak environment] card in
                guard let previews = environment?.previews else { return nil }
                await previews.load(card)
                return previews.image(for: card.id)
            },
            use: { [weak panelController] itemID in Task { await panelController?.use(itemID) } },
            queue: environment.panelModel.pasteQueue,
            pasteNext: { [weak self] in self?.pasteNextInQueue() },
            showQueue: { [weak environment, weak panelController] in
                panelController?.open(from: "menu")
                environment?.panelModel.openPasteQueue()
            },
            openRecentlyDeleted: { [weak environment, weak panelController] in
                panelController?.open(from: "menu")
                environment?.panelModel.openRecentlyDeleted()
            },
            clearHistory: { [weak environment] in environment?.clearHistory(withConfirmation: true) },
            openSettings: { [weak panelController, weak settingsWindowController] in
                panelController?.showSettings { [weak settingsWindowController] in settingsWindowController?.show() }
            },
            quit: { NSApp.terminate(nil) }
        )

        panelController.isPointerOverMenuBarItem = { [weak self] in
            self?.menuBarController?.containsPointer ?? false
        }

        environment.panelModel.onSettingsRequested = { [weak panelController, weak settingsWindowController] in
            panelController?.showSettings { [weak settingsWindowController] in settingsWindowController?.show() }
        }

        settingsSubscription = environment.settings.$settings
            .removeDuplicates()
            .sink { [weak self] settings in
                MainActor.assumeIsolated {
                    self?.apply(settings)
                }
            }

        captureSubscription = environment.captureStatus.$state
            .removeDuplicates()
            .sink { [weak self] state in
                MainActor.assumeIsolated {
                    guard let self, let environment = self.environment else { return }
                    self.menuBarController?.update(captureState: state, settings: environment.settings.settings)
                }
            }

        let pasteQueue = environment.panelModel.pasteQueue
        pasteQueue.announce = { [weak self] in self?.toast.show($0, on: ScreenGeometry.displayUnderPointer()) }
        // The shortcut is only taken while there is something to paste with it.
        pasteQueueSubscription = pasteQueue.$queue.map(\.isActive).removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.registerPasteQueueHotKey() }
        }

        Task { @MainActor in
            await environment.start()
            if let notice = environment.startupNotice {
                environment.panelModel.queueStatus(notice)
            }
            apply(environment.settings.settings)
            canShowHistory = true
            if await environment.panelModel.welcomeIfNew() {
                panelController.open(from: "first launch")
            } else if let link = pendingLink {
                follow(link)
            } else {
                panelController.prerender()
            }
            pendingLink = nil
            await environment.tidyUp()
        }
    }

    /// Follows the settings store: everything the user changes takes effect here.
    private func apply(_ settings: KopiSettings) {
        guard let environment else { return }
        NSApp.appearance = settings.appearance.nsAppearance
        environment.apply(settings: settings)
        panelController?.settingsDidChange(settings)
        let usesDepthEffects = KopiDepth.isAllowed(bySetting: settings.usesDepthEffects)
        radialController?.configure(enabled: settings.radialEnabled, trigger: settings.radialTrigger, usesDepthEffects: usesDepthEffects,
                                    options: settings.radialOptions, pastesDirectly: settings.pastesDirectly)
        toast.usesDepthEffects = usesDepthEffects
        registerPasteQueueHotKey(settings)
        let plainPaste = settings.activePlainPasteHotkey
        let isRefused = !plainPasteHotKey.register(plainPaste, onPress: { [weak self] in self?.pasteWithoutFormatting() }) && plainPaste != nil
        // Said once, not at every change of some other setting.
        if isRefused, refusedHotkey != plainPaste, let plainPaste {
            toast.show("\(plainPaste.displayString) is taken by another application. Choose another shortcut in Settings", on: ScreenGeometry.displayUnderPointer())
        }
        refusedHotkey = isRefused ? plainPaste : nil
        scheduleEndOfPause(settings)
        if hotKey?.register(settings.activeHotkey, onPress: { [weak panelController] in panelController?.toggle() }) == false,
           settings.activeHotkey != nil {
            environment.panelModel.queueStatus("That shortcut is already taken by another application.")
        }
        hover?.configure(enabled: settings.hoverReveal.isEnabled, delay: settings.hoverReveal.delay) { [weak panelController] in
            panelController?.openFromHover()
        }
        menuBarController?.update(captureState: environment.captureStatus.state, settings: settings)
    }

    /// - Parameter updated: Settings that are just being announced. The store still answers with
    ///   the old ones then.
    private func registerPasteQueueHotKey(_ updated: KopiSettings? = nil) {
        guard let environment else { return }
        let settings = updated ?? environment.settings.settings
        let hotKey = pasteQueueHotKey ?? GlobalHotKey(identifier: 3)
        pasteQueueHotKey = hotKey
        let isActive = environment.panelModel.pasteQueue.queue.isActive
        let registered = hotKey.register(isActive ? settings.pasteQueueHotkey : nil, onPress: { [weak self] in self?.pasteNextInQueue() })
        if isActive, !registered {
            toast.show("\(settings.pasteQueueHotkey.displayString) is taken by another application. Choose another shortcut in Settings",
                       on: ScreenGeometry.displayUnderPointer())
        }
    }

    private func pasteNextInQueue() {
        guard let environment else { return }
        let shortcut = environment.settings.settings.pasteQueueHotkey.displayString
        panelController?.makeWay(for: "pasting from the queue") {
            await environment.panelModel.pasteQueue.pasteNext(shortcut: shortcut)
        }
    }

    /// Takes the formatting off the clipboard and pastes it, or leaves that to ⌘V when macOS does not
    /// let Kopi paste.
    private func pasteWithoutFormatting() {
        panelController?.makeWay(for: "pasting without formatting") { [weak self] in
            guard let self, let service = self.environment?.service, !self.isPastingPlain else { return }
            self.isPastingPlain = true
            defer { self.isPastingPlain = false }
            var refusal: String?
            do {
                if try await !service.removeFormatting() { refusal = "There is no text on the clipboard" }
            } catch ClipboardServiceError.confidentialContent {
                // A password has no formatting. It is pasted as it is, still marked as one.
            } catch {
                refusal = userFacingDescription(error)
            }
            if refusal == nil {
                guard await !PasteSender().paste() else { return }
                refusal = "Without formatting now. Press ⌘V to paste"
            }
            if let refusal { self.toast.show(refusal, on: ScreenGeometry.displayUnderPointer()) }
        }
    }

    /// Ends a pause that was only meant to last a while, also when that moment passed while the
    /// Mac slept or Kopi was closed.
    private func scheduleEndOfPause(_ settings: KopiSettings) {
        pauseTimer?.cancel()
        pauseTimer = nil
        guard settings.isCapturePaused, let end = settings.capturePausedUntil else { return }
        pauseTimer = Task { [weak self] in
            // The clock of the Mac may be corrected while this waits. It is looked at again until it
            // says that the time has come, or copies would never be saved again.
            while !Task.isCancelled {
                guard let store = self?.environment?.settings, store.settings.isCapturePaused else { return }
                if store.settings.pauseIsOver() {
                    store.update { $0.resumeCapture() }
                    return
                }
                try? await Task.sleep(for: .seconds(min(max(end.timeIntervalSinceNow, 0.05), 60)))
            }
        }
    }

    /// `kopi://open` and `kopi://search?text=…`, for Raycast, Alfred and Shortcuts. Any web page
    /// can call these too, so they only ever show the panel and never touch a card.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let link = urls.compactMap(KopiLink.init).last else { return }
        if canShowHistory { follow(link) } else { pendingLink = link }
    }

    private func follow(_ link: KopiLink) {
        panelController?.open(from: "link")
        guard case .search(let text) = link else { return }
        environment?.panelModel.showSearch(text)
    }

    private func presentStartupFailure(_ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Kopi could not start"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApp.terminate(nil)
    }
}
