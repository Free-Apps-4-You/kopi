import AppKit
import Combine
import Foundation
import KopiCore
import UniformTypeIdentifiers

/// State of the Settings window.
///
/// The settings themselves live in ``KopiSettingsStore``; this model only reads them,
/// changes them and reports what the environment did with them. Retention is read from
/// and written to ``HistoryStore``, which owns it.
@MainActor
final class SettingsViewModel: ObservableObject {
    let settings: KopiSettingsStore
    let notes: NotesTabViewModel

    @Published private(set) var retention: HistoryRetention = .default
    @Published private(set) var statistics: HistoryStatistics?
    @Published private(set) var launchAtLoginStatus: LaunchAtLogin.Status = .disabled
    @Published private(set) var isClearingHistory = false
    /// A backup is being written or brought back.
    @Published private(set) var isBackingUp = false
    @Published private(set) var message: String?
    /// The shortcut that takes the next key press.
    @Published private(set) var recording: ShortcutSlot?
    @Published private(set) var diagnostics: [DiagnosticFact] = []
    /// Whether macOS lets Kopi paste, which can change while this window is open.
    @Published private(set) var canPaste = PasteSender().isAllowed()
    private var permissionTask: Task<Void, Never>?
    @Published var newExcludedApplication: String = ""
    @Published var newIgnoredText: String = ""
    /// Drives the Clear History confirmation dialog.
    @Published var isConfirmingClear = false
    @Published var isConfirmingReset = false
    /// A rule that would remove cards at once, until the user agrees to it.
    @Published var pendingRule: PendingRule?

    struct PendingRule: Identifiable {
        let title: String
        let message: String
        let apply: @MainActor () async -> Void
        var id: String { title }
    }
    /// Applications currently running, offered as exclusion candidates.
    @Published private(set) var runningApplications: [SourceAppInfo] = []

    private let store: HistoryStore
    private let environment: AppEnvironment
    private var messageTask: Task<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
        self.settings = environment.settings
        self.store = environment.store
        self.notes = environment.notesModel
    }

    // MARK: - Pasting

    var needsPastePermission: Bool { settings.settings.pastesDirectly && !canPaste }

    func setPastesDirectly(_ pastes: Bool) {
        settings.update { $0.pastesDirectly = pastes }
        if pastes, !PasteSender().isAllowed() { askForPastePermission() }
        watchPastePermission()
    }

    func askForPastePermission() {
        PasteSender.requestPermission()
        watchPastePermission()
    }

    /// macOS does not say when the user has decided, so it is looked up for a while.
    private func watchPastePermission() {
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            for _ in 0..<180 {
                guard let self, !Task.isCancelled else { return }
                let allowed = PasteSender().isAllowed()
                if self.canPaste != allowed { self.canPaste = allowed }
                if allowed || !self.settings.settings.pastesDirectly { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Diagnostics

    struct DiagnosticFact: Identifiable, Equatable {
        let name: String
        let value: String
        var id: String { name }
    }

    func loadDiagnostics() async {
        let info = Bundle.main.infoDictionary
        let database = try? await store.diagnostics()
        let statistics = try? await store.statistics()
        func bytes(_ count: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file) }
        #if arch(arm64)
        let processor = "Apple Silicon"
        #else
        let processor = "Intel"
        #endif
        var facts = [
            DiagnosticFact(name: "Kopi", value: "\(info?["CFBundleShortVersionString"] as? String ?? "development") (\(info?["CFBundleVersion"] as? String ?? "–"))"),
            DiagnosticFact(name: "macOS", value: ProcessInfo.processInfo.operatingSystemVersionString),
            DiagnosticFact(name: "Processor", value: processor),
            DiagnosticFact(name: "Saving copies", value: environment.captureStatus.state.displayName),
            DiagnosticFact(name: "Excluded apps", value: "\(settings.settings.excludedApplications.count)"),
            DiagnosticFact(name: "Rules", value: "\(settings.settings.ignoredTexts.count)\(settings.settings.skipsCardNumbers ? ", card numbers left out" : "")"),
            DiagnosticFact(name: "Direct pasting", value: settings.settings.pastesDirectly ? (PasteSender().isAllowed() ? "On" : "On, not allowed by macOS") : "Off"),
            DiagnosticFact(name: "Apple Notes", value: notes.state.isConnected ? "Connected, \(notes.notes.count) notes" : "Not connected")
        ]
        if let statistics {
            facts += [
                DiagnosticFact(name: "Cards", value: "\(statistics.itemCount), \(statistics.pinnedCount) pinned, \(statistics.collectedCount) collected"),
                DiagnosticFact(name: "Recently deleted", value: "\(statistics.deletedCount)"),
                DiagnosticFact(name: "Stored", value: "\(bytes(statistics.storedByteCount)), \(statistics.assetCount) files"),
                DiagnosticFact(name: "History kept", value: statistics.retention.displayName)
            ]
        }
        if let database {
            facts.append(DiagnosticFact(name: "Database", value: database.isWriteAheadLogging && database.isFullySynchronous && database.foreignKeysEnabled ? "OK" : "Unexpected settings"))
        }
        diagnostics = facts
    }

    func copyDiagnostics() async {
        await loadDiagnostics()
        let report = diagnostics.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
        do {
            _ = try await environment.service.copyPlainTextToPasteboard(report)
            show("Report copied")
        } catch {
            show(userFacingDescription(error))
        }
    }

    func showRadial() { environment.showRadial?() }

    // MARK: - Loading

    func load() async {
        retention = (try? await store.retention()) ?? .default
        statistics = try? await store.statistics()
        launchAtLoginStatus = LaunchAtLogin.status
        // The login item can also be switched off in System Settings.
        if LaunchAtLogin.isSupported, settings.settings.launchAtLogin != launchAtLoginStatus.isOn {
            settings.update { $0.launchAtLogin = launchAtLoginStatus.isOn }
        }
        runningApplications = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { application in
                guard let bundleIdentifier = application.bundleIdentifier else { return nil }
                return SourceAppInfo(bundleIdentifier: bundleIdentifier, name: application.localizedName)
            }
            .sorted { ($0.displayName ?? "") < ($1.displayName ?? "") }
    }

    // MARK: - History

    /// Asks first when cards would be gone the moment the setting changes. A click on the wrong word
    /// must not cost anybody months of copies.
    func requestRetention(_ retention: HistoryRetention) async {
        guard self.retention != retention else { return }
        let count = (try? await store.cardCount(expiredUnder: retention)) ?? 0
        guard count > 0 else { return await setRetention(retention) }
        let age = retention.isSessionScoped ? "from before Kopi was last opened" : "older than \(retention.displayName)"
        pendingRule = PendingRule(title: "Remove \(count.formatted()) card\(count == 1 ? "" : "s") now?",
                                  message: "\(count == 1 ? "It is" : "They are") \(age). Pinned and collected cards stay. This cannot be undone.") { [weak self] in
            await self?.setRetention(retention)
        }
    }

    func requestStorageLimit(_ limit: StorageLimit) async {
        guard settings.settings.storageLimit != limit else { return }
        guard let byteCount = limit.byteCount, (try? await store.exceedsStorageLimit(byteCount)) == true else { return setStorageLimit(limit) }
        pendingRule = PendingRule(title: "Remove the oldest cards now?",
                                  message: "Your history takes more than \(limit.displayName). Pinned and collected cards stay. This cannot be undone.") { [weak self] in
            self?.setStorageLimit(limit)
        }
    }

    func setRetention(_ retention: HistoryRetention) async {
        guard self.retention != retention else { return }
        do {
            _ = try await store.setRetention(retention)
            self.retention = retention
            statistics = try? await store.statistics()
            await environment.panelModel.reloadAll()
            show("Retention set to \(retention.displayName)")
        } catch {
            show(userFacingDescription(error))
        }
    }

    func clearHistory() async {
        isClearingHistory = true
        do {
            let report = try await store.clearHistory()
            statistics = try? await store.statistics()
            await environment.panelModel.historyWasCleared()
            show("Removed \(report.removedItemCount) card\(report.removedItemCount == 1 ? "" : "s"). Pinned and collected cards were kept.")
        } catch {
            show(userFacingDescription(error))
        }
        isClearingHistory = false
    }

    // MARK: - Backup

    private static let backupType = UTType("com.kopi.backup") ?? UTType(filenameExtension: HistoryStore.backupFileExtension, conformingTo: .package)

    func chooseBackupDestination() {
        let panel = NSSavePanel()
        panel.message = "The backup is not encrypted. Keep it where only you can open it."
        panel.nameFieldStringValue = "Kopi " + Date().formatted(.iso8601.year().month().day())
        panel.allowedContentTypes = [Self.backupType].compactMap { $0 }
        let onlyCollection = NSButton(checkboxWithTitle: "Only the collection", target: nil, action: nil)
        onlyCollection.sizeToFit()
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: onlyCollection.frame.width + 40, height: onlyCollection.frame.height + 20))
        onlyCollection.setFrameOrigin(NSPoint(x: 20, y: 10))
        accessory.addSubview(onlyCollection)
        panel.accessoryView = accessory
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                let isLimited = onlyCollection.state == .on
                Task { await self?.writeBackup(to: url, onlyCollection: isLimited) }
            }
        }
    }

    func chooseBackupToRestore() {
        let panel = NSOpenPanel()
        panel.message = "Choose a backup. Its cards are added to those you have now."
        panel.prompt = "Restore"
        // Finder takes a backup for a folder where Kopi was never installed.
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                Task { await self?.restoreBackup(from: url) }
            }
        }
    }

    func writeBackup(to url: URL, onlyCollection: Bool) async {
        guard !isBackingUp else { return }
        isBackingUp = true
        defer { isBackingUp = false }
        do {
            let report = try await store.writeBackup(to: url, onlyCollection: onlyCollection)
            show("Backed up \(Self.cards(report.cards)).\(Self.missing(report))")
        } catch {
            show(userFacingDescription(error))
        }
    }

    func restoreBackup(from url: URL) async {
        guard !isBackingUp else { return }
        isBackingUp = true
        defer { isBackingUp = false }
        do {
            let report = try await store.restoreBackup(from: url)
            environment.panelModel.historyDidChange()
            await environment.panelModel.reloadFolders()
            statistics = try? await store.statistics()
            if report.cards == 0, report.alreadyThere > 0 {
                show("You have everything in this backup already.\(Self.missing(report))")
            } else {
                let known = report.alreadyThere == 0 ? "" : " You had \(report.alreadyThere.formatted()) already."
                var limit = ""
                // Said right away. The oldest cards make way at the next round of upkeep, which are those.
                if let byteCount = settings.settings.storageLimit.byteCount, (try? await store.exceedsStorageLimit(byteCount)) == true {
                    limit = " They do not all fit your storage limit, and the oldest go first."
                }
                show("Restored \(Self.cards(report.cards)).\(known)\(Self.missing(report))\(limit)")
            }
        } catch {
            show(userFacingDescription(error))
        }
    }

    private static func cards(_ count: Int) -> String { "\(count.formatted()) card\(count == 1 ? "" : "s")" }

    private static func missing(_ report: HistoryBackupReport) -> String {
        report.missingFiles == 0 ? "" : " \(report.missingFiles.formatted()) file\(report.missingFiles == 1 ? "" : "s") could not be read."
    }

    // MARK: - Versions

    /// The page with all versions. Kopi does not look for new ones itself, since it never connects to
    /// the internet.
    func openReleases() {
        guard let url = URL(string: "https://github.com/Free-Apps-4-You/kopi/releases/latest") else { return }
        NSWorkspace.shared.open(url)
    }

    var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development" }

    // MARK: - Capture

    func setCapturesClipboardOnLaunch(_ enabled: Bool) {
        settings.update { $0.capturesClipboardOnLaunch = enabled }
    }

    func pauseCapture(minutes: Int) {
        settings.update { $0.pauseCapture(for: TimeInterval(minutes * 60)) }
    }

    func setSearchesImageText(_ searches: Bool) {
        settings.update { $0.searchesImageText = searches }
        // Whoever switches it off does not want the text kept either.
        guard !searches else { return }
        Task { try? await store.removeRecognizedText() }
    }

    func setStorageLimit(_ limit: StorageLimit) {
        settings.update { $0.storageLimit = limit }
        applyStorageRules()
    }

    func setDeletedCardRetention(_ retention: DeletedCardRetention) {
        settings.update { $0.deletedCardRetention = retention }
        applyStorageRules()
    }

    /// A new rule holds at once, not at the next round of upkeep.
    private func applyStorageRules() {
        let updated = settings.settings
        Task {
            await environment.maintenance.setRules(storageLimit: updated.storageLimit, deletedCardRetention: updated.deletedCardRetention)
            if await environment.maintenance.applyRules() { await environment.panelModel.reloadAll() }
            statistics = try? await store.statistics()
        }
    }

    func setSkipsConfidentialCopies(_ skips: Bool) {
        settings.update { $0.skipsConfidentialCopies = skips }
    }

    func setExcludedApplications(_ identifiers: [String]) {
        settings.update { $0.excludedApplications = identifiers.sorted() }
    }

    func addExcludedApplication(_ identifier: String) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var identifiers = settings.settings.excludedApplications
        guard !identifiers.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            newExcludedApplication = ""
            show("\(trimmed) is excluded already")
            return
        }
        identifiers.append(trimmed)
        setExcludedApplications(identifiers)
        newExcludedApplication = ""
        show("Kopi no longer captures from \(trimmed)")
    }

    // MARK: - Rules

    func setSkipsCardNumbers(_ skips: Bool) { settings.update { $0.skipsCardNumbers = skips } }

    func addIgnoredText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard CaptureRules.isValid(trimmed) else {
            show("This expression is not complete. Leave the slashes out to look for the text itself")
            return
        }
        newIgnoredText = ""
        guard !settings.settings.ignoredTexts.contains(trimmed) else { return }
        settings.update { $0.ignoredTexts.append(trimmed) }
        show("Copies with this are no longer saved. Cards you have already stay")
    }

    func removeIgnoredText(_ text: String) { settings.update { $0.ignoredTexts.removeAll { $0 == text } } }

    func removeExcludedApplication(_ identifier: String) {
        setExcludedApplications(settings.settings.excludedApplications.filter { $0 != identifier })
    }

    // MARK: - Shortcuts

    /// The shortcuts that work in every application.
    enum ShortcutSlot: CaseIterable, Sendable {
        case open, pasteQueue, plainPaste

        var title: String {
            switch self {
            case .open: "Open Kopi"
            case .pasteQueue: "Paste the next card of the paste queue"
            case .plainPaste: "Paste without formatting"
            }
        }

        var key: WritableKeyPath<KopiSettings, HotkeyDefinition> & Sendable {
            switch self {
            case .open: \.hotkey
            case .pasteQueue: \.pasteQueueHotkey
            case .plainPaste: \.plainPasteHotkey
            }
        }
    }

    func setHotkey(_ hotkey: HotkeyDefinition, for slot: ShortcutSlot) {
        guard hotkey.isValid, !hotkey.isReserved else {
            let isTyping = hotkey.modifiers.isEmpty || hotkey.modifiers == .shift
            show(isTyping ? "\(hotkey.displayString) is needed for typing. Add ⌘, ⌥ or ⌃" : "\(hotkey.displayString) belongs to the application in front. Add ⌥ or ⌃")
            return
        }
        // macOS hands a shortcut to one of them only, and nobody could tell to which.
        var others = ShortcutSlot.allCases.filter { $0 != slot }.map { (settings.settings[keyPath: $0.key], $0.title) }
        if settings.settings.radialEnabled { others.append((settings.settings.radialTrigger.hotkey, "Radial clipboard")) }
        if let other = others.first(where: { $0.0.keyCode == hotkey.keyCode && $0.0.modifiers == hotkey.modifiers }) {
            show("\(hotkey.displayString) is the shortcut for “\(other.1)” already")
            return
        }
        settings.update { $0[keyPath: slot.key] = hotkey }
        show("\(slot.title): \(hotkey.displayString)")
    }

    func setHotkeyEnabled(_ enabled: Bool) {
        settings.update { $0.isHotkeyEnabled = enabled }
    }

    func setPlainPasteEnabled(_ enabled: Bool) {
        settings.update { $0.isPlainPasteEnabled = enabled }
        if enabled, !PasteSender().isAllowed() { show("Kopi takes the formatting off. macOS does not let it paste yet, so press ⌘V afterwards") }
    }

    func setRecording(_ slot: ShortcutSlot?) { recording = slot }

    func setHoverReveal(_ reveal: HoverReveal) {
        settings.update { $0.hoverReveal = reveal }
    }

    func setDismissesOnOutsideClick(_ dismisses: Bool) {
        settings.update { $0.dismissesOnOutsideClick = dismisses }
    }

    func setAppearance(_ appearance: AppearancePreference) {
        settings.update { $0.appearance = appearance }
    }

    // MARK: - Launch at login

    func setLaunchAtLogin(_ enabled: Bool) {
        let status = LaunchAtLogin.setEnabled(enabled)
        launchAtLoginStatus = status
        settings.update { $0.launchAtLogin = enabled && status.isOn }
        if case .unsupported(let reason) = status {
            show("Launch at login is unavailable: \(reason)")
        } else {
            show(enabled ? "Kopi will open at login" : "Kopi will not open at login")
        }
    }

    // MARK: - Presentation and capture

    func setAnimationSpeed(_ speed: AnimationSpeed) {
        settings.update { $0.animationSpeed = speed }
    }

    func setCompactCards(_ compact: Bool) {
        settings.update { $0.usesCompactCards = compact }
    }

    func setDepthEffects(_ enabled: Bool) {
        settings.update { $0.usesDepthEffects = enabled }
    }

    func setCapturePaused(_ paused: Bool) {
        settings.update { paused ? $0.pauseCapture() : $0.resumeCapture() }
    }

    // MARK: - Messages

    func resetSettings() {
        settings.reset()
        // The login item is registered with macOS, not stored with the settings.
        if LaunchAtLogin.status.isOn { launchAtLoginStatus = LaunchAtLogin.setEnabled(false) }
        isConfirmingReset = false
        show("Settings reset")
    }

    private func show(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}
