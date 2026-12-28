import SwiftUI
import KopiCore

/// Task-based preferences with a stable navigation bar and a shared footer.
struct SettingsView: View {
    @ObservedObject var model: SettingsViewModel
    @ObservedObject private var settings: KopiSettingsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var selectedTab: PanelState<SettingsTab>
    @FocusState private var focusedField: Field?
    private var tab: SettingsTab { selectedTab.value }

    private enum Field: Hashable { case bundleID, ignoredText }

    enum SettingsTab: String, CaseIterable, Identifiable {
        case opening = "Opening", history = "History", privacy = "Privacy", notes = "Notes", shortcuts = "Shortcuts", about = "About"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .opening: "macwindow"
            case .history: "clock.arrow.circlepath"
            case .privacy: "hand.raised"
            case .notes: "apple.logo"
            case .shortcuts: "keyboard"
            case .about: "stethoscope"
            }
        }
    }

    init(model: SettingsViewModel, tab: SettingsTab = .opening) {
        self.model = model
        _selectedTab = StateObject(wrappedValue: PanelState(tab))
        self.settings = model.settings
    }

    var body: some View {
        VStack(spacing: 0) {
            navigation
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch tab {
                    case .opening: openingSection; pastingSection; radialSection; appearanceSection
                    case .history: historySection
                    case .privacy: privacySection; captureSection; rulesSection
                    case .notes: NotesSettingsSection(notes: model.notes)
                    case .shortcuts: shortcutSection; shortcutReference
                    case .about: DiagnosticsSection(model: model)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(tab)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: tab)
            Divider()
            footer
        }
        .frame(minWidth: 560, minHeight: 460)
        .background(KopiTheme.surface)
        .tint(KopiTheme.accent)
        .confirmationDialog("Clear clipboard history?", isPresented: $model.isConfirmingClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { Task { await model.clearHistory() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unpinned cards, their files and everything in Recently Deleted are removed for good. Pinned and collected cards are kept.")
        }
        .alert(model.pendingRule?.title ?? "", isPresented: Binding(get: { model.pendingRule != nil }, set: { if !$0 { model.pendingRule = nil } }), presenting: model.pendingRule) { rule in
            Button("Remove", role: .destructive) { Task { await rule.apply() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
        .alert("Reset settings?", isPresented: $model.isConfirmingReset) {
            Button("Reset Settings", role: .destructive) { model.resetSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This restores Kopi preferences to their defaults. Clipboard cards, pins, collected items, passwords, and Apple Notes are kept.")
        }
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            ForEach(SettingsTab.allCases) { destination in
                Button {
                    model.setRecording(nil)
                    selectedTab.value = destination
                } label: {
                    VStack(spacing: 7) {
                        Image(systemName: destination.symbol).font(.system(size: 19, weight: .medium)).frame(height: 22)
                        Text(destination.rawValue).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(tab == destination ? KopiTheme.accent : .secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(tab == destination ? KopiTheme.accentWash : .clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(tab == destination ? KopiTheme.accent.opacity(0.24) : .clear, lineWidth: 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(KopiPressStyle())
                .accessibilityAddTraits(tab == destination ? [.isSelected] : [])
                .kopiTooltip(destination.rawValue + " settings")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(KopiTheme.controlSurface)
    }

    private var radialSection: some View {
        SectionBox("Radial clipboard") {
            Toggle("Enable radial clipboard", isOn: binding(\.radialEnabled))
            Group {
                Picker("Hold shortcut", selection: binding(\.radialTrigger)) {
                    ForEach(RadialTrigger.allCases) { Text($0.title).tag($0) }
                }
                detail("Hold it, move toward a card and let go. Tap it to keep the wheel open.")
                row("Size") {
                    KopiSegments(options: RadialSize.allCases, selection: settings.settings.radialOptions.size, title: \.displayName) { size in
                        settings.update { $0.radialOptions.size = size }
                    }
                }
                row("Cards on the wheel") {
                    KopiSegments(options: RadialOptions.segmentCounts, selection: settings.settings.radialOptions.segmentCount, title: { "\($0)" }) { count in
                        settings.update { $0.radialOptions.segmentCount = count }
                    }
                }
                Advanced {
                    slider("Move before selecting", value: \.radialOptions.activationDistance, in: RadialOptions.activationRange, step: 2)
                    slider("Cancel zone in the center", value: \.radialOptions.cancelRadius, in: RadialOptions.cancelRange, step: 4)
                    detail("P shows pinned cards, C the collection, R recent ones. Use ← → or scroll for older cards, 1–8 to select and Return to confirm.")
                }
                Button("Try It") { model.showRadial() }.buttonStyle(KopiActionButtonStyle())
            }.disabled(!settings.settings.radialEnabled)
        }
    }

    private var openingSection: some View {
        SectionBox("Opening & closing") {
            Toggle("Open from the notch or top-center edge", isOn: Binding(
                get: { settings.settings.hoverReveal.isEnabled },
                set: { model.setHoverReveal(HoverReveal(isEnabled: $0, delay: settings.settings.hoverReveal.delay)) }
            ))
            HStack(spacing: 12) {
                Text("Wait before opening").frame(width: 150, alignment: .leading)
                Slider(value: Binding(
                    get: { settings.settings.hoverReveal.delay },
                    set: { model.setHoverReveal(HoverReveal(isEnabled: settings.settings.hoverReveal.isEnabled, delay: $0)) }
                ), in: HoverReveal.delayRange)
                .accessibilityLabel("Wait before opening")
                Text(String(format: "%.2f s", settings.settings.hoverReveal.delay))
                    .monospacedDigit().foregroundStyle(KopiTheme.secondaryText).frame(width: 52, alignment: .trailing)
            }
            .disabled(!settings.settings.hoverReveal.isEnabled)
            Toggle("Close when clicking outside the panel", isOn: Binding(
                get: { settings.settings.dismissesOnOutsideClick }, set: { model.setDismissesOnOutsideClick($0) }
            ))
        }
    }

    private var pastingSection: some View {
        SectionBox("Choosing a card") {
            Toggle("Paste it into the app in front", isOn: Binding(
                get: { settings.settings.pastesDirectly }, set: { model.setPastesDirectly($0) }
            ))
            detail("Return, a click, ⌘1–9 and the radial wheel then paste right away. Otherwise, and always with ⌘C, Kopi copies the card and closes, ready for ⌘V.")
            if settings.settings.pastesDirectly || model.needsPastePermission {
                HStack(spacing: 8) {
                    Image(systemName: model.canPaste ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.canPaste ? KopiTheme.accent : Color.orange)
                    Text(model.canPaste ? "macOS allows Kopi to paste." : "macOS has to allow this under Privacy & Security → Accessibility. Until then cards are copied.")
                        .foregroundStyle(KopiTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !model.canPaste { Button("Open System Settings") { model.askForPastePermission() }.buttonStyle(KopiActionButtonStyle()) }
                }
            }
        }
    }

    private var appearanceSection: some View {
        SectionBox("Appearance") {
            row("Appearance") {
                KopiSegments(options: AppearancePreference.allCases, selection: settings.settings.appearance, title: \.displayName) { model.setAppearance($0) }
            }
            Toggle("Compact cards", isOn: Binding(
                get: { settings.settings.usesCompactCards }, set: { model.setCompactCards($0) }
            ))
            Advanced {
                row("Animation speed") {
                    KopiSegments(options: AnimationSpeed.allCases, selection: settings.settings.animationSpeed, title: \.displayName) { model.setAnimationSpeed($0) }
                }
                Toggle("3D effects", isOn: Binding(
                    get: { settings.settings.usesDepthEffects }, set: { model.setDepthEffects($0) }
                ))
                .disabled(reduceMotion)
                if reduceMotion { detail("Off because Reduce Motion is on in macOS.") }
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let statistics = model.statistics {
                HStack(spacing: 12) {
                    statistic("Cards", value: "\(statistics.itemCount)", symbol: "square.stack")
                    statistic("Pinned", value: "\(statistics.pinnedCount)", symbol: "pin.fill")
                    statistic("Stored", value: ByteCountFormatter.string(fromByteCount: Int64(statistics.storedByteCount), countStyle: .file), symbol: "internaldrive")
                }
            }
            SectionBox("Keep") {
                Text("History").fontWeight(.medium)
                KopiSegments(options: HistoryRetention.allCases, selection: model.retention, title: \.displayName) { value in Task { await model.requestRetention(value) } }
                detail("Pinned and collected cards always stay.")
                Text("Deleted cards").fontWeight(.medium).padding(.top, 4)
                KopiSegments(options: DeletedCardRetention.allCases, selection: settings.settings.deletedCardRetention, title: \.displayName) { model.setDeletedCardRetention($0) }
                detail("Bring them back with the trash button in Kopi.")
                Advanced {
                    Text("Storage limit").fontWeight(.medium)
                    KopiSegments(options: StorageLimit.allCases, selection: settings.settings.storageLimit, title: \.displayName) { value in Task { await model.requestStorageLimit(value) } }
                    detail("The oldest cards make way first. Pinned and collected cards stay and do not count.")
                }
            }
            SectionBox("Saving copies") {
                Toggle("Pause saving copies", isOn: Binding(
                    get: { settings.settings.isCapturePaused }, set: { model.setCapturePaused($0) }
                ))
                if settings.settings.isCapturePaused {
                    detail(settings.settings.capturePausedUntil.map { "Saving resumes at \($0.formatted(date: .omitted, time: .shortened))." }
                           ?? "Nothing you copy is saved until you resume.")
                } else {
                    HStack(spacing: 8) {
                        Text("Pause for").foregroundStyle(KopiTheme.secondaryText)
                        ForEach([5, 15, 60], id: \.self) { minutes in
                            Button(minutes == 60 ? "1 hour" : "\(minutes) min") { model.pauseCapture(minutes: minutes) }.buttonStyle(KopiActionButtonStyle())
                        }
                    }
                }
                Toggle("Search the text in images", isOn: Binding(
                    get: { settings.settings.searchesImageText }, set: { model.setSearchesImageText($0) }
                ))
                detail("Kopi reads copied images on this Mac, so you can find a screenshot by what it says.")
            }
            SectionBox("Backup") {
                HStack {
                    detail("Cards, folders and pictures in one file. Restoring only adds the cards you do not have. Passwords stay out of it.")
                    Spacer()
                    if model.isBackingUp { ProgressView().controlSize(.small) }
                    Button("Back Up…") { model.chooseBackupDestination() }.buttonStyle(KopiActionButtonStyle())
                    Button("Restore…") { model.chooseBackupToRestore() }.buttonStyle(KopiActionButtonStyle())
                }
                .disabled(model.isBackingUp)
            }
            SectionBox("Clear history") {
                HStack {
                    detail("Removes every card that is not pinned or collected, and all deleted ones, for good.")
                    Spacer()
                    if model.isClearingHistory { ProgressView().controlSize(.small) }
                    Button("Clear…") { model.isConfirmingClear = true }.disabled(model.isClearingHistory)
                        .buttonStyle(KopiActionButtonStyle())
                }
            }
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<KopiSettings, Value>) -> Binding<Value> {
        Binding(get: { settings.settings[keyPath: key] }, set: { value in settings.update { $0[keyPath: key] = value } })
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 150, alignment: .leading)
            content()
        }
    }

    private func slider(_ title: String, value: WritableKeyPath<KopiSettings, Double>, in range: ClosedRange<Double>, step: Double) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 150, alignment: .leading)
            Slider(value: Binding(get: { settings.settings[keyPath: value] },
                                  set: { new in settings.update { $0[keyPath: value] = (new / step).rounded() * step } }), in: range)
                .accessibilityLabel(title)
            Text("\(Int(settings.settings[keyPath: value])) pt")
                .monospacedDigit().foregroundStyle(KopiTheme.secondaryText).frame(width: 52, alignment: .trailing)
        }
    }

    private func statistic(_ title: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            // Symbols differ in height, and so would the boxes.
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(height: 18)
                .foregroundStyle(KopiTheme.accent).kopiTooltip(title)
            Text(value).font(.system(size: 25, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(KopiTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 1))
    }

    private var privacySection: some View {
        SectionBox("Your data stays on this Mac") {
            Toggle("Skip passwords and temporary copies", isOn: Binding(
                get: { settings.settings.skipsConfidentialCopies },
                set: { model.setSkipsConfidentialCopies($0) }
            ))
            detail("Password managers mark what they copy as confidential. Kopi leaves such copies alone, also when you paste into the collection.")
            Divider()
            Toggle("Import the current clipboard when Kopi starts", isOn: Binding(
                get: { settings.settings.capturesClipboardOnLaunch },
                set: { model.setCapturesClipboardOnLaunch($0) }
            ))
            detail("Kopi cannot tell which app such a copy came from, so excluded apps are not recognised.")
            Divider()
            Label("Clipboard history is stored locally", systemImage: "internaldrive").kopiTooltip("Stored on this Mac")
            Label("Passwords are encrypted and require macOS authentication to view", systemImage: "lock.shield").kopiTooltip("Encrypted password vault")
            Label("Text in images is read on this Mac and never sent anywhere", systemImage: "text.viewfinder").kopiTooltip("On-device text recognition")
        }
    }

    private var captureSection: some View {
        SectionBox("Never save copies from") {
            if settings.settings.excludedApplications.isEmpty {
                detail("No applications excluded.")
            } else {
                ForEach(settings.settings.excludedApplications, id: \.self) { identifier in
                    HStack(spacing: 8) {
                        Text(identifier).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                        Spacer()
                        Button { model.removeExcludedApplication(identifier) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(KopiIconButtonStyle()).accessibilityLabel("Stop excluding \(identifier)").kopiTooltip("Stop excluding \(identifier)")
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("Application bundle ID", text: $model.newExcludedApplication)
                    .textFieldStyle(.plain)
                    .focused($focusedField, equals: .bundleID)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .kopiInputSurface(isFocused: focusedField == .bundleID)
                Button("Add") { model.addExcludedApplication(model.newExcludedApplication) }
                    .buttonStyle(KopiActionButtonStyle())
                    .disabled(model.newExcludedApplication.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Menu("Choose Running App") {
                    ForEach(model.runningApplications, id: \.bundleIdentifier) { application in
                        Button(application.displayName ?? "Unknown") {
                            if let identifier = application.bundleIdentifier { model.addExcludedApplication(identifier) }
                        }
                    }
                }.frame(width: 165)
            }
            detail("Copies from excluded applications never enter clipboard history.")
        }
    }

    /// Copies left out because of what they contain.
    private var rulesSection: some View {
        SectionBox("Never save copies that contain") {
            Toggle("Numbers of payment cards", isOn: Binding(
                get: { settings.settings.skipsCardNumbers }, set: { model.setSkipsCardNumbers($0) }
            ))
            ForEach(settings.settings.ignoredTexts, id: \.self) { text in
                HStack(spacing: 8) {
                    Text(text).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { model.removeIgnoredText(text) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(KopiIconButtonStyle()).accessibilityLabel("Remove \(text)").kopiTooltip("Remove this rule")
                }
            }
            HStack(spacing: 8) {
                TextField("Word, or /expression/", text: $model.newIgnoredText)
                    .textFieldStyle(.plain)
                    .focused($focusedField, equals: .ignoredText)
                    .onSubmit { model.addIgnoredText(model.newIgnoredText) }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .kopiInputSurface(isFocused: focusedField == .ignoredText)
                Button("Add") { model.addIgnoredText(model.newIgnoredText) }
                    .buttonStyle(KopiActionButtonStyle())
                    .disabled(model.newIgnoredText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            detail("Words are found in any case, and /sk-[a-z0-9]{20}/ is a regular expression. What you add to the collection yourself is always kept.")
        }
    }

    private var shortcutSection: some View {
        SectionBox("In every app") {
            shortcutRow(.open, isOn: Binding(get: { settings.settings.isHotkeyEnabled }, set: { model.setHotkeyEnabled($0) }))
            shortcutRow(.plainPaste, isOn: Binding(get: { settings.settings.isPlainPasteEnabled }, set: { model.setPlainPasteEnabled($0) }))
            shortcutRow(.pasteQueue, isOn: nil)
            detail("Click a shortcut to record a new one. The one for the paste queue is only taken while cards are waiting: line them up with ⌘L, or choose Collect Copies in the menu bar.")
        }
    }

    private func shortcutRow(_ slot: SettingsViewModel.ShortcutSlot, isOn: Binding<Bool>?) -> some View {
        HStack(spacing: 14) {
            ShortcutRecorderView(hotkey: settings.settings[keyPath: slot.key], title: slot.title,
                isRecording: Binding(get: { model.recording == slot }, set: { model.setRecording($0 ? slot : (model.recording == slot ? nil : model.recording)) }),
                onChange: { model.setHotkey($0, for: slot) })
                .frame(width: 130, height: 28)
                .opacity(isOn?.wrappedValue == false ? 0.55 : 1)
            Text(slot.title)
            Spacer(minLength: 8)
            if let isOn { Toggle(slot.title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small) }
        }
    }

    private var shortcutReference: some View {
        SectionBox("In Kopi") {
            shortcut("Switch between the tabs", "⌃⇥")
            shortcut("Search", "⌘F")
            shortcut("Select a card", "← → ↑ ↓")
            shortcut("First and last card", "⌘↑ ⌘↓")
            shortcut("Select several", "⇧ with arrows, ⌘-click, ⌘A")
            shortcut(settings.settings.pastesDirectly ? "Paste selected card" : "Copy selected card", settings.settings.pastesDirectly ? "↩" : "↩ or ⌘C")
            shortcut("Copy without formatting", "⇧⌘C")
            shortcut("Preview selected card", "Space")
            shortcut("Edit selected card", "⌘E")
            shortcut("Pin selected clipboard card", "⌘P")
            shortcut("Copy a numbered card", "⌘1–9")
            shortcut("Open selected link or file", "⌘O")
            shortcut("Add to the paste queue", "⌘L")
            shortcut("Delete selected card", "⌘⌫")
            shortcut("Undo a deletion", "⌘Z")
            shortcut("Close preview or panel", "Esc")
            Divider()
            detail("Narrow a search with \(SearchSyntax.examples.joined(separator: ", ")).")
        }
    }

    private func shortcut(_ title: String, _ keys: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(keys).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(KopiTheme.insetSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 1))
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = model.message { Text(message).font(.system(size: 11)).foregroundStyle(KopiTheme.accent) }
            HStack {
                Toggle("Open at login", isOn: Binding(get: { settings.settings.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .kopiTooltip(model.launchAtLoginStatus.displayName)
                Spacer()
                Text("Kopi").fontWeight(.semibold).foregroundStyle(.secondary)
                Button("Reset Settings…") { model.isConfirmingReset = true }
                    .buttonStyle(KopiActionButtonStyle())
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(KopiTheme.controlSurface)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(KopiTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}

/// Preferences few people change, folded away.
private struct Advanced<Content: View>: View {
    @ViewBuilder let content: Content
    @StateObject private var isOpen = PanelState(false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { isOpen.set(!isOpen.value, animation: reduceMotion ? nil : KopiMotion.indicator) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isOpen.value ? 90 : 0))
                    Text("Advanced").fontWeight(.medium)
                }
                .foregroundStyle(KopiTheme.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(KopiPressStyle())
            .accessibilityLabel(isOpen.value ? "Hide advanced options" : "Show advanced options")
            if isOpen.value { content }
        }
    }
}

/// Facts about this installation, for a bug report. Nothing in it says what was copied.
private struct DiagnosticsSection: View {
    @ObservedObject var model: SettingsViewModel

    var body: some View {
        SectionBox("Kopi \(model.version)") {
            HStack {
                Text("Kopi never connects to the internet, so it cannot tell you about new versions. The page opens in your browser.")
                    .foregroundStyle(KopiTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("See New Versions") { model.openReleases() }.buttonStyle(KopiActionButtonStyle())
            }
        }
        SectionBox("Diagnostics") {
            ForEach(model.diagnostics) { fact in
                HStack(alignment: .firstTextBaseline) {
                    Text(fact.name).foregroundStyle(KopiTheme.secondaryText)
                    Spacer(minLength: 12)
                    Text(fact.value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
                }
            }
            HStack {
                Text("Never includes anything you copied, nor the names of apps, files or notes.")
                    .foregroundStyle(KopiTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Copy Report") { Task { await model.copyDiagnostics() } }.buttonStyle(KopiActionButtonStyle())
            }
        }
        .task { await model.loadDiagnostics() }
    }
}

private struct SectionBox<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.bottom, 3)
            content
        }
        .font(.system(size: 12))
        .toggleStyle(.checkbox)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KopiTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 1))
    }
}

private struct NotesSettingsSection: View {
    @ObservedObject var notes: NotesTabViewModel

    var body: some View {
        SectionBox("Apple Notes") {
            HStack(spacing: 10) {
                Toggle(notes.state.isConnected ? "Connected to Apple Notes" : "Connect Apple Notes", isOn: Binding(
                    get: { notes.state.isConnected },
                    set: { connected in Task { await notes.setConnected(connected) } }
                ))
                .disabled(notes.isChangingConnection)
                .kopiTooltip(notes.state.isConnected ? "Uncheck to disconnect Apple Notes" : "Connect Apple Notes")
                Spacer()
                if notes.isChangingConnection { ProgressView().controlSize(.small) }
            }
            Text(notes.state.isConnected
                 ? "Uncheck to disconnect. Kopi stops syncing and removes its cached note cards. Your notes stay in Apple Notes."
                 : "Read-only: browse, search, and copy notes after connecting. macOS calls this Automation access; Kopi cannot create, edit, or delete notes.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let message = notes.state.unavailableMessage ?? notes.state.errorMessage {
                Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if notes.state == .permissionDenied {
                Text(NotesClientError.permissionDenied.userMessage).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if notes.state.isConnected {
                Divider()
                Label("Changes in Apple Notes appear automatically while the Notes tab is open", systemImage: "arrow.triangle.2.circlepath")
                    .kopiTooltip("Automatic Notes sync")
                    .foregroundStyle(.secondary)
            }
        }
        if notes.state.isConnected, !notes.folders.isEmpty { folders }
    }

    /// Which folders are read. What is left out is neither shown nor searched.
    private var folders: some View {
        SectionBox("Included folders") {
            ForEach(notes.accounts) { account in
                let folders = notes.folders.filter { $0.accountID == account.id }
                if !folders.isEmpty {
                    if notes.accounts.count > 1 { Text(account.name).fontWeight(.medium).foregroundStyle(KopiTheme.secondaryText) }
                    ForEach(folders) { folder in
                        Toggle(isOn: Binding(get: { notes.isIncluded(folder) }, set: { notes.setIncluded($0, for: folder) })) {
                            HStack {
                                Text(folder.name).lineLimit(1)
                                Spacer()
                                if let count = folder.noteCount { Text("\(count)").monospacedDigit().foregroundStyle(KopiTheme.secondaryText) }
                            }
                        }
                        .disabled(notes.isChangingConnection)
                    }
                }
            }
            Text("New folders are included until you leave one out.").foregroundStyle(KopiTheme.secondaryText)
        }
    }
}
