import SwiftUI
import KopiCore

/// The Notes tab: read-only connection, cards and previews, all against the
/// ``NotesClient`` protocol.
struct NotesTabView: View {
    @Environment(\.kopiCompactCards) private var compactCards
    @Environment(\.kopiCardHeight) private var cardHeight
    @ObservedObject var model: NotesTabViewModel
    let commands: PanelCommands
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch model.state {
            case .disconnected:
                disconnected
            case .connecting:
                loading("Connecting to Apple Notes…")
            case .permissionDenied:
                permissionDenied
            case .unavailable(let message):
                unavailable(message)
            case .empty:
                list
            case .error(let message):
                StatePanel(
                    symbol: "exclamationmark.triangle",
                    title: "Apple Notes could not be read",
                    message: message,
                    actionTitle: "Try Again"
                ) {
                    Task { await model.refresh() }
                }
            case .indexing(let progress):
                VStack(spacing: 0) {
                    indexing(progress)
                    list
                }
            case .loaded:
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Connection states

    private var disconnected: some View {
        StatePanel(
            symbol: "note.text",
            title: "Connect Apple Notes",
            message: "Kopi reads the notes you choose and keeps them searchable here. Notes stay in Apple Notes; Kopi cannot create, edit, or delete them. macOS asks for Automation access to read them.",
            actionTitle: "Connect Apple Notes"
        ) {
            Task { await model.connect() }
        }
    }

    private var permissionDenied: some View {
        StatePanel(
            symbol: "hand.raised",
            title: "Permission denied",
            message: NotesClientError.permissionDenied.userMessage,
            actionTitle: "Open System Settings"
        ) {
            NotesTabView.openAutomationSettings()
            Task { await model.connect() }
        }
    }

    private func unavailable(_ message: String) -> some View {
        StatePanel(
            symbol: "wand.and.stars",
            title: "Apple Notes automation is not in this build",
            message: message,
            actionTitle: "Open Settings"
        ) {
            commands.openSettings()
        }
    }

    private func loading(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, KopiTheme.contentPadding)
            GeometryReader { proxy in
                SkeletonCardGrid(columns: ClipboardTabView.columns(for: proxy.size.width, compact: compactCards))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
        .accessibilityElement()
        .accessibilityLabel(message)
    }

    private func indexing(_ progress: NotesIndexingProgress) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: progress.fractionCompleted)
                .controlSize(.small)
            Text("Indexing notes … \(progress.indexedNoteCount) of \(progress.totalNoteCount)")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, KopiTheme.contentPadding)
        .padding(.top, 8)
    }

    // MARK: - Notes

    private var list: some View {
        VStack(spacing: 0) {
            toolbar
            if model.filteredNotes.isEmpty {
                StatePanel(
                    symbol: "magnifyingglass",
                    title: model.searchText.isEmpty ? "No notes yet" : "No matching notes",
                    message: model.searchText.isEmpty
                        ? model.emptySourceMessage
                        : "No note matches “\(model.searchText)”."
                )
            } else {
                GeometryReader { proxy in
                    let columns = ClipboardTabView.columns(for: proxy.size.width, compact: compactCards)
                    let cardWidth = ClipboardTabView.cardWidth(in: proxy.size.width, columns: columns.count)
                    ScrollViewReader { scroller in
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: KopiTheme.cardSpacing) {
                                ForEach(model.filteredNotes) { note in
                                    NoteCardView(note: note, model: model, width: cardWidth,
                                                 isSelected: model.selection == note.id,
                                                 folderName: note.folderName ?? model.folderName(for: note.folderID) ?? "Notes",
                                                 timestamp: CardTimestamp.description(for: note.modificationDate),
                                                 searchText: model.searchText)
                                        .equatable()
                                        // Known in advance, as in the clipboard grid.
                                        .frame(width: cardWidth, height: cardHeight)
                                }
                            }
                            .padding(.horizontal, KopiTheme.contentPadding)
                            .padding(.top, 4)
                            .padding(.bottom, 10)
                        }
                        .onChange(of: model.scrollRequest) { _, request in
                            guard let request else { return }
                            withAnimation(reduceMotion ? nil : KopiMotion.expansion) { scroller.scrollTo(request.noteID) }
                        }
                    }
                    .onChange(of: columns.count, initial: true) { _, count in model.gridColumns = count }
                }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("Notes source", selection: $model.sourceFilter) {
                ForEach(NotesSourceFilter.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
            .accessibilityLabel("Filter notes by account location")
            Spacer(minLength: 8)
            if let status = model.statusMessage {
                Text(status)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(KopiTheme.accent)
                    .lineLimit(1)
            }
            Label("Read only", systemImage: "eye")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Label("Auto-sync", systemImage: "arrow.triangle.2.circlepath")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(KopiTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Capsule().fill(KopiTheme.accentWash))
                .kopiTooltip("Changes in Apple Notes appear automatically while this tab is open.")
        }
        .padding(.horizontal, KopiTheme.contentPadding)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }

    private static func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

/// One note: title, excerpt, folder and modification date.
///
/// Like a clipboard card it takes what it shows as values, so the regular sync with Apple
/// Notes does not redraw every card.
struct NoteCardView: View, Equatable {
    @Environment(\.kopiCardHeight) private var cardHeight
    let note: NotesNoteMetadata
    let model: NotesTabViewModel
    let width: CGFloat
    let isSelected: Bool
    let folderName: String
    let timestamp: String
    let searchText: String
    @StateObject private var hover = PanelState(false)
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    nonisolated static func == (left: NoteCardView, right: NoteCardView) -> Bool {
        left.note == right.note && left.width == right.width && left.isSelected == right.isSelected
            && left.folderName == right.folderName && left.timestamp == right.timestamp && left.searchText == right.searchText
    }

    private var isHovering: Bool { hover.value }
    private var controls: LiveControls { LiveControls(isHovering: isHovering, isVoiceOverOn: isVoiceOverOn) }

    var body: some View {
        interactiveCard
        .accessibilityElement(children: .contain)
        .accessibilityLabel(note.title.isEmpty ? "Untitled note" : note.title)
        .accessibilityAction { Task { await model.copyText(of: note) } }
        .accessibilityAction(named: "Maximise") { Task { await model.preparePreview(note) } }
        .accessibilityAction(named: "Copy") { Task { await model.copyText(of: note) } }
        .accessibilityAction(named: "Open in Apple Notes") { Task { await model.openInNotes(note) } }
    }

    private var interactiveCard: some View {
        styledCard
        .contentShape(shape)
        .contentShape(.dragPreview, shape)
        .onTapGesture { Task { await model.copyText(of: note) } }
        .onDrag { model.dragProvider(for: note) }
        .overlay(alignment: .topTrailing) {
            MaximiseCardButton(action: { Task { await model.preparePreview(note) } }, isFocused: isSelected || isHovering, isLive: controls.areLive)
            .padding(6)
        }
        .modifier(CardTilt(size: CGSize(width: width, height: cardHeight)))
        .contextMenu { actions }
        .onHover { hover.value = $0 }
        .animation(KopiMotion.animation(KopiMotion.hover, reduceMotion: reduceMotion), value: isHovering)
    }

    private var styledCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardContent
            cardFooter
        }
        .frame(height: cardHeight)
        .background {
            shape.fill(isSelected ? KopiTheme.selectedCardSurface : (isHovering ? KopiTheme.hoverCardSurface : KopiTheme.cardSurface))
                .overlay {
                    shape.fill(LinearGradient(
                        colors: [KopiTheme.surfaceHighlight, .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .allowsHitTesting(false)
                }
        }
        .overlay(shape.strokeBorder(KopiTheme.cardBorder(isSelected: isSelected, isHovering: isHovering, contrast: contrast), lineWidth: isSelected ? 2 : 1))
        .background {
            if isHovering {
                shape.fill(KopiTheme.cardSurface)
                    .shadow(color: KopiTheme.Elevation.cardColor(contrast: contrast),
                            radius: KopiTheme.Elevation.cardRadius, y: KopiTheme.Elevation.cardY)
            }
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: note.isProtected ? "lock.fill" : "note.text")
                    .foregroundStyle(note.isProtected ? Color.orange : KopiTheme.accent)
                    .frame(width: 20, height: 20)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(KopiTheme.accentWash)
                    }
                Text("Apple Notes")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if note.isShared { Image(systemName: "person.2.fill").accessibilityLabel("Shared") }
                if note.hasRichContent || note.attachmentCount > 0 {
                    Image(systemName: "paperclip").accessibilityLabel("Rich content")
                }
            }
            .font(.system(size: 9.5, weight: .medium))
            .padding(.trailing, 24)
            Text(note.title.isEmpty ? "Untitled" : note.title, matching: searchText)
                .font(.system(size: 13, weight: .semibold))
                .lineSpacing(1)
                .lineLimit(2)
            Text(note.isProtected ? "Unlock this note in Apple Notes." : note.excerpt, matching: note.isProtected ? "" : searchText)
                .font(.system(size: 11))
                .lineSpacing(1.5)
                .foregroundStyle(.secondary)
                .lineLimit(4)
            Spacer(minLength: 0)
    }
    .padding(KopiTheme.cardPadding)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .frame(height: cardHeight - KopiTheme.cardFooterHeight, alignment: .topLeading)
    .clipped()
    }

    private var cardFooter: some View {
        HStack(spacing: 5) {
            Image(systemName: "folder")
            Text(folderName)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(timestamp)
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
            CardActionsMenu(title: "Note actions", isLive: controls.areLive) {
                actions
            }
    }
    .font(.system(size: 9.5, weight: .medium))
    .foregroundStyle(.secondary)
    .padding(.horizontal, KopiTheme.cardPadding)
    .frame(height: KopiTheme.cardFooterHeight)
    .background(KopiTheme.insetSurface.opacity(0.42), in: UnevenRoundedRectangle(
        bottomLeadingRadius: KopiTheme.cardCornerRadius, bottomTrailingRadius: KopiTheme.cardCornerRadius, style: .continuous))
    .overlay(alignment: .top) {
        Rectangle()
            .fill(KopiTheme.border(contrast: contrast).opacity(0.55))
            .frame(height: 0.5)
            .allowsHitTesting(false)
    }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: KopiTheme.cardCornerRadius, style: .continuous)
    }

    @ViewBuilder private var actions: some View {
        Button("Maximise", systemImage: "arrow.up.left.and.arrow.down.right") { Task { await model.preparePreview(note) } }
        Button("Copy", systemImage: "doc.on.doc") { Task { await model.copyText(of: note) } }
        Button("Open in Apple Notes", systemImage: "arrow.up.forward.app") { Task { await model.openInNotes(note) } }
    }

}

/// Larger preview of one note, with its body.
struct NotesPreviewView: View {
    @ObservedObject var model: NotesTabViewModel
    let preview: NotesTabViewModel.Preview
    let commands: PanelCommands
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            GeometryReader { proxy in
                let text = preview.error ?? preview.note?.plainText ?? preview.metadata.excerpt
                let size = preview.richText.map { FocusPreviewSizing.richText($0, available: proxy.size) } ?? FocusPreviewSizing.text(text, available: proxy.size)
                ZStack {
                    OverlayBackdrop { model.closePreview() }
                    OverlaySurface {
                        VStack(alignment: .leading, spacing: 10) {
                            PreviewCloseBar { model.closePreview() }
                            ScrollView {
                                if preview.isLoading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    if let document = preview.richText, !document.isEmpty {
                                        RichTextPreviewView(document: document)
                                    } else {
                                        Text(text).font(.system(size: 13)).textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            Divider().overlay(KopiTheme.border(contrast: contrast))
                            HStack(spacing: 14) {
                                Button { Task { await model.copyText(of: preview.metadata) } } label: { Label("Copy", systemImage: "doc.on.doc") }
                                    .kopiTooltip("Copy")
                                Button { Task { await model.openInNotes(preview.metadata) } } label: { Label("Open in Apple Notes", systemImage: "arrow.up.forward.app") }
                                    .kopiTooltip("Open in Apple Notes")
                                Spacer(minLength: 4)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(KopiIconButtonStyle())
                            .font(.system(size: 12))
                            .frame(height: 28)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .modifier(TurnOnChange(value: preview.id, direction: { _, _ in model.previewTurn }, degrees: 30, travel: 60))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

}
