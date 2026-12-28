import AppKit
import Combine
import Foundation
import KopiCore

/// The objects Kopi owns, built once at launch and shared by the panel, the menu bar
/// item and the Settings window.
///
/// Actors do all database, clipboard and Notes work; the view models in here are main
/// actor isolated and exchange immutable snapshots only.
@MainActor
final class AppEnvironment {
    let settings: KopiSettingsStore
    let assetStore: AssetStore
    let store: HistoryStore
    let processor: CaptureProcessor
    let service: ClipboardService
    let search: ClipboardSearchController
    let maintenance: HistoryMaintenance
    /// Reads the text in copied images, so they can be searched.
    let imageText: ImageTextIndexer
    private var imageTextSubscription: AnyCancellable?
    private var readingResumption: AnyCancellable?
    private var memoryPressure: (any DispatchSourceMemoryPressure)?
    let captureStatus: ClipboardCaptureStatus
    let notes: any NotesClient
    let notesModel: NotesTabViewModel
    let previews: PreviewStore
    let panelModel: PanelViewModel

    /// Shown in the panel the next time it opens, for things the user should know.
    var showRadial: (() -> Void)?

    private(set) var startupNotice: String?
    /// The work after launch is done, so costly extras may begin.
    private var isTidy = false

    private init(
        settings: KopiSettingsStore,
        assetStore: AssetStore,
        store: HistoryStore,
        processor: CaptureProcessor,
        service: ClipboardService,
        search: ClipboardSearchController,
        maintenance: HistoryMaintenance,
        captureStatus: ClipboardCaptureStatus,
        notes: any NotesClient,
        notesModel: NotesTabViewModel,
        previews: PreviewStore,
        panelModel: PanelViewModel
    ) {
        self.settings = settings
        self.assetStore = assetStore
        self.store = store
        self.processor = processor
        self.service = service
        self.search = search
        self.maintenance = maintenance
        self.captureStatus = captureStatus
        self.notes = notes
        self.notesModel = notesModel
        self.previews = previews
        self.panelModel = panelModel
        imageText = ImageTextIndexer(store: store)
    }

    // MARK: - Building

    static func bootstrap() throws -> AppEnvironment {
        // Recovering an archived vault key is an explicit Passwords > Migrate
        // action; launch never reads the Keychain.

        let settings = KopiSettingsStore()
        let assetStore = try AssetStore(rootDirectory: try AssetStore.defaultRootDirectory())
        let opened = try HistoryStore.openRecovering(path: databaseURL(for: assetStore).path, assetStore: assetStore)
        let store = opened.store
        let captureStatus = ClipboardCaptureStatus()
        let processor = CaptureProcessor(assetStore: assetStore)
        let service = ClipboardService(
            store: store,
            pasteboard: NSPasteboardAccess(),
            processor: processor,
            lifecycle: WorkspaceLifecycleObserver(),
            frontmostApp: PanelAwareFrontmostApp(),
            status: captureStatus,
            excludedApplications: settings.settings.exclusion
        )
        let search = ClipboardSearchController(store: store)
        let maintenance = HistoryMaintenance(store: store)
        let notes: any NotesClient = NotesAutomationClient()
        let notesModel = NotesTabViewModel(client: notes, service: service, settings: settings)
        let previews = PreviewStore(store: store, processor: processor, code: CodeHighlightService())
        let panelModel = PanelViewModel(
            store: store,
            service: service,
            search: search,
            captureStatus: captureStatus,
            settings: settings,
            notes: notesModel,
            previews: previews
        )
        let environment = AppEnvironment(
            settings: settings,
            assetStore: assetStore,
            store: store,
            processor: processor,
            service: service,
            search: search,
            maintenance: maintenance,
            captureStatus: captureStatus,
            notes: notes,
            notesModel: notesModel,
            previews: previews,
            panelModel: panelModel
        )
        if let damaged = opened.damagedFile {
            environment.startupNotice = "Your history file was damaged. Kopi started a new one and kept the old file as \(damaged.lastPathComponent)."
        }
        return environment
    }

    /// A throwaway environment for the showcase renderer: its own database, asset
    /// directory and preferences suite, and a scripted Notes client.
    ///
    /// Nothing here reaches the user's history, notes or preferences, and the
    /// clipboard is never observed, so the renderer can run while the Mac is in use.
    static func showcase(rootDirectory: URL, defaults: UserDefaults? = nil, pasteboard: any PasteboardAccessing = NSPasteboardAccess()) throws -> AppEnvironment {
        let suiteName = "com.kopi.Kopi.showcase"
        if defaults == nil { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let settings = KopiSettingsStore(defaults: defaults ?? UserDefaults(suiteName: suiteName))
        let assetStore = try AssetStore(rootDirectory: rootDirectory)
        let store = try HistoryStore(
            path: rootDirectory.appendingPathComponent("history.sqlite").path,
            assetStore: assetStore
        )
        let captureStatus = ClipboardCaptureStatus()
        let processor = CaptureProcessor(assetStore: assetStore)
        let service = ClipboardService(
            store: store,
            pasteboard: pasteboard,
            processor: processor,
            lifecycle: WorkspaceLifecycleObserver(),
            frontmostApp: WorkspaceFrontmostAppProvider(),
            status: captureStatus
        )
        let search = ClipboardSearchController(store: store)
        let maintenance = HistoryMaintenance(store: store)
        let notes: any NotesClient = ShowcaseNotesClient()
        let notesModel = NotesTabViewModel(client: notes, service: service, settings: settings)
        let previews = PreviewStore(store: store, processor: processor, code: CodeHighlightService())
        let panelModel = PanelViewModel(
            store: store,
            service: service,
            search: search,
            captureStatus: captureStatus,
            settings: settings,
            notes: notesModel,
            previews: previews
        )
        return AppEnvironment(
            settings: settings,
            assetStore: assetStore,
            store: store,
            processor: processor,
            service: service,
            search: search,
            maintenance: maintenance,
            captureStatus: captureStatus,
            notes: notes,
            notesModel: notesModel,
            previews: previews,
            panelModel: panelModel
        )
    }

    /// `~/Library/Application Support/Kopi/history.sqlite`, beside the asset files.
    static func databaseURL(for assetStore: AssetStore) -> URL {
        assetStore.rootDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("history.sqlite")
    }

    // MARK: - Running

    /// Opens the session, applies retention and starts observing the clipboard.
    func start() async {
        do {
            let session = try await store.beginSession()
            if session.recoveredFromInterruptedExit, startupNotice == nil {
                startupNotice = "Kopi closed unexpectedly last time. History rules were applied again."
            }
            await assetStore.clearTemporaryFiles()
            // Cards whose time ran out while Kopi was closed never appear.
            _ = try? await store.runCleanup(trigger: .startup)
            await applyToService(settings.settings)
            await service.start(captureExistingClipboard: settings.settings.capturesClipboardOnLaunch)
            await maintenance.start { [weak panelModel] in await panelModel?.historyDidChange() }
            await maintenance.applyRules()
            let imageText = self.imageText
            imageTextSubscription = captureStatus.$latestCapture.compactMap { $0 }.filter { $0.summary.kind == .image }.sink { _ in
                Task { await imageText.wake() }
            }
            panelModel.onCollected = { Task { await imageText.wake() } }
            // Reading waits while the Mac saves power or runs hot, and goes on afterwards.
            readingResumption = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .merge(with: NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification))
                .sink { _ in Task { await imageText.wake() } }
            releaseMemoryUnderPressure()
            await panelModel.warmUp()
        } catch {
            startupNotice = "Kopi could not open its history: \(error.localizedDescription)"
        }
    }

    /// Decoded pictures are only a convenience, and make way when the Mac runs short of memory.
    private func releaseMemoryUnderPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.previews.releaseUnused()
                Task { await self.processor.clearThumbnails() }
            }
        }
        source.activate()
        memoryPressure = source
    }

    /// Upkeep of what earlier runs left behind. It can take a while with a large history,
    /// so it runs once copies are already being captured and the panel can be opened.
    func tidyUp() async {
        // The first import of HTML loads the system's web engine, which was measured at a
        // quarter of a second. Better now than while the panel shows its first web copy.
        _ = RichTextCoding.document(fromHTML: "<p>Kopi</p>")
        do {
            if try await store.repairImageFileCardsOnce(using: processor) > 0 { panelModel.historyDidChange() }
        } catch {
            panelModel.queueStatus("Some earlier image files could not be restored. New copies will still be captured.")
        }
        await imageText.setEnabled(settings.settings.searchesImageText)
        isTidy = true
        guard !store.hasDamagedHistoryAside else { return }
        // The age leaves files alone that another running copy of Kopi is just storing.
        _ = try? await store.sweepAssetDirectory(minimumAge: 300)
    }

    /// Ends the session, which is what clears "Current session" history on a normal quit.
    func shutdown() async {
        await imageText.setEnabled(false)
        await service.stop()
        await maintenance.stop()
        await panelModel.finishPendingDeletion()
        _ = try? await store.endSession()
    }

    /// Applies the parts of the settings that live in the service.
    func apply(settings updated: KopiSettings) {
        Task { await applyToService(updated) }
    }

    private func applyToService(_ settings: KopiSettings) async {
        await service.setExcludedApplications(settings.exclusion)
        await service.setSkipsConfidentialCopies(settings.skipsConfidentialCopies)
        await service.setRules(settings.captureRules)
        await service.setCapturePaused(settings.isCapturePaused && !settings.pauseIsOver())
        await maintenance.setRules(storageLimit: settings.storageLimit, deletedCardRetention: settings.deletedCardRetention)
        if isTidy { await imageText.setEnabled(settings.searchesImageText) }
    }

    /// Clear History, either after a confirmation of its own or from Settings, which
    /// asks with SwiftUI. Pinned and collected cards are never removed.
    func clearHistory(withConfirmation: Bool) {
        Task { @MainActor in
            if withConfirmation {
                NSApp.activate()
                let alert = NSAlert()
                alert.messageText = "Clear clipboard history?"
                alert.informativeText = "Unpinned cards and everything in Recently Deleted are removed for good. Pinned and collected cards are kept."
                alert.addButton(withTitle: "Clear History")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            do {
                let report = try await store.clearHistory()
                await panelModel.historyWasCleared()
                panelModel.showStatus("Removed \(report.removedItemCount) card\(report.removedItemCount == 1 ? "" : "s")")
            } catch {
                panelModel.report(error: error)
            }
        }
    }
}
