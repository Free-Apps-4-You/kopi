import AppKit
import Combine
import Foundation
import KopiCore
import SwiftUI

/// State of the panel: sections, sources, search, cards, selection, previews and
/// editors.
///
/// The view model never touches the database, the pasteboard or Notes directly: it
/// asks the actors the core provides and keeps immutable snapshots for the views.
@MainActor
final class PanelViewModel: ObservableObject {
    struct Page {
        var items: [ClipboardItemSummary] = []
        var totalCount = 0
        var isLoading = false
        var isLoadingMore = false
        var hasLoaded = false
        var error: String?
        /// What the cards were loaded for, without the page. A reload of the same question
        /// is a refresh, which keeps as many cards as the user had scrolled through.
        fileprivate var question: HistoryQuery?
        /// The words these cards were found by, without conditions such as `app:Safari`. The
        /// field may be ahead of them already.
        var searchText: String { question.map { SearchSyntax($0.text).text } ?? "" }

        var hasMore: Bool { items.count < totalCount }
        var isEmpty: Bool { hasLoaded && items.isEmpty && error == nil && !isLoading }
    }

    struct PreviewState: Identifiable {
        let itemID: ClipboardItemID
        var detail: ClipboardItemDetail?
        var isLoading = true
        var error: String?
        var image: CGImage?
        /// Highlight of the text when the card reads as code.
        var code: CodeHighlight?
        /// How long the text or how large the picture is.
        var facts: String?
        /// The text on show, cut to a length that can be laid out without a pause.
        var text = ""
        var isTextCut = false

        /// Laying out more than this at once would hold up the panel. Copying is not
        /// affected: it always uses the stored content.
        static let textLimit = 40_000

        var id: ClipboardItemID { itemID }
    }

    struct EditorState {
        enum Kind {
            case text
            case richText
            case link
            case labelOnly

            var title: String {
                switch self {
                case .text: "Edit Text"
                case .richText: "Edit Rich Text"
                case .link: "Edit Link"
                case .labelOnly: "Edit Label"
                }
            }
        }

        let itemID: ClipboardItemID
        let kind: Kind
        let summary: ClipboardItemSummary
        var label: String
        var text: String
        var richText: RichTextDocument
        var url: String
        /// The values the editor opened with.
        let original: Content
        var isSaving = false
        var error: String?

        struct Content: Equatable {
            var label: String
            var text: String
            var richText: RichTextDocument
            var url: String
        }

        var hasContentChanges: Bool {
            switch kind {
            case .text, .richText: text != original.text || richText != original.richText
            case .link: url != original.url
            case .labelOnly: false
            }
        }

        var hasChanges: Bool { label != original.label || hasContentChanges }
    }

    struct StatusMessage: Equatable {
        var text: String
        var isError: Bool
        var offersUndo = false
    }

    struct CopyMark: Equatable {
        let itemID: ClipboardItemID
        /// Never zero, and different for every copy, so copying a card twice shows twice.
        let token: Int
    }

    /// Asks the grid to bring a card into view; every request counts, even a repeated one.
    struct ScrollRequest: Equatable {
        let itemID: ClipboardItemID
        let token = UUID()
    }

    // MARK: - Published state

    /// The main row: the kind of cards on show, or the Notes section.
    @Published private(set) var section: PanelSection = .all
    /// The sub row: pinned cards, the collection shelf, or neither for plain history.
    @Published private(set) var source: PanelSource?
    @Published private(set) var sourceAppBundleIdentifier: String?
    @Published private(set) var sourceApplications: [SourceAppInfo] = []
    @Published var queryText: String = "" {
        didSet {
            guard queryText != oldValue else { return }
            expandedItemID = nil
            guard !suppressesSearch else { return }
            scheduleSearch()
        }
    }
    @Published private(set) var clipboard = Page()
    @Published private(set) var pinned = Page()
    @Published private(set) var collection = Page()
    @Published private(set) var selection: ClipboardItemID?
    /// The one card expanded in place, if any.
    @Published private(set) var expandedItemID: ClipboardItemID?
    @Published private(set) var presentation: PanelPresentation = .grid
    @Published private(set) var preview: PreviewState?
    @Published private(set) var editor: EditorState? {
        // Its fields had the keyboard, which goes back to the search field.
        didSet { if oldValue != nil, editor == nil { focusRequest += 1 } }
    }
    @Published private(set) var newItemDraft: NewItemDraft? {
        didSet { if oldValue != nil, newItemDraft == nil { pendingNewItemMode = nil; focusRequest += 1 } }
    }
    @Published private(set) var pendingNewItemMode: NewItemDraft.Mode?
    @Published private(set) var busyItems: Set<ClipboardItemID> = []
    @Published private(set) var statusMessage: StatusMessage?
    /// Bumped whenever the panel opens, before the window is ordered front, so the
    /// content returns to its entrance state while it is still hidden.
    @Published private(set) var openingToken = 0
    /// Bumped once the panel is front, which is what starts the content's entrance.
    @Published private(set) var revealToken = 0
    /// Bumped whenever the panel opens, so the search field takes the keyboard.
    @Published private(set) var focusRequest = 0
    /// The neck that reaches a notched display's top edge, set by the window layer
    /// before the panel is shown.
    @Published private(set) var panelAttachment: PanelAttachment?

    /// What the capture loop is doing, shown in the footer.
    @Published private(set) var captureState: ClipboardCaptureState = .idle
    /// Why the last copy could not be saved, for as long as that is so.
    @Published private(set) var captureFailure: String?
    /// The header offers a close button while clicking outside does not dismiss the panel.
    @Published private(set) var showsCloseButton = false
    @Published private(set) var usesCompactCards = false
    @Published private(set) var usesDepthEffects = true
    /// The card copied a moment ago, which shows a check mark for as long.
    @Published private(set) var copyMark: CopyMark?
    /// The side a neighbouring card's preview turns in from.
    private(set) var previewTurn = 0.0
    /// The point of the panel the preview grows out of.
    private(set) var previewOrigin: CGPoint?
    /// The introduction for somebody who never used Kopi before.
    @Published private(set) var showsWelcome = false
    /// Low Power Mode is on, so costly effects are left out.
    @Published private(set) var savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var powerSubscription: AnyCancellable?

    /// The card a key press moved to, or the first one when the panel opens.
    @Published private(set) var scrollRequest: ScrollRequest?
    /// Bumped when the grid shows another list: another tab, shelf, app or search.
    @Published private(set) var listToken = 0
    /// Cards per row, reported by the grid, which is what up and down move by.
    var gridColumns = 4
    /// Cards chosen to be handled together.
    @Published var marks = CardMarks()
    /// Folders of the collection, and the one on show.
    @Published var folders: [ClipFolder] = []
    @Published private(set) var selectedFolderID: ClipFolderID?
    /// A folder being created or changed.
    @Published var folderDraft: FolderDraft? {
        didSet { if oldValue != nil, folderDraft == nil { focusRequest += 1 } }
    }
    /// A text with blanks that are being filled in.
    @Published var templateDraft: TemplateDraft? {
        didSet { if oldValue != nil, templateDraft == nil { focusRequest += 1 } }
    }
    /// Two texts held against each other.
    @Published var comparison: ComparisonState?
    @Published var qrCode: QRCodeState?
    @Published var showsPasteQueue = false
    @Published var showsRecentlyDeleted = false
    let recentlyDeleted: RecentlyDeletedModel
    let pasteQueue: PasteQueueModel
    /// Choosing a card pastes it instead of only copying it.
    @Published private(set) var pastesDirectly = false

    /// The cards deleted last, until undoing it is no longer offered.
    private(set) var pendingDeletions: [DeletedClipboardItem] = []
    var canUndoDeletion: Bool { !pendingDeletions.isEmpty }
    private var deletionTask: Task<Void, Never>?
    /// How long a deletion can be undone.
    static let undoWindow = Duration.seconds(10)

    /// Set by the window layer: the Notes section offers Settings for folder selection.
    var onSettingsRequested: (() -> Void)?
    /// Set by the window layer: what is on the clipboard now is meant for the application in front.
    var onPasteRequested: (() -> Void)?
    /// Set by the window layer: something was copied, and the panel makes way for pasting it. The text
    /// says what it was.
    var onCopied: ((String) -> Void)?
    /// Something was added that did not come from the clipboard being observed.
    var onCollected: (() -> Void)?

    let store: HistoryStore
    let service: ClipboardService
    private let search: ClipboardSearchController
    let settings: KopiSettingsStore
    let notes: NotesTabViewModel
    let passwords: PasswordsViewModel
    let previews: PreviewStore

    private var searchTask: Task<Void, Never>?
    private var loadGenerations: [HistoryScope: Int] = [:]
    private var latestReload: [HistoryScope: Task<Void, Never>] = [:]
    private var previewRequestID = UUID()
    private var editorRequestID = UUID()
    private var statusTask: Task<Void, Never>?
    private var copyMarkTask: Task<Void, Never>?
    private var copyCount = 0
    private var captureSubscription: AnyCancellable?
    private var captureSignalSubscription: AnyCancellable?
    private var captureFailureSubscription: AnyCancellable?
    private var passwordDraftSubscription: AnyCancellable?
    private var settingsSubscription: AnyCancellable?
    private var captureReloadTask: Task<Void, Never>?
    private var pendingCaptureReload = false
    private var suppressesSearch = false
    private var isEntrancePlaying = false
    private var isOpen = false
    private var pendingNotice: String?
    /// The New Item card of an open editor, until it is saved or discarded.
    private var pendingNewItemID: ClipboardItemID?
    /// Longest an opening gives an in-flight background refresh to settle.
    private static let settleWindow: TimeInterval = 0.03

    init(
        store: HistoryStore,
        service: ClipboardService,
        search: ClipboardSearchController,
        captureStatus: ClipboardCaptureStatus,
        settings: KopiSettingsStore,
        notes: NotesTabViewModel,
        previews: PreviewStore,
        passwords: PasswordsViewModel = PasswordsViewModel()
    ) {
        self.store = store
        self.service = service
        self.search = search
        self.settings = settings
        self.notes = notes
        self.passwords = passwords
        self.previews = previews
        self.recentlyDeleted = RecentlyDeletedModel(store: store)
        self.pasteQueue = PasteQueueModel(store: store, service: service, captureStatus: captureStatus)
        self.captureState = captureStatus.state
        self.pastesDirectly = settings.settings.pastesDirectly
        self.showsCloseButton = !settings.settings.dismissesOnOutsideClick
        self.usesCompactCards = settings.settings.usesCompactCards
        self.usesDepthEffects = KopiDepth.isAllowed(bySetting: settings.settings.usesDepthEffects)
        powerSubscription = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                    self.usesDepthEffects = KopiDepth.isAllowed(bySetting: self.settings.settings.usesDepthEffects)
                }
            }
        passwords.onCopy = { [weak self, service] password in
            _ = try await service.copyConfidentialToPasteboard(password)
            self?.didCopy("Password copied. It leaves the clipboard in 45 seconds")
        }
        passwords.onRequestCancel = { [weak self] in self?.requestLeavingEditor {} }
        // Its fields had the keyboard, which goes back to the search field.
        passwordDraftSubscription = passwords.$draft.map { $0 != nil }.removeDuplicates().dropFirst().filter { !$0 }.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.focusRequest += 1 }
        }
        settingsSubscription = settings.$settings
            .removeDuplicates()
            .sink { [weak self] updated in
                MainActor.assumeIsolated {
                    self?.showsCloseButton = !updated.dismissesOnOutsideClick
                    self?.usesCompactCards = updated.usesCompactCards
                    self?.usesDepthEffects = KopiDepth.isAllowed(bySetting: updated.usesDepthEffects)
                    self?.pastesDirectly = updated.pastesDirectly
                }
            }
        recentlyDeleted.onRestore = { [weak self] restored in
            guard let self, !restored.isEmpty else { return }
            self.forgetDeletions(restored)
            await self.reloadAll()
            self.showStatus(restored.count == 1 ? "Restored" : "Restored \(restored.count) cards")
        }
        recentlyDeleted.onRemove = { [weak self] removed in self?.forgetDeletions(removed) }
        pasteQueue.copySnippet = { [weak self] itemID in
            guard let self, let draft = await self.snippet(of: itemID), draft.template.fields.isEmpty else { return false }
            try await self.write(draft)
            return true
        }
        captureSubscription = captureStatus.$state
            .removeDuplicates()
            .sink { [weak self] state in
                MainActor.assumeIsolated {
                    self?.captureState = state
                }
            }
        captureFailureSubscription = captureStatus.$failure.removeDuplicates().sink { [weak self] reason in
            MainActor.assumeIsolated { self?.captureFailure = reason }
        }
        captureSignalSubscription = captureStatus.$latestCapture
            .compactMap { $0 }
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleCaptureSignal()
                }
            }
    }

    // MARK: - Cards on screen

    var visibleCards: [ClipboardItemSummary] {
        section.showsClipboardCards ? page(for: listScope).items : []
    }

    var currentPage: Page {
        section.showsClipboardCards ? page(for: listScope) : Page()
    }

    /// The store scope the grid reads. The Notes section never reads it.
    var listScope: HistoryScope { source?.scope ?? .allClipboard }

    /// Whether the collection shelf is the section on show, which is what lets ⌘V
    /// collect the clipboard and a drop land on the grid.
    var isShowingCollection: Bool { section.showsClipboardCards && source == .collection }

    /// The card every key and command acts on: the one being previewed, otherwise the
    /// selected one, otherwise the first. It is always a card the user can see.
    var pasteTarget: ClipboardItemID? {
        guard section.showsClipboardCards else { return nil }
        if let preview { return preview.itemID }
        let cards = visibleCards
        if let selection, cards.contains(where: { $0.id == selection }) { return selection }
        return cards.first?.id
    }

    /// Whether the cards on show answer what the search field asks for. While somebody types,
    /// the field is ahead of them for a moment.
    var isSettled: Bool {
        !section.showsClipboardCards || currentPage.question == question(for: listScope)
    }

    /// Brings the cards up to date with the search field at once, and reports whether they
    /// are. Return can be pressed faster than a search is answered, and means the card that
    /// was searched for, not the one that happens to be on show.
    func settle() async -> Bool {
        for _ in 0..<2 where !isSettled {
            searchTask?.cancel()
            await reload(listScope)
        }
        return isSettled
    }

    var hasPasteTarget: Bool { pasteTarget != nil }

    func summary(for itemID: ClipboardItemID) -> ClipboardItemSummary? {
        clipboard.items.first { $0.id == itemID }
            ?? pinned.items.first { $0.id == itemID }
            ?? collection.items.first { $0.id == itemID }
    }

    /// Full record of a card: the expanded content and the drag payloads read it only
    /// once the user asks for it.
    func detail(for itemID: ClipboardItemID) async -> ClipboardItemDetail? {
        try? await store.detail(for: itemID)
    }

    /// Providers must resolve without MainActor: AppKit may synchronously wait during a drag.
    func dragSource(for item: ClipboardItemSummary) -> CardDragSource {
        let store = self.store
        let assets = store.assetStore
        return CardDragSource(itemID: item.id, kind: item.kind,
            loadDetail: { try? await store.detail(for: item.id) },
            readAsset: { try? await assets.readData(for: $0) },
            namedFile: { try? await assets.exportedFile(for: $0, named: $1) })
    }

    func assetData(for reference: AssetReference) async -> Data? {
        try? await store.assetStore.readData(for: reference)
    }

    func assetFileURL(for reference: AssetReference) -> URL {
        store.assetStore.fileURL(for: reference)
    }

    func isBusy(_ itemID: ClipboardItemID) -> Bool { busyItems.contains(itemID) }

    @Published var showsSavePrompt = false
    private var pendingNavigation: (@MainActor () -> Void)?
    var isSavingDraft: Bool { newItemDraft?.isSaving == true || newItemDraft?.isLoading == true || editor?.isSaving == true || (passwords.draft != nil && passwords.isBusy) }
    var hasActiveEditor: Bool { newItemDraft != nil || editor != nil || passwords.draft != nil }
    func requestLeavingEditor(_ action: @escaping @MainActor () -> Void) {
        guard hasActiveEditor else { action(); return }
        guard !isSavingDraft else { showStatus("Finishing your save…"); return }
        guard !showsSavePrompt else { return }
        if let draft = newItemDraft, !draft.hasChanges {
            newItemDraft = nil
            action()
            return
        }
        if let editor, !editor.hasChanges, pendingNewItemID != editor.itemID {
            closeEditor()
            action()
            return
        }
        if let draft = passwords.draft, !draft.hasChanges {
            passwords.discardDraft()
            action()
            return
        }
        pendingNavigation = action
        showsSavePrompt = true
    }
    func cancelPendingNavigation() { pendingNavigation = nil; showsSavePrompt = false }
    func discardAndContinue() {
        newItemDraft = nil
        closeEditor(); passwords.discardDraft()
        let action = pendingNavigation; pendingNavigation = nil; showsSavePrompt = false
        action?()
    }
    func saveAndContinue() async {
        if newItemDraft != nil { await saveNewItem() }
        if editor != nil { await saveEditor() }
        if passwords.draft != nil { await passwords.save() }
        guard !hasActiveEditor else { showsSavePrompt = false; return }
        let action = pendingNavigation; pendingNavigation = nil; showsSavePrompt = false
        action?()
    }
    // MARK: - Welcome

    /// Introduces Kopi to a new user, and reports whether it did. Whoever has cards already
    /// knows it.
    func welcomeIfNew() async -> Bool {
        guard !settings.settings.hasSeenWelcome else { return false }
        guard (try? await store.count()) == 0 else {
            settings.update { $0.hasSeenWelcome = true }
            return false
        }
        showsWelcome = true
        return true
    }

    func dismissWelcome() {
        guard showsWelcome else { return }
        showsWelcome = false
        settings.update { $0.hasSeenWelcome = true }
    }

    var welcomeHotkey: HotkeyDefinition? { settings.settings.activeHotkey }
    var welcomeRadialTrigger: RadialTrigger? { settings.settings.radialEnabled ? settings.settings.radialTrigger : nil }
    var welcomeHoverIsOn: Bool { settings.settings.hoverReveal.isEnabled }

    /// Searches the whole history, whatever was on show.
    func showSearch(_ text: String) {
        requestLeavingEditor { [weak self] in
            guard let self else { return }
            // Nothing may cover what was searched for.
            while self.hasSheet { self.closeSheet() }
            self.performSetSection(.all)
            self.performSetSourceApp(nil)
            self.performSetSource(nil)
            self.closePreview()
            self.queryText = text
        }
    }

    func goHome() {
        requestLeavingEditor { [weak self] in
            guard let self else { return }
            self.performSetSection(.all)
            self.performSetSourceApp(nil)
            self.setSource(nil)
            self.clearSearchText()
            self.closePreview(); self.notes.closePreview(); self.passwords.lock()
            Task { await self.reload(.allClipboard) }
        }
    }
    func addItem() {
        guard section != .notes else { return }
        requestLeavingEditor { [weak self] in
            guard let self else { return }
            self.closePreview(); self.notes.closePreview()
            if self.section == .passwords { self.passwords.beginCreate() }
            else {
                self.newItemDraft = NewItemDraft(folder: self.selectedFolder)
            }
        }
    }

    // MARK: - Panel lifecycle

    /// Geometry of the neck the panel grows out of, handed over by the window layer
    /// when the display under the pointer has a camera housing.
    func setPanelAttachment(_ attachment: PanelAttachment?) {
        guard panelAttachment != attachment else { return }
        panelAttachment = attachment
    }

    func panelDidOpen() {
        isOpen = true
        openingToken += 1
        if let pendingNotice {
            self.pendingNotice = nil
            showStatus(pendingNotice)
        }
        notes.setVisible(section == .notes)
        passwords.setVisible(section == .passwords)
        if section == .passwords { Task { await passwords.activate() } }
        if captureState.block != nil {
            // Access may have been allowed in System Settings since. If it was not, the
            // next read is refused and the block returns.
            Task { [service] in await service.clearAccessBlock() }
        }
        Task { await reloadFolders() }
        if section == .notes {
            Task { await notes.activate() }
        } else if section.showsClipboardCards {
            if let first = currentPage.items.first { scrollRequest = ScrollRequest(itemID: first.id) }
            if !currentPage.hasLoaded, !currentPage.isLoading { Task { await reload(listScope) } }
        }
    }

    /// Called by the window layer once the panel is ordered front, which is the moment
    /// the content settles in from the reset state published at open.
    func panelDidReveal() {
        isEntrancePlaying = true
        revealToken += 1
        if !sheetTakesText { focusRequest += 1 }
    }

    /// Called by the content once its entrance has played. A capture that landed
    /// while the animation ran is applied only now, so the grid never moves under it.
    func entranceDidFinish(token: Int) {
        guard token == revealToken, isEntrancePlaying else { return }
        isEntrancePlaying = false
        startCaptureReloadIfPending()
    }

    /// A background refresh is kept apart from the reveal: the panel gives one that is
    /// already settling a moment to finish, so the first frame shows a settled page
    /// when one is at hand. Opening is never held longer than that; the entrance defers
    /// the reloads a capture may ask for by itself.
    func settleBeforeReveal() async {
        let deadline = Date().addingTimeInterval(Self.settleWindow)
        while captureReloadTask != nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func panelDidClose() {
        isOpen = false
        notes.setVisible(false)
        passwords.setVisible(false)
        isEntrancePlaying = false
        searchTask?.cancel()
        // What somebody filled in halfway stays: the rest may be waiting in another application.
        let template = templateDraft?.hasChanges == true ? templateDraft : nil
        let folder = folderDraft?.folder.normalizedName.isEmpty == false ? folderDraft : nil
        closeOverlays()
        templateDraft = template
        if template == nil { folderDraft = folder }
        notes.closePreview()
        clearSearchText()
        expandedItemID = nil
        // The next opening starts at the top, with a page that is quick to show.
        for scope in [HistoryScope.allClipboard, .pinned, .collection] where page(for: scope).items.count > HistoryPage.defaultLimit {
            update(scope) { $0.items.removeLast($0.items.count - HistoryPage.defaultLimit) }
        }
        // Cards found by a search are not what an empty search field stands for.
        if section.showsClipboardCards, currentPage.question != question(for: listScope) {
            update(listScope) { $0 = Page() }
            pendingCaptureReload = true
        }
        selection = currentPage.items.first?.id
        Task { [search] in
            await search.cancel()
            startCaptureReloadIfPending()
        }
    }

    /// The panel is gone from the screen.
    func panelDidDisappear() {
        guard !isOpen else { return }
        clearSearchText()
    }

    func setSection(_ section: PanelSection) {
        requestLeavingEditor { [weak self] in self?.performSetSection(section) }
    }
    private func performSetSection(_ section: PanelSection) {
        guard self.section != section else { return }
        searchTask?.cancel()
        pendingCaptureReload = false
        self.section = section
        listToken += 1
        closeOverlays()
        notes.closePreview()
        passwords.setVisible(isOpen && section == .passwords)
        if section == .passwords { Task { await passwords.activate() } }
        selection = nil
        marks.clear()
        expandedItemID = nil
        clearSearchText()
        notes.setVisible(isOpen && section == .notes)
        if section == .notes {
            Task { await notes.activate() }
        } else {
            Task { await reload(listScope) }
        }
    }

    /// Shows the tab `step` places further on, and begins again after the last one.
    func showSection(_ step: Int) {
        let sections = PanelSection.allCases
        guard let index = sections.firstIndex(of: section) else { return }
        setSection(sections[(index + step + sections.count) % sections.count])
        focusRequest += 1
    }

    /// The sub row toggles: picking the selected chip again returns to plain history.
    func toggleSource(_ source: PanelSource) {
        setSource(self.source == source ? nil : source)
    }

    func setSource(_ source: PanelSource?) {
        requestLeavingEditor { [weak self] in self?.performSetSource(source) }
    }
    private func performSetSource(_ source: PanelSource?) {
        guard self.source != source else { return }
        self.source = source
        // Every shelf begins at its beginning, also one that was scrolled the last time.
        listToken += 1
        selectedFolderID = nil
        marks.clear()
        closePreview(); notes.closePreview(); passwords.lock()
        expandedItemID = nil
        Task { await reload(listScope) }
    }

    /// Shows one folder of the collection, or all of it.
    func setFolder(_ folderID: ClipFolderID?) {
        requestLeavingEditor { [weak self] in
            guard let self, self.source == .collection, self.selectedFolderID != folderID else { return }
            self.selectedFolderID = folderID
            self.listToken += 1
            self.marks.clear()
            self.closePreview()
            Task { await self.reload(self.listScope) }
        }
    }

    func setSourceApp(_ identifier: String?) {
        requestLeavingEditor { [weak self] in self?.performSetSourceApp(identifier) }
    }

    private func performSetSourceApp(_ identifier: String?) {
        let identifier = identifier.map(SourceAppInfo.canonicalBundleIdentifier)
        guard sourceAppBundleIdentifier != identifier else { return }
        sourceAppBundleIdentifier = identifier
        searchTask?.cancel()
        pendingCaptureReload = false
        closePreview()
        selection = nil
        expandedItemID = nil
        // Invalidate both requests and cached shelves before a new filter loads.
        for scope in [HistoryScope.allClipboard, .pinned, .collection] {
            loadGenerations[scope] = (loadGenerations[scope] ?? 0) + 1
            update(scope) { $0 = Page() }
        }
        Task { await reload(listScope) }
    }

    @discardableResult
    func copyColorValue(_ value: String) async -> Bool {
        do {
            _ = try await service.copyPlainTextToPasteboard(value)
            didCopy("Color value copied")
            return true
        } catch {
            report(error: error)
            return false
        }
    }

    /// Cards changed without the user doing anything here, for example because their
    /// retention period ended.
    func historyDidChange() {
        handleCaptureSignal()
        Task { await pasteQueue.forgetMissingCards() }
    }

    /// Loads the cards the panel would show, so the next open can be immediate.
    func warmUp() async {
        guard section.showsClipboardCards else { return }
        await reload(listScope)
    }

    // MARK: - Live updates

    /// A capture landed. A hidden panel refreshes its page in the background, so
    /// opening shows settled content; an open panel that is not searching reloads its
    /// scope so the new card shows up without reopening. Reloads are coalesced, so
    /// the newest capture is never lost while an earlier one is still being fetched.
    private func handleCaptureSignal() {
        guard section.showsClipboardCards, !isOpen || queryText.isEmpty else { return }
        pendingCaptureReload = true
        guard !isEntrancePlaying else { return }
        startCaptureReloadIfPending()
    }

    private func startCaptureReloadIfPending() {
        guard pendingCaptureReload, captureReloadTask == nil else { return }
        captureReloadTask = Task { [weak self] in
            await self?.drainCaptureReloads()
        }
    }

    private func drainCaptureReloads() async {
        defer { captureReloadTask = nil }
        while pendingCaptureReload, !isEntrancePlaying {
            pendingCaptureReload = false
            guard section.showsClipboardCards, !isOpen || queryText.isEmpty else { return }
            await reload(listScope)
        }
    }

    // MARK: - Selection and expansion

    /// Selects a card that is on show. One that is only being previewed, because it has left
    /// the list since, must not become an invisible target of the next key press.
    func selectForPaste(_ itemID: ClipboardItemID) {
        guard visibleCards.contains(where: { $0.id == itemID }) else { return }
        selection = itemID
    }

    /// Moves the selection with the arrow keys. In a preview, the neighbouring card is
    /// previewed instead.
    func moveSelection(_ direction: GridDirection) {
        let cards = visibleCards
        let shown = preview?.itemID ?? selection
        let current = shown.flatMap { shown in cards.firstIndex { $0.id == shown } }
        guard let index = direction.destination(from: current, count: cards.count, columns: gridColumns),
              cards[index].id != shown else { return }
        let itemID = cards[index].id
        selection = itemID
        scrollRequest = ScrollRequest(itemID: itemID)
        if presentation == .preview {
            previewTurn = direction == .left || direction == .up ? -1 : 1
            Task { await openPreview(itemID) }
        }
    }

    /// Everything that puts something on the clipboard ends here, unless it is pasted right away.
    ///
    /// - Parameter opening: When the panel was opened that the copy was asked for in. It can take so long
    ///   that the panel is there again for something else, and stays then.
    func didCopy(_ message: String, askedIn opening: Int? = nil) {
        guard let onCopied, !wasOpenedAgain(since: opening) else { return showStatus(message) }
        // What was said before is settled by this, except that a deletion can still be undone.
        if statusMessage?.offersUndo != true { statusMessage = nil }
        onCopied(message)
    }

    /// Half of the files is not what was meant, so that is said where another card can be chosen.
    func didCopy(_ copy: CardCopy, askedIn opening: Int? = nil) {
        if copy.isComplete { didCopy(copy.message, askedIn: opening) } else { showStatus(copy.message, isError: true) }
    }

    func wasOpenedAgain(since opening: Int?) -> Bool { isOpen && opening != nil && opening != openingToken }

    /// Marks a card as just copied, for a moment.
    func markCopied(_ itemID: ClipboardItemID) {
        copyCount += 1
        copyMark = CopyMark(itemID: itemID, token: copyCount)
        copyMarkTask?.cancel()
        copyMarkTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            self?.copyMark = nil
        }
    }

    func isExpanded(_ itemID: ClipboardItemID) -> Bool {
        expandedItemID == itemID
    }

    /// Only one card is expanded at a time; the chevron toggles the card it belongs to.
    func toggleExpanded(_ itemID: ClipboardItemID) {
        expandedItemID = expandedItemID == itemID ? nil : itemID
    }

    // MARK: - Loading

    /// Reloads the cards on show first, then the shelves behind them that were loaded.
    func reloadAll() async {
        await reload(listScope)
        for scope in [HistoryScope.allClipboard, .pinned, .collection] where scope != listScope && page(for: scope).hasLoaded {
            await load(scope: scope, reset: true, refreshesApplications: false)
        }
    }

    /// Returns once the scope is up to date. A reload that is replaced by a newer one
    /// waits for that one instead of returning before there is anything to see.
    func reload(_ scope: HistoryScope) async {
        var awaited = Task { await load(scope: scope, reset: true) }
        latestReload[scope] = awaited
        while true {
            await awaited.value
            guard let latest = latestReload[scope], latest != awaited else { break }
            awaited = latest
        }
        latestReload[scope] = nil
    }

    func loadMoreIfNeeded(_ item: ClipboardItemSummary) {
        guard section.showsClipboardCards else { return }
        let scope = listScope
        let page = page(for: scope)
        guard page.items.last?.id == item.id, page.hasMore, !page.isLoading, !page.isLoadingMore else { return }
        Task { await load(scope: scope, reset: false) }
    }

    private func load(scope: HistoryScope, reset: Bool, debounce: Bool = false, refreshesApplications: Bool = true) async {
        guard !Task.isCancelled else { return }
        let existing = page(for: scope)
        guard let question = question(for: scope) else { return }
        if !reset, existing.isLoadingMore { return }
        let isRefresh = reset && existing.question == question
        let depth = isRefresh ? max(HistoryPage.defaultLimit, existing.items.count) : HistoryPage.defaultLimit
        var query = question
        query.page = HistoryPage(offset: reset ? 0 : existing.items.count, limit: depth)
        let generation = (loadGenerations[scope] ?? 0) + 1
        loadGenerations[scope] = generation
        defer {
            if loadGenerations[scope] == generation, page(for: scope).isLoading || page(for: scope).isLoadingMore {
                update(scope) {
                    $0.isLoading = false
                    $0.isLoadingMore = false
                }
            }
        }
        // Every published change redraws the grid, so a refresh in place announces nothing
        // until there is something new to show.
        if !reset {
            update(scope) { $0.isLoadingMore = true }
        } else if !existing.hasLoaded || existing.error != nil {
            update(scope) {
                $0.isLoading = true
                $0.error = nil
            }
        }

        do {
            var result: HistoryPageResult
            if section.showsClipboardCards, scope == listScope {
                let delivery = try await search.search(query, debounce: debounce)
                guard !delivery.isSuperseded, let page = delivery.page else { return }
                result = page
            } else {
                // Refreshing a hidden shelf must not supersede the visible tab's search.
                result = try await store.page(query)
            }
            // The store limits one answer, so a very deep list is refreshed in parts.
            while reset, result.items.count < depth, result.hasMore, !Task.isCancelled {
                query.page = HistoryPage(offset: result.items.count, limit: depth - result.items.count)
                let next = try await store.page(query)
                guard !next.items.isEmpty else { break }
                result = HistoryPageResult(items: result.items + next.items, totalCount: next.totalCount,
                                           page: result.page, searchMode: next.searchMode)
            }
            guard !Task.isCancelled, loadGenerations[scope] == generation else { return }
            apply(result, scope: scope, reset: reset, question: question)
            if reset, refreshesApplications, let applications = try? await store.sourceApplications(),
               applications != sourceApplications {
                sourceApplications = applications
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  loadGenerations[scope] == generation else { return }
            update(scope) {
                $0.isLoading = false
                $0.isLoadingMore = false
                $0.error = userFacingDescription(error)
                $0.hasLoaded = true
            }
        }
    }

    private func apply(_ result: HistoryPageResult, scope: HistoryScope, reset: Bool, question: HistoryQuery) {
        let current = page(for: scope)
        let merged: [ClipboardItemSummary]
        if reset {
            merged = result.items
        } else {
            let known = Set(current.items.map(\.id))
            merged = current.items + result.items.filter { !known.contains($0.id) }
        }
        if reset, scope == listScope, current.question != question {
            listToken += 1
            // Another search is about its best match, not about what was selected before it.
            if isOpen, let previous = current.question, previous.searchText != question.searchText { selection = nil }
        }
        if !current.hasLoaded || current.isLoading || current.isLoadingMore || current.error != nil
            || current.question != question || current.totalCount != result.totalCount || current.items != merged {
            let change = { [self] in
                update(scope) { page in
                    page.items = merged
                    page.totalCount = result.totalCount
                    page.isLoading = false
                    page.isLoadingMore = false
                    page.hasLoaded = true
                    page.error = nil
                    page.question = question
                }
            }
            if reset, isOpen, current.hasLoaded, current.question == question,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               Self.isSmallChange(from: current.items, to: merged) {
                withAnimation(KopiMotion.expansion, change)
            } else {
                change()
            }
        }
        reconcileSelection(scope: scope, items: merged)
        if scope == listScope, !marks.isEmpty { marks.keep(only: Set(merged.map(\.id))) }
        if let expanded = expandedItemID, !merged.contains(where: { $0.id == expanded }) {
            expandedItemID = nil
        }
    }

    /// Whether the same list only gained, lost or moved a card or two. That is worth
    /// watching happen; a different list is simply shown.
    static func isSmallChange(from old: [ClipboardItemSummary], to new: [ClipboardItemSummary]) -> Bool {
        guard !old.isEmpty, !new.isEmpty, abs(old.count - new.count) <= 2 else { return false }
        let before = Set(old.map(\.id))
        return new.count { !before.contains($0.id) } <= 2
    }

    /// The selection always names a card of the page on show. A hidden page settles
    /// its card while the panel is away, so opening never moves the ring; the newest
    /// card is the one waiting for Return.
    private func reconcileSelection(scope: HistoryScope, items: [ClipboardItemSummary]) {
        guard section.showsClipboardCards, scope == listScope else { return }
        if isOpen, let selected = selection, items.contains(where: { $0.id == selected }) { return }
        if selection != items.first?.id { selection = items.first?.id }
    }

    private func scheduleSearch() {
        guard isOpen, section.showsClipboardCards else { return }
        searchTask?.cancel()
        pendingCaptureReload = false
        let scope = listScope
        searchTask = Task { [weak self] in
            guard let self else { return }
            await self.load(scope: scope, reset: true, debounce: true)
        }
    }

    /// What the grid of a scope currently asks for, whatever page of it.
    private func question(for scope: HistoryScope) -> HistoryQuery? {
        PanelSelection(section: section, source: PanelSource(scope: scope))
            .query(text: queryText, sourceAppBundleIdentifier: sourceAppBundleIdentifier, folderID: selectedFolderID)
    }

    private func clearSearchText() {
        guard !queryText.isEmpty else { return }
        suppressesSearch = true
        queryText = ""
        suppressesSearch = false
    }

    func page(for scope: HistoryScope) -> Page {
        switch scope {
        case .allClipboard: clipboard
        case .pinned: pinned
        case .collection: collection
        }
    }

    private func update(_ scope: HistoryScope, _ change: (inout Page) -> Void) {
        switch scope {
        case .allClipboard: change(&clipboard)
        case .pinned: change(&pinned)
        case .collection: change(&collection)
        }
    }

    // MARK: - Mutations

    func togglePin(_ itemID: ClipboardItemID) async {
        guard !busyItems.contains(itemID) else { return }
        // A previewed card may not be on a loaded page.
        guard let summary = summary(for: itemID) ?? preview?.detail.flatMap({ $0.id == itemID ? $0.summary : nil }) else { return }
        guard !summary.isCollection else {
            showStatus("Collected cards are kept already")
            return
        }
        busyItems.insert(itemID)
        defer { busyItems.remove(itemID) }
        let pinning = !summary.isPinned
        do {
            _ = try await store.setPinned(pinning, for: itemID)
            await refreshPreviewDetail(of: itemID)
            await reloadAll()
            showStatus(pinning ? "Pinned" : "Unpinned")
        } catch {
            report(error: error)
        }
    }

    /// Keeps an open preview in step with a change made to its card.
    private func refreshPreviewDetail(of itemID: ClipboardItemID) async {
        guard preview?.itemID == itemID, let detail = try? await store.detail(for: itemID),
              preview?.itemID == itemID, preview?.detail != nil else { return }
        preview?.detail = detail
    }

    func delete(_ itemID: ClipboardItemID) async { await delete([itemID]) }

    /// Deletes cards. They can be brought back for a moment, from the footer or with ⌘Z, and
    /// after that from Recently Deleted for as long as the user chose to keep them.
    func delete(_ itemIDs: [ClipboardItemID]) async {
        do {
            await finishPendingDeletion()
            let deleted = try await store.moveToTrash(itemIDs)
            if let preview, itemIDs.contains(preview.itemID) { closePreview() }
            selectNeighbour(of: itemIDs)
            marks.clear()
            pasteQueue.forget(itemIDs)
            await reloadAll()
            // The card is still folding away, and undoing brings it back, so its picture is
            // only let go once the deletion is final.
            guard !deleted.isEmpty else {
                itemIDs.forEach(previews.invalidate)
                return
            }
            // Another deletion may have come to its end meanwhile; its time must not end this one's.
            deletionTask?.cancel()
            pendingDeletions = deleted
            deletionTask = Task { [weak self] in
                try? await Task.sleep(for: Self.undoWindow)
                guard !Task.isCancelled else { return }
                await self?.finishPendingDeletion()
            }
            showStatus(deleted.count == 1 ? "Deleted" : "Deleted \(deleted.count) cards", offersUndo: true, duration: Self.undoWindow)
        } catch {
            report(error: error)
        }
    }

    /// The card that takes the deleted one's place, so several can be removed in a row.
    private func selectNeighbour(of itemIDs: [ClipboardItemID]) {
        guard let selected = selection, itemIDs.contains(selected) else { return }
        let cards = visibleCards
        guard let index = cards.firstIndex(where: { $0.id == selected }) else { selection = nil; return }
        let stays = { (card: ClipboardItemSummary) in !itemIDs.contains(card.id) }
        selection = (cards[index...].first(where: stays) ?? cards[..<index].last(where: stays))?.id
    }

    func undoDeletion() async {
        guard !pendingDeletions.isEmpty else { return }
        let ids = pendingDeletions.map(\.id)
        pendingDeletions = []
        deletionTask?.cancel()
        do {
            let restored = try await store.restoreFromTrash(ids)
            await reloadAll()
            guard !restored.isEmpty else {
                showStatus(ids.count == 1 ? "This card was removed for good" : "These cards were removed for good", isError: true)
                return
            }
            if let first = restored.first, visibleCards.contains(where: { $0.id == first }) {
                selection = first
                scrollRequest = ScrollRequest(itemID: first)
            }
            showStatus(restored.count > 1 ? "Restored \(restored.count) cards" : "Restored")
        } catch {
            report(error: error)
        }
    }

    /// Cards that are back, or gone for good, cannot be brought back any more.
    func forgetDeletions(_ itemIDs: [ClipboardItemID]? = nil) {
        guard !pendingDeletions.isEmpty else { return }
        pendingDeletions.removeAll { itemIDs?.contains($0.id) ?? true }
        guard pendingDeletions.isEmpty else { return }
        deletionTask?.cancel()
        if statusMessage?.offersUndo == true { statusMessage = nil }
    }

    /// The history was cleared, along with everything that could have been brought back.
    func historyWasCleared() async {
        forgetDeletions()
        await reloadAll()
        await pasteQueue.forgetMissingCards()
    }

    /// Ends the chance to undo the last deletion, which also happens when Kopi quits. Whether
    /// the cards stay among the recently deleted ones is up to the user's settings.
    func finishPendingDeletion() async {
        guard !pendingDeletions.isEmpty else { return }
        let ids = pendingDeletions.map(\.id)
        pendingDeletions = []
        deletionTask?.cancel()
        if statusMessage?.offersUndo == true { statusMessage = nil }
        ids.forEach(previews.invalidate)
        if settings.settings.deletedCardRetention == .none { try? await store.removeFromTrash(ids) }
    }

    // MARK: - Copying variations and opening

    /// Copies only the text of a card, optionally changed on the way.
    func copyPlainText(_ itemID: ClipboardItemID, transform: TextTransform? = nil) async {
        do {
            _ = try await service.copyPlainTextToPasteboard(of: itemID, transform: transform)
            selectForPaste(itemID)
            markCopied(itemID)
            didCopy(transform.map { "Copied: \($0.displayName)" } ?? "Copied as plain text")
        } catch {
            report(error: error)
        }
    }

    /// Reads the text in an image card and copies it.
    func copyTextInImage(_ itemID: ClipboardItemID) async {
        guard !busyItems.contains(itemID) else { return }
        busyItems.insert(itemID)
        defer { busyItems.remove(itemID) }
        let opening = openingToken, asked = await service.copyRequest()
        do {
            guard let asset = try await store.detail(for: itemID)?.representations.first(where: { $0.kind.isImage })?.asset else {
                throw ClipboardServiceError.nothingToWrite(itemID)
            }
            // Only a wait that is worth explaining is explained.
            let notice = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.showStatus("Reading the text… The first time can take half a minute", duration: .seconds(60))
            }
            defer { notice.cancel() }
            let text = try await ImageTextRecognizer.text(inImageAt: assetFileURL(for: asset))
            guard !text.isEmpty else {
                showStatus("No text found in this image")
                return
            }
            _ = try await service.copyPlainTextToPasteboard(text, asked: asked)
            didCopy("Text in image copied", askedIn: opening)
        } catch {
            report(error: error)
        }
    }

    /// What opening a card opens: the address of a link, or the files of a file card.
    func openTargets(of itemID: ClipboardItemID) async -> [URL] {
        guard let detail = try? await store.detail(for: itemID) else { return [] }
        switch detail.summary.kind {
        case .link:
            // Only web and mail addresses: a copied link must not be able to launch
            // anything else. Links saved by earlier versions may lack the scheme.
            guard let stored = detail.summary.primaryURL, let url = LinkInput.normalizedURL(from: stored.absoluteString) else { return [] }
            return ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? [url] : []
        case .files:
            return detail.fileReferences.filter(\.isOriginalAvailable).map(\.url)
        case .text, .richText, .image:
            return []
        }
    }

    func deletePinned(_ itemID: ClipboardItemID) async {
        guard let summary = summary(for: itemID), summary.isPinned else { return }
        await delete(itemID)
    }

    // MARK: - Collection

    func selectNewItemMode(_ mode: NewItemDraft.Mode) {
        guard let draft = newItemDraft, !isSavingDraft, draft.mode != mode else { return }
        // Text and Markdown are written the same way, so what was typed can stay.
        let written: [NewItemDraft.Mode] = [.text, .markdown]
        if written.contains(draft.mode), written.contains(mode), draft.attachment == nil, !draft.richText.hasFormatting {
            newItemDraft?.mode = mode
            newItemDraft?.richText = RichTextDocument(plainText: draft.text)
        }
        else if draft.hasContent { pendingNewItemMode = mode }
        else { applyNewItemMode(mode) }
    }

    func cancelNewItemModeChange() { pendingNewItemMode = nil }

    func confirmNewItemModeChange(_ requestedMode: NewItemDraft.Mode? = nil) {
        guard let mode = requestedMode ?? pendingNewItemMode, !isSavingDraft else { return }
        applyNewItemMode(mode)
    }

    private func applyNewItemMode(_ mode: NewItemDraft.Mode) {
        newItemDraft?.mode = mode
        newItemDraft?.text = ""
        newItemDraft?.richText = RichTextDocument(plainText: "")
        newItemDraft?.attachment = nil
        newItemDraft?.error = nil
        pendingNewItemMode = nil
    }

    func updateNewItemText(_ text: String) {
        guard let draft = newItemDraft, !isSavingDraft, draft.attachment == nil,
              draft.mode == .text || draft.mode == .link || draft.mode == .markdown else { return }
        newItemDraft?.text = text
        newItemDraft?.richText = RichTextDocument(plainText: text)
        newItemDraft?.error = nil
    }

    func updateNewItemRichText(_ document: RichTextDocument) {
        guard newItemDraft?.mode == .text, !isSavingDraft else { return }
        newItemDraft?.richText = document
        newItemDraft?.text = document.plainText
        newItemDraft?.error = nil
    }

    func updateNewItemLabel(_ label: String) {
        guard newItemDraft != nil, !isSavingDraft else { return }
        newItemDraft?.label = label
        newItemDraft?.error = nil
    }

    func cancelNewItem() { requestLeavingEditor { [weak self] in self?.newItemDraft = nil } }

    func removeNewItemAttachment(_ id: UUID) {
        guard !isSavingDraft else { return }
        if newItemDraft?.attachment?.id == id {
            newItemDraft?.attachment = nil
            newItemDraft?.error = nil
        }
    }

    func pasteIntoNewItem() async {
        await loadNewItemAttachments { [service] in
            let snapshot = try await service.readSnapshotForUser()
            try Self.validateSingleItem(snapshot)
            return [NewItemAttachment(snapshot: snapshot)]
        }
    }

    func dropIntoNewItem(_ providers: [NSItemProvider]) {
        Task {
            await loadNewItemAttachments {
                guard providers.count == 1 else { throw NewItemImportError.oneItemOnly }
                let snapshot = await DroppedContent.snapshot(from: providers)
                try Self.validateSingleItem(snapshot)
                if newItemDraft?.mode == .image, CaptureProcessor.kind(of: snapshot) == .files,
                   let rawURL = snapshot.string(for: ClipboardRepresentationKind.fileURL.pasteboardType),
                   let url = URL(string: rawURL), url.isFileURL {
                    return try await NewItemImport.files([url], asImages: true)
                }
                return [NewItemAttachment(snapshot: snapshot)]
            }
        }
    }

    func importNewItemFiles(_ urls: [URL], asImages: Bool) async {
        await loadNewItemAttachments {
            guard urls.count == 1 else { throw NewItemImportError.oneItemOnly }
            return try await NewItemImport.files(urls, asImages: asImages)
        }
    }

    func chooseNewItemFiles(asImages: Bool) {
        guard let draft = newItemDraft, !draft.hasContent, !isSavingDraft, let window = NSApp.keyWindow else { return }
        guard draft.mode == (asImages ? .image : .file) else { return }
        let id = newItemDraft?.id
        let picker = NSOpenPanel()
        picker.title = asImages ? "Choose Image" : "Choose File"
        picker.prompt = "Choose"
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = !asImages
        picker.canChooseFiles = true
        if asImages { picker.allowedContentTypes = [.image] }
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, self.newItemDraft?.id == id else { return }
            let urls = picker.urls
            Task { await self.importNewItemFiles(urls, asImages: asImages) }
        }
    }

    private func loadNewItemAttachments(_ load: () async throws -> [NewItemAttachment]) async {
        guard var draft = newItemDraft, !isSavingDraft else { return }
        guard !draft.hasContent else { newItemDraft?.error = NewItemImportError.oneItemOnly.localizedDescription; return }
        draft.isLoading = true; draft.error = nil; newItemDraft = draft
        do {
            let attachments = try await load()
            guard newItemDraft?.id == draft.id else { return }
            guard attachments.count == 1 else { throw NewItemImportError.oneItemOnly }
            let attachment = attachments[0]
            switch attachment.kind {
            case .text:
                newItemDraft?.mode = .text
                let text = attachment.snapshot.string(for: ClipboardRepresentationKind.plainText.pasteboardType) ?? ""
                newItemDraft?.text = text
                newItemDraft?.richText = RichTextDocument(plainText: text)
            case .link:
                newItemDraft?.mode = .link
                newItemDraft?.text = attachment.snapshot.string(for: ClipboardRepresentationKind.link.pasteboardType) ?? ""
            case .richText:
                newItemDraft?.mode = .text
                newItemDraft?.attachment = attachment
            case .files:
                newItemDraft?.mode = .file
                newItemDraft?.attachment = attachment
            case .image:
                newItemDraft?.mode = .image
                newItemDraft?.attachment = attachment
            case nil: throw NewItemImportError.unsupported
            }
        } catch {
            guard newItemDraft?.id == draft.id else { return }
            newItemDraft?.error = userFacingDescription(error)
        }
        newItemDraft?.isLoading = false
    }

    private static func validateSingleItem(_ snapshot: PasteboardSnapshot) throws {
        guard CaptureProcessor.kind(of: snapshot) != nil else { throw NewItemImportError.unsupported }
        guard snapshot.items.filter({ !$0.isEmpty }).count == 1,
              snapshot.strings(for: ClipboardRepresentationKind.fileURL.pasteboardType).count <= 1 else { throw NewItemImportError.oneItemOnly }
    }

    func saveNewItem() async {
        guard var draft = newItemDraft, !isSavingDraft else { return }
        guard draft.hasContent else {
            newItemDraft?.error = "Write something, paste content, or add files or images first."
            return
        }
        draft.isSaving = true; draft.error = nil; newItemDraft = draft
        do {
            let snapshot: PasteboardSnapshot
            if let attachment = draft.attachment {
                snapshot = attachment.snapshot
            } else if draft.mode == .link {
                guard let url = LinkInput.normalizedURL(from: draft.text) else { throw EditorValidation.invalidURL }
                snapshot = PasteboardSnapshot(changeCount: 0, items: [PasteboardItemSnapshot(flavours: [
                    PasteboardFlavour(type: ClipboardRepresentationKind.link.pasteboardType, string: url.absoluteString),
                    PasteboardFlavour(type: ClipboardRepresentationKind.plainText.pasteboardType, string: url.absoluteString)
                ])])
            } else if draft.mode == .markdown, let document = RichTextCoding.document(fromHTML: MarkdownDocument.html(from: draft.text)) {
                // The plain text stays the Markdown that was written.
                snapshot = PasteboardSnapshot(changeCount: 0, items: [PasteboardItemSnapshot(flavours: [
                    PasteboardFlavour(type: ClipboardRepresentationKind.plainText.pasteboardType, string: draft.text),
                    PasteboardFlavour(type: ClipboardRepresentationKind.html.pasteboardType, string: document.html()),
                    PasteboardFlavour(type: ClipboardRepresentationKind.rtf.pasteboardType, data: document.rtf())
                ])])
            } else if draft.richText.hasFormatting {
                let document = RichTextCoding.completed(draft.richText)
                snapshot = PasteboardSnapshot(changeCount: 0, items: [PasteboardItemSnapshot(flavours: [
                    PasteboardFlavour(type: ClipboardRepresentationKind.plainText.pasteboardType, string: document.plainText),
                    PasteboardFlavour(type: ClipboardRepresentationKind.html.pasteboardType, string: document.html()),
                    PasteboardFlavour(type: ClipboardRepresentationKind.rtf.pasteboardType, data: document.rtf())
                ])])
            } else {
                snapshot = NewItemImport.text(draft.text, detectsLinks: false)
            }
            let saved = try await service.capture(snapshot, into: .collection, label: draft.label)
            if let folder = draft.folder { try await store.setFolder(folder.id, for: [saved.itemID]) }
            newItemDraft = nil
            performSetSection(.all)
            performSetSource(.collection)
            performSetSourceApp(nil)
            selectedFolderID = draft.folder?.id
            clearSearchText()
            await reload(.collection)
            onCollected?()
            showStatus("Added to Collection")
        } catch {
            newItemDraft?.isSaving = false
            newItemDraft?.error = userFacingDescription(error)
            await reload(.collection)
        }
    }

    /// The New Item action: a brand-new card on the shelf, opened in the editor so the
    /// user can type and Save. Cancelling the editor takes the card away again, unless
    /// it was saved.
    func createCollectionItem() async {
        clearSearchText()
        do {
            let result = try await store.insert(.newCollectionItem())
            pendingNewItemID = result.itemID
            await reload(.collection)
            await beginEditing(result.itemID)
            guard editor == nil else { return }
            // The editor refused to open, so the card it was made for is taken away again.
            discardPendingNewItem()
        } catch {
            report(error: error)
        }
    }

    /// ⌘V on the collection: the current clipboard becomes a card on the shelf, through
    /// the same capture pipeline that a copy goes through.
    func pasteClipboardIntoCollection() async {
        clearSearchText()
        do {
            let result = try await service.captureClipboard(into: .collection)
            if let selectedFolderID { try await store.setFolder(selectedFolderID, for: [result.itemID]) }
            await reload(.collection)
            onCollected?()
            showStatus(Self.collectionStatus(created: result.didCreateItem ? 1 : 0, collapsed: result.didCreateItem ? 0 : 1))
        } catch {
            await reload(listScope)
            report(error: error)
        }
    }

    /// A drop on the collection: a card dragged from another chip, or content dropped
    /// from another application or Finder. Both end up on the shelf through the core.
    func collectDropped(_ providers: [NSItemProvider], into folderID: ClipFolderID? = nil) {
        Task { [weak self] in
            await self?.performCollectionDrop(providers, into: folderID ?? self?.selectedFolderID)
        }
    }

    private func performCollectionDrop(_ providers: [NSItemProvider], into folderID: ClipFolderID?) async {
        var cardIDs: [ClipboardItemID] = []
        var content: [NSItemProvider] = []
        for provider in providers {
            if let itemID = await DroppedContent.cardIdentifier(in: provider) {
                cardIDs.append(itemID)
            } else {
                content.append(provider)
            }
        }

        // Dropped among the cards of the collection it has to show up there. On the chip it must not
        // take away the search the card was found with.
        if isShowingCollection { clearSearchText() }
        var created = 0
        var collapsed = 0
        do {
            var collected: [ClipboardItemID] = []
            for itemID in cardIDs {
                let result = try await store.addToCollection(itemID)
                collected.append(result.itemID)
                if result.didCreateItem {
                    created += 1
                } else {
                    collapsed += 1
                }
            }
            if !content.isEmpty {
                let snapshot = await DroppedContent.snapshot(from: content)
                if !snapshot.isEmpty {
                    let result = try await service.capture(snapshot, into: .collection)
                    collected.append(result.itemID)
                    if result.didCreateItem {
                        created += 1
                    } else {
                        collapsed += 1
                    }
                }
            }
            if let folderID { try await store.setFolder(folderID, for: collected) }
        } catch {
            await reload(listScope)
            report(error: error)
            return
        }
        // A drop on the Collection chip arrives while other cards are on show.
        if listScope != .collection { await reload(listScope) }
        await reload(.collection)
        onCollected?()
        if created + collapsed == 0 {
            showStatus("There is nothing in this that Kopi can keep", isError: true)
        } else if let folder = folders.first(where: { $0.id == folderID }) {
            showStatus(created + collapsed == 1 ? "Moved to \(folder.name)" : "Moved \(created + collapsed) items to \(folder.name)")
        } else {
            showStatus(Self.collectionStatus(created: created, collapsed: collapsed))
        }
    }

    private static func collectionStatus(created: Int, collapsed: Int) -> String {
        if created == 0 { return "Already in Collection" }
        if created == 1 { return "Added to Collection" }
        return "Added \(created) items to Collection"
    }

    /// A New Item card that the editor closed without saving.
    private func discardPendingNewItem() {
        guard let discarded = pendingNewItemID else { return }
        pendingNewItemID = nil
        Task { [weak self] in
            guard let self else { return }
            _ = try? await store.delete(discarded)
            await reload(.collection)
        }
    }

    // MARK: - Previews

    /// - Parameter origin: Where in the panel it was asked for, when a card was clicked.
    func openPreview(_ itemID: ClipboardItemID, from origin: CGPoint? = nil) async {
        if hasActiveEditor {
            requestLeavingEditor { [weak self] in Task { await self?.openPreview(itemID, from: origin) } }
            return
        }
        previewOrigin = origin
        closeEditor()
        let requestID = UUID()
        previewRequestID = requestID
        var card = summary(for: itemID)
        if card == nil {
            card = (try? await store.summary(for: itemID)) ?? nil
        }
        guard previewRequestID == requestID, let summary = card else { return }
        // Read before anything is shown: it takes a millisecond, and the preview then opens
        // at its final size instead of changing it halfway through its entrance.
        let detail = try? await store.detail(for: itemID)
        guard previewRequestID == requestID else { return }
        // Return and the arrow keys act on the card that is being looked at.
        if visibleCards.contains(where: { $0.id == itemID }) { selection = itemID }
        preview = PreviewState(itemID: itemID)
        presentation = .preview
        let text = detail?.plainText ?? summary.excerpt
        if let detail {
            let shown = text.prefix(PreviewState.textLimit)
            preview?.text = String(shown)
            preview?.isTextCut = shown.endIndex < text.endIndex
            preview?.detail = detail
        } else {
            preview?.error = "The card could not be loaded."
        }
        if summary.kind == .text {
            let code = await previews.codeHighlight(for: summary, text: text)
            guard previewRequestID == requestID else { return }
            preview?.code = code
        } else if summary.kind == .richText {
            await previews.load(summary, isWhole: true)
            guard previewRequestID == requestID else { return }
        }
        if summary.kind == .image {
            let image = await previews.largeImage(for: summary, maxPixelSize: 2560)
            guard previewRequestID == requestID else { return }
            preview?.image = image
            if image == nil { preview?.error = "The image could not be decoded." }
        }
        preview?.isLoading = false
        // Counting the words of a long text takes a moment, which nobody has to wait for.
        guard let detail else { return }
        let facts = await previews.facts(about: detail, code: preview?.code?.language)
        guard previewRequestID == requestID else { return }
        preview?.facts = facts
    }

    func closePreview() {
        guard editor == nil else { return }
        previewRequestID = UUID()
        preview = nil
        presentation = .grid
    }

    // MARK: - Editors

    func beginEditing(_ itemID: ClipboardItemID) async {
        if hasActiveEditor {
            requestLeavingEditor { [weak self] in Task { await self?.beginEditing(itemID) } }
            return
        }
        let requestID = UUID()
        editorRequestID = requestID
        do {
            guard let detail = try await store.detail(for: itemID) else {
                throw HistoryStoreError.itemNotFound(itemID)
            }
            guard editorRequestID == requestID else { return }
            // An editor of another card replaces this one; an unsaved New Item of it goes
            // with it. The card this editor is for is left alone.
            if pendingNewItemID != itemID {
                discardPendingNewItem()
            }
            closePreview()
            editor = makeEditor(from: detail)
            presentation = .editor
        } catch {
            guard editorRequestID == requestID else { return }
            report(error: error)
        }
    }

    func cancelEditor() {
        requestLeavingEditor { [weak self] in self?.closeEditor() }
    }

    func updateEditor(_ change: (inout EditorState) -> Void) {
        guard var editor else { return }
        change(&editor)
        self.editor = editor
    }

    func saveEditor() async {
        guard var editor, !editor.isSaving else { return }
        editor.error = nil
        editor.isSaving = true
        self.editor = editor
        let requestID = editorRequestID

        do {
            try validateNewItem(editor)
            guard editor.hasChanges else {
                closeEditor()
                return
            }
            let edit = try makeEdit(from: editor)
            _ = try await store.edit(edit, for: editor.itemID)
            previews.invalidate(editor.itemID)
            guard editorRequestID == requestID else { return }
            pendingNewItemID = nil
            closeEditor()
            await reloadAll()
            showStatus("Saved")
        } catch {
            guard editorRequestID == requestID else { return }
            editor.isSaving = false
            editor.error = userFacingDescription(error)
            self.editor = editor
        }
    }

    /// A New Item has to gain content before it is saved: an empty card would stay on
    /// the shelf for good.
    private func validateNewItem(_ editor: EditorState) throws {
        guard editor.itemID == pendingNewItemID else { return }
        guard !editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EditorValidation.emptyNewItem
        }
    }

    /// The editor going away without a save takes a New Item card with it, so cancelling
    /// never leaves an empty card behind. A save clears the marker first.
    private func closeEditor() {
        editorRequestID = UUID()
        editor = nil
        if presentation == .editor {
            presentation = .grid
        }
        discardPendingNewItem()
    }

    private func closeOverlays() {
        previewRequestID = UUID()
        preview = nil
        marks.clear()
        folderDraft = nil
        templateDraft = nil
        comparison = nil
        qrCode = nil
        showsPasteQueue = false
        showsRecentlyDeleted = false
        closeEditor()
        presentation = .grid
    }

    private func makeEditor(from detail: ClipboardItemDetail) -> EditorState {
        let summary = detail.summary
        let editableText = detail.editableText ?? ""
        let content = EditorState.Content(
            label: summary.label ?? "",
            text: editableText,
            richText: storedRichText(of: detail) ?? RichTextDocument(plainText: editableText),
            url: summary.primaryURL?.absoluteString ?? ""
        )
        return EditorState(
            itemID: summary.id,
            kind: editorKind(for: summary.kind),
            summary: summary,
            label: content.label,
            text: content.text,
            richText: content.richText,
            url: content.url,
            original: content
        )
    }

    private func editorKind(for kind: ClipboardItemKind) -> EditorState.Kind {
        switch kind {
        case .text: .text
        case .richText: .richText
        case .link: .link
        case .image, .files: .labelOnly
        }
    }

    func storedRichText(of detail: ClipboardItemDetail) -> RichTextDocument? {
        if let data = detail.representation(.rtf)?.data {
            return RichTextCoding.document(fromRTF: data)
        }
        if let html = detail.representation(.html)?.text {
            return RichTextCoding.document(fromHTML: html)
        }
        return nil
    }

    private func makeEdit(from editor: EditorState) throws -> ClipboardItemEdit {
        let label = editor.label.trimmingCharacters(in: .whitespacesAndNewlines)
        // Renaming a card leaves its content exactly as it was copied.
        guard editor.hasContentChanges else { return .label(label) }
        switch editor.kind {
        case .text:
            if editor.richText.hasFormatting {
                return ClipboardItemEdit(label: label, richText: RichTextCoding.completed(editor.richText))
            }
            return .text(editor.text, label: label)
        case .richText:
            return ClipboardItemEdit(label: label, richText: RichTextCoding.completed(editor.richText))
        case .link:
            guard let url = LinkInput.normalizedURL(from: editor.url) else {
                throw EditorValidation.invalidURL
            }
            return .link(url, label: label)
        case .labelOnly:
            return .label(label)
        }
    }

    // MARK: - Status

    func showStatus(_ text: String, isError: Bool = false, offersUndo: Bool = false, duration: Duration = .seconds(4)) {
        statusMessage = StatusMessage(text: text, isError: isError, offersUndo: offersUndo)
        if isOpen { Announcement.post(text) }
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    /// Queues a message for the next time the panel opens.
    func queueStatus(_ text: String) {
        if isOpen {
            showStatus(text)
        } else {
            pendingNotice = text
        }
    }

    func report(error: any Error) {
        showStatus(userFacingDescription(error), isError: true)
    }
}

/// What the editors reject before anything is written.
enum EditorValidation: Error, Equatable {
    case invalidURL
    case emptyNewItem
}
