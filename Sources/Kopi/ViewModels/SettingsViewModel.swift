import AppKit
import Combine
import Foundation
import KopiCore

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
    @Published private(set) var message: String?
    @Published private(set) var isRecordingShortcut = false
    @Published private(set) var isRecordingQueueShortcut = false
    @Published private(set) var diagnostics: [DiagnosticFact] = []
    /// Whether macOS lets Kopi paste, which can change while this window is open.
    @Published private(set) var canPaste = PasteSender().isAllowed()
    private var permissionTask: Task<Void, Never>?
    @Published var newExcludedApplication: String = ""
    /// Drives the Clear History confirmation dialog.
    @Published var isConfirmingClear = false
    @Published var isConfirmingReset = false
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
            await environment.panelModel.reloadAll()
            show("Removed \(report.removedItemCount) card\(report.removedItemCount == 1 ? "" : "s"). Pinned and collected cards were kept.")
        } catch {
            show(userFacingDescription(error))
        }
        isClearingHistory = false
    }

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

    func removeExcludedApplication(_ identifier: String) {
        setExcludedApplications(settings.settings.excludedApplications.filter { $0 != identifier })
    }

    // MARK: - Shortcut

    func setHotkey(_ hotkey: HotkeyDefinition) {
        settings.update { $0.hotkey = hotkey }
        show("Shortcut set to \(hotkey.displayString)")
    }

    func setHotkeyEnabled(_ enabled: Bool) {
        settings.update { $0.isHotkeyEnabled = enabled }
    }

    func setRecordingShortcut(_ recording: Bool) {
        isRecordingShortcut = recording
    }

    func setPasteQueueHotkey(_ hotkey: HotkeyDefinition) {
        settings.update { $0.pasteQueueHotkey = hotkey }
        show("Paste queue shortcut set to \(hotkey.displayString)")
    }

    func setRecordingQueueShortcut(_ recording: Bool) { isRecordingQueueShortcut = recording }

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
