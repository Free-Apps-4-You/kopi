import SwiftUI
import KopiCore

/// Card grid of one section, three or four columns depending on the panel width.
struct ClipboardTabView: View {
    @ObservedObject var model: PanelViewModel
    let commands: PanelCommands
    let scope: HistoryScope
    @Environment(\.kopiCompactCards) private var compactCards
    @Environment(\.kopiCardHeight) private var cardHeight
    @Environment(\.kopiMovesInDepth) private var movesInDepth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let topID = "kopi.grid.top"

    var body: some View {
        let page = model.page(for: scope)
        Group {
            if page.isLoading && !page.hasLoaded {
                loadingState
            } else if let error = page.error {
                StatePanel(
                    symbol: "exclamationmark.triangle",
                    title: "History unavailable",
                    message: error,
                    actionTitle: "Try Again"
                ) {
                    Task { await model.reload(scope) }
                }
            } else if page.isEmpty {
                emptyState
            } else {
                grid(page)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Columns of the grid, which the loading skeletons share so nothing shifts when
    /// the cards arrive.
    static func columns(for width: CGFloat, compact: Bool = false) -> [GridItem] {
        let count = PanelGeometry.columnCount(forPanelWidth: width + KopiTheme.contentPadding * 2, compact: compact)
        return Array(repeating: GridItem(.flexible(), spacing: KopiTheme.cardSpacing), count: count)
    }

    /// Width of one card, which is what a leaning card needs to know about itself.
    static func cardWidth(in width: CGFloat, columns: Int) -> CGFloat {
        let count = CGFloat(max(1, columns))
        return max(1, (width - KopiTheme.contentPadding * 2 - KopiTheme.cardSpacing * (count - 1)) / count)
    }

    private var loadingState: some View {
        GeometryReader { proxy in
            SkeletonCardGrid(columns: Self.columns(for: proxy.size.width, compact: compactCards))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        }
        .accessibilityElement()
        .accessibilityLabel("Loading cards")
    }

    @ViewBuilder
    private var emptyState: some View {
        let searching = !model.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if searching {
            StatePanel(
                symbol: "magnifyingglass",
                title: "No matches",
                message: "No cards match “\(model.queryText)”. Words are found in any order; quotes keep them together. \(SearchSyntax.examples.prefix(2).joined(separator: ", ")) or \(SearchSyntax.examples[3]) narrow a search down.",
                actionTitle: "Clear Search"
            ) {
                model.queryText = ""
            }
        } else if model.sourceAppBundleIdentifier != nil {
            StatePanel(
                symbol: "app.dashed", title: "No matching cards from this app",
                message: "Try another content type or show cards from all apps.",
                actionTitle: "Show All Apps"
            ) { model.setSourceApp(nil) }
        } else if scope == .pinned {
            StatePanel(
                symbol: "pin",
                title: "No pinned cards",
                message: "Pin a card with ⌘P to keep it here, out of the reach of retention and Clear History.",
                actionTitle: "Show All Cards"
            ) { model.setSource(nil) }
        } else if scope == .collection, let folder = model.selectedFolder {
            StatePanel(
                symbol: folder.symbol,
                title: "\(folder.name) is empty",
                message: "Drop something here, or choose Move to Folder in the menu of a card.",
                actionTitle: "New Item"
            ) { model.addItem() }
        } else if scope == .collection {
            StatePanel(
                symbol: "tray.full",
                title: "No collected cards",
                message: "Create an item, paste, or drop something here.",
                actionTitle: "New Item"
            ) {
                model.addItem()
            }
        } else {
            StatePanel(
                symbol: "doc.on.clipboard",
                title: "No clipboard cards yet",
                message: model.captureState == .paused(.captureDisabled)
                    ? "Saving copies is paused, so nothing you copy appears here."
                    : "Copy something and it appears here, ready to paste again.",
                actionTitle: model.captureState == .paused(.captureDisabled) ? "Resume Saving Copies" : nil,
                action: model.captureState == .paused(.captureDisabled) ? { model.settings.update { $0.resumeCapture() } } : nil
            )
        }
    }

    private func grid(_ page: PanelViewModel.Page) -> some View {
        GeometryReader { proxy in
            let columns = Self.columns(for: proxy.size.width, compact: compactCards)
            let cardWidth = Self.cardWidth(in: proxy.size.width, columns: columns.count)
            ScrollViewReader { scroller in
                ScrollView {
                    Color.clear.frame(height: 0).id(Self.topID)
                    LazyVGrid(columns: columns, spacing: KopiTheme.cardSpacing) {
                        ForEach(Array(page.items.enumerated()), id: \.element.id) { index, item in
                            ClipboardCardView(
                                item: item,
                                position: index + 1,
                                model: model,
                                previews: model.previews,
                                commands: commands,
                                isSelected: model.selection == item.id,
                                isMarked: model.marks.contains(item.id),
                                folder: model.folder(of: item),
                                isExpanded: model.isExpanded(item.id),
                                isBusy: model.isBusy(item.id),
                                copyToken: model.copyMark.flatMap { $0.itemID == item.id ? $0.token : nil } ?? 0,
                                timestamp: CardTimestamp.description(for: item.lastCopiedAt),
                                shortTime: CardTimestamp.short(for: item.lastCopiedAt),
                                width: cardWidth,
                                searchText: page.searchText
                            )
                            .equatable()
                            // The size is known, so the grid need not measure every card to
                            // place a row. There is no `.id` here either: the loop already
                            // identifies the cards, and a second identity made the grid walk
                            // the whole list for each new row.
                            .frame(width: cardWidth, height: model.isExpanded(item.id) ? KopiTheme.expandedCardHeight : cardHeight)
                            .transition(movesInDepth ? .kopiCard : .opacity)
                            .onAppear {
                                model.loadMoreIfNeeded(item)
                            }
                            .task(id: item.fingerprint) { await model.previews.load(item) }
                        }
                    }
                    .padding(.horizontal, KopiTheme.contentPadding)
                    .padding(.top, 4)
                    .padding(.bottom, 10)

                    if page.isLoadingMore {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.bottom, 12)
                    } else if page.hasMore {
                        Button("Load more") {
                            guard let last = page.items.last else { return }
                            model.loadMoreIfNeeded(last)
                        }
                        .buttonStyle(KopiPressStyle())
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(KopiTheme.accent)
                        .padding(.bottom, 12)
                    }
                }
                .onChange(of: model.scrollRequest) { _, request in
                    guard let request else { return }
                    withAnimation(reduceMotion ? nil : KopiMotion.expansion) { scroller.scrollTo(request.itemID) }
                }
                // Another list starts at its beginning. The grid itself stays, so cards that
                // are in both lists do not have to be built again.
                .onChange(of: model.listToken) { scroller.scrollTo(Self.topID, anchor: .top) }
            }
            .onChange(of: columns.count, initial: true) { _, count in model.gridColumns = count }
        }
    }
}

/// One card: content preview, meta row, selection ring, hover lift and quick-paste
/// shortcut. A click copies the card straight away and moves the selection to it; the
/// chevron expands it in place; dragging carries its content to other applications.
/// Everything that changes with the pointer is a colour, a border or one small shadow,
/// so scrolling stays cheap.
///
/// The card takes what it shows as values and does not observe the panel. Otherwise every
/// published change — each letter typed into the search field — redrew every card.
struct ClipboardCardView: View, Equatable {
    let item: ClipboardItemSummary
    let position: Int
    let model: PanelViewModel
    let previews: PreviewStore
    @ObservedObject private var preview: PreviewStore.Entry
    private let previewID: ObjectIdentifier
    let commands: PanelCommands
    let isSelected: Bool
    /// One of several cards chosen to be handled together.
    let isMarked: Bool
    let folder: ClipFolder?
    let isExpanded: Bool
    let isBusy: Bool
    /// Not zero for a moment after the card was copied.
    let copyToken: Int
    let timestamp: String
    let shortTime: String
    let width: CGFloat
    let searchText: String
    @StateObject private var hover = PanelState(false)
    @Environment(\.kopiCardHeight) private var baseCardHeight
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.kopiMovesInDepth) private var movesInDepth

    init(
        item: ClipboardItemSummary,
        position: Int,
        model: PanelViewModel,
        previews: PreviewStore,
        commands: PanelCommands,
        isSelected: Bool,
        isMarked: Bool = false,
        folder: ClipFolder? = nil,
        isExpanded: Bool,
        isBusy: Bool,
        copyToken: Int = 0,
        timestamp: String,
        shortTime: String? = nil,
        width: CGFloat = 200,
        searchText: String = ""
    ) {
        self.item = item
        self.position = position
        self.model = model
        self.previews = previews
        let preview = previews.entry(for: item.id)
        self.preview = preview
        self.previewID = ObjectIdentifier(preview)
        self.commands = commands
        self.isSelected = isSelected
        self.isMarked = isMarked
        self.folder = folder
        self.isExpanded = isExpanded
        self.isBusy = isBusy
        self.copyToken = copyToken
        self.timestamp = timestamp
        self.shortTime = shortTime ?? timestamp
        self.width = width
        self.searchText = searchText
    }

    nonisolated static func == (left: ClipboardCardView, right: ClipboardCardView) -> Bool {
        left.item == right.item && left.position == right.position && left.isSelected == right.isSelected
            && left.isExpanded == right.isExpanded && left.isBusy == right.isBusy && left.timestamp == right.timestamp && left.shortTime == right.shortTime
            && left.previewID == right.previewID && left.copyToken == right.copyToken && left.width == right.width
            && left.searchText == right.searchText && left.isMarked == right.isMarked && left.folder == right.folder
    }

    private var isHovering: Bool { hover.value }
    private var controls: LiveControls {
        LiveControls(isHovering: isHovering, isVoiceOverOn: isVoiceOverOn)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            cardContent
            cornerControls
        }
        .overlay(alignment: .topLeading) { kindMark }
        .modifier(CardTilt(size: CGSize(width: width, height: cardHeight), copyToken: copyToken))
        .onHover { hover.value = $0 }
        .zIndex(isHovering ? 1 : 0)
        .contextMenu { menu }
    }

    /// A drag carries one item, so only a card with a single piece of content starts one.
    private var draggableCard: some View {
        Group {
            if CardDragMapping.isDraggable(item) {
                card
                    .contentShape(.dragPreview, shape)
                    .onDrag { CardDrag.provider(for: dragSource) }
            } else {
                card
            }
        }
    }

    /// The card's click, drag and accessibility actions. A collected card offers no pin
    /// action: the collection is kept for good already, so there is nothing left for
    /// pinning to protect it from.
    private var cardContent: some View {
        draggableCard
            .onTapGesture { click() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(isSelected || isMarked ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction(.default) { choose() }
            .accessibilityAction(named: "Copy") { commands.copy(item.id) }
            .accessibilityAction(named: isMarked ? "Remove From Selection" : "Add to Selection") { model.toggleMark(item.id) }
            .accessibilityAction(named: isExpanded ? "Collapse" : "Expand") { toggleExpansion() }
            .accessibilityAction(named: "Edit") { Task { await model.beginEditing(item.id) } }
            .accessibilityAction(named: "Delete") { Task { await model.delete(item.id) } }
            .modifier(PinAccessibilityAction(item: item) { Task { await model.togglePin(item.id) } })
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: KopiTheme.cardCornerRadius, style: .continuous)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if let title {
                    Text(title, matching: searchText)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, KopiTheme.cardPadding)
                        .padding(.top, Self.markHeight)
                }
                content
            }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: cardHeight - KopiTheme.cardFooterHeight, alignment: .topLeading)
                .modifier(CardContentClip(reachesEdge: item.kind == .image && !isExpanded))

            metaRow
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
        .frame(
            height: cardHeight,
            alignment: .topLeading
        )
        // Drawn as the rounded shape they are. Cutting the finished card to shape instead
        // needs a mask for every one of them, which only a picture is worth.
        .background {
            shape.fill(surface).overlay {
                shape.fill(LinearGradient(
                    colors: [KopiTheme.surfaceHighlight, .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
                .allowsHitTesting(false)
            }
        }
        .overlay { ring }
        .background { elevation }
        .contentShape(shape)
        .animation(nil, value: isSelected)
        .animation(KopiMotion.animation(KopiMotion.hover, reduceMotion: reduceMotion), value: isHovering)
    }

    private var cardHeight: CGFloat {
        isExpanded ? KopiTheme.expandedCardHeight : baseCardHeight
    }

    /// Text, links and files keep a padded media area; a thumbnail reaches the card's
    /// edge instead, which is why only image cards ask for no padding. An expanded card
    /// always keeps its content off the edge.
    @ViewBuilder
    private var content: some View {
        if isExpanded {
            ExpandedCardContent(item: item, model: model, previews: previews)
                .padding(.horizontal, KopiTheme.cardPadding)
                .padding(.top, KopiTheme.cardPadding)
        } else {
            CardPreviewBody(item: item, previews: previews, searchText: searchText)
                .padding(.horizontal, item.kind == .image ? 0 : KopiTheme.cardPadding)
                .padding(.top, item.kind == .image ? 0 : (title == nil ? Self.markHeight : 5))
        }
    }

    /// Room for the marks along the top edge.
    private static let markHeight: CGFloat = 32

    /// The name the user gave the card, where it is read first. A picture reaches the edge and
    /// names itself below.
    private var title: String? {
        guard item.kind != .image, !isExpanded, let label = item.label, !label.isEmpty else { return nil }
        return label
    }

    private var surface: Color {
        if isSelected || isMarked { return KopiTheme.selectedCardSurface }
        return isHovering ? KopiTheme.hoverCardSurface : KopiTheme.cardSurface
    }

    private var ring: some View {
        shape.strokeBorder(
            KopiTheme.cardBorder(isSelected: isSelected || isMarked, isHovering: isHovering, contrast: contrast),
            lineWidth: isSelected || isMarked ? 2 : 1
        ).transaction { $0.animation = nil }
    }

    /// The lift behind the card: a hover shadow, or the accent glow of the selection.
    /// It only exists while the card is lifted, so the scrolling path never carries a
    /// shadow per card.
    @ViewBuilder
    private var elevation: some View {
        // A leaning card brings a shadow of its own, which moves with it.
        if isSelected || (isHovering && !movesInDepth) {
            shape
                .fill(KopiTheme.cardSurface)
                .shadow(
                    color: isSelected
                        ? KopiTheme.Elevation.selectionColor(contrast: contrast)
                        : KopiTheme.Elevation.cardColor(contrast: contrast),
                    radius: isSelected ? KopiTheme.Elevation.selectionRadius : KopiTheme.Elevation.cardRadius,
                    y: isSelected ? KopiTheme.Elevation.selectionY : KopiTheme.Elevation.cardY
                )
                .transition(.opacity)
        }
    }

    /// The maximise control, once the card is pointed at or selected, alongside quick paste.
    /// Everywhere else it would only be one more thing to look past.
    private var cornerControls: some View {
        HStack(spacing: 4) {
            if controls.areLive || isSelected { expandButton.transition(.opacity) }
            cornerBadge
        }
        // As high as the maximise control, so nothing moves when that appears.
        .frame(height: 22)
        .padding(6)
        .animation(KopiMotion.animation(KopiMotion.hover, reduceMotion: reduceMotion), value: isHovering)
        .animation(KopiMotion.animation(KopiMotion.indicator, reduceMotion: reduceMotion), value: copyToken != 0)
    }

    private var badgeTransition: AnyTransition { movesInDepth ? .kopiFlip : .opacity }

    private var expandButton: some View {
        MaximiseCardButton(action: { toggleExpansion() }, isFocused: isSelected || isHovering, isLive: controls.areLive)
    }

    @ViewBuilder
    private var cornerBadge: some View {
        if isMarked {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(KopiTheme.onAccent, KopiTheme.accent)
                .accessibilityLabel("Chosen")
        } else if isBusy {
            ProgressView()
                .controlSize(.mini)
                .padding(4)
                .background(Capsule().fill(KopiTheme.chipSurface))
                .accessibilityLabel("Saving")
        } else if copyToken != 0 {
            CopiedBadge().transition(badgeTransition)
        } else if position <= 9 {
            QuickPasteBadge(position: position, isProminent: isHovering || isSelected).transition(badgeTransition)
        }
    }

    /// What the card is, in the strip its controls leave free.
    private var kindMark: some View {
        HStack(spacing: 4) {
            if color != nil {
                CardMark(symbol: "paintpalette", title: "Color", isOverPicture: false)
            } else {
                CardMark(symbol: KindBadge.symbol(for: item.kind), title: item.kind.displayName, isOverPicture: item.kind == .image)
            }
            if let code = preview.code, color == nil {
                CodeLanguageBadge(language: code.highlight.language)
            }
            if item.isEdited {
                Image(systemName: "pencil")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(KopiTheme.secondaryText)
            }
        }
        .padding(8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Where the card comes from and when, or what can be done with it once the pointer is
    /// there. The name gives way first: a time cut in half says nothing.
    private var metaRow: some View {
        HStack(spacing: 6) {
            if let folder {
                Image(systemName: folder.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(folder.tint.color)
            } else if let icon = AppIcons.icon(for: item.sourceApp?.bundleIdentifier) {
                Image(decorative: icon, scale: 2)
            }
            if let source = metaText {
                Text(source)
                    .truncationMode(.tail)
                    .foregroundStyle(folder?.tint.color ?? KopiTheme.secondaryText)
            }
            Spacer(minLength: 4)
            if controls.areLive {
                quickActions.transition(.opacity)
            } else {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(KopiTheme.accent)
                        .accessibilityHidden(true)
                }
                Text(shortTime)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(KopiTheme.secondaryText)
                    .fixedSize()
            }
            CardActionsMenu(isLive: controls.areLive) { menu }
        }
        .font(.system(size: 10.5, weight: .medium))
        .lineLimit(1)
    }

    /// The two things done with cards most often besides copying them.
    private var quickActions: some View {
        HStack(spacing: 2) {
            if !item.isCollection {
                CardQuickAction(symbol: item.isPinned ? "pin.slash" : "pin", title: item.isPinned ? "Unpin" : "Pin") {
                    Task { await model.togglePin(item.id) }
                }
            }
            CardQuickAction(symbol: "trash", title: "Delete") { Task { await model.delete(item.id) } }
        }
    }

    private var metaText: String? {
        if title == nil, let label = item.label, !label.isEmpty { return label }
        if item.kind == .image, let name = item.fileNames.first { return name }
        if let folder { return folder.name }
        if let source = item.sourceApp?.kopiDisplayName { return source }
        if item.kind == .files, item.fileCount > 1 { return "\(item.fileCount) items" }
        return nil
    }

    @ViewBuilder
    private var menu: some View {
        Button("Maximise", systemImage: "arrow.up.left.and.arrow.down.right") { toggleExpansion() }
        Button("Copy", systemImage: "doc.on.doc") { commands.copy(item.id) }
        switch item.kind {
        case .text, .richText, .link:
            if item.kind == .richText {
                Button("Copy as Plain Text") { Task { await model.copyPlainText(item.id) } }
            }
            if item.kind == .link {
                Button("Open Link", systemImage: "safari") { commands.open(item.id) }
            }
            Menu("Copy As") {
                Button("Formatted Text From Markdown") { Task { await model.copyRenderedMarkdown(item.id) } }
                Divider()
                ForEach(TextTransform.Group.allCases) { group in
                    Menu(group.displayName) {
                        ForEach(group.transforms) { transform in
                            Button(transform.displayName) { Task { await model.copyPlainText(item.id, transform: transform) } }
                        }
                    }
                }
            }
            // The beginning of a longer text would only make a code that says half of it.
            if !item.excerpt.hasSuffix("…") {
                Button("Show QR Code", systemImage: "qrcode") { Task { await model.showQRCode(of: item.id) } }
            }
            if item.excerpt.contains("{{") || preview.hasBlanks {
                Button("Fill In and Copy…", systemImage: "text.badge.plus") { Task { await model.fillTemplate(item.id) } }
            }
        case .image:
            Button("Copy Text in Image", systemImage: "text.viewfinder") { Task { await model.copyTextInImage(item.id) } }
            Menu("Copy As") {
                ForEach(ImageConversion.allCases) { conversion in
                    Button(conversion.displayName) { Task { await model.copyImage(item.id, as: conversion) } }
                }
            }
        case .files:
            Button("Copy Path") { Task { await model.copyPlainText(item.id) } }
            Button("Open", systemImage: "arrow.up.forward.app") { commands.open(item.id) }
            Button("Show in Finder", systemImage: "folder") { commands.reveal(item.id) }
        }
        if let color {
            Button("Copy as HEX") { Task { await model.copyColorValue(color.hexString) } }
            Button("Copy as RGB") { Task { await model.copyColorValue(color.rgbString) } }
            Button("Copy as HSL") { Task { await model.copyColorValue(color.hslString) } }
        }
        Button("Add to Paste Queue", systemImage: "list.number") { model.queueForPasting([item.id]) }
        Divider()
        Button("Edit…", systemImage: "pencil") { Task { await model.beginEditing(item.id) } }
        if !item.isCollection {
            Button(item.isPinned ? "Unpin" : "Pin") { Task { await model.togglePin(item.id) } }
        }
        FolderMenu(model: model, itemIDs: [item.id], current: item.isCollection ? item.folderID : nil, isCollected: item.isCollection)
        Button("Export…", systemImage: "square.and.arrow.up") { model.exportCards([item.id]) }
        Button(isMarked ? "Remove From Selection" : "Select") { model.toggleMark(item.id) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.delete(item.id) } }
    }

    // MARK: - Actions

    private var color: ClipboardColor? {
        guard item.kind == .text || item.kind == .richText else { return nil }
        return ClipboardColor.parse(item.excerpt)
    }

    /// ⌘ and ⇧ choose several cards, and so does a plain click while some are chosen. Any other
    /// click takes the card.
    private func click() {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        if modifiers.contains(.shift) { model.extendMarks(to: item.id) }
        else if modifiers.contains(.command) || !model.marks.isEmpty { model.toggleMark(item.id) }
        else { choose() }
    }

    /// Copies the card and moves the selection to it, which is what a copy that is not complete is
    /// about. After any other the panel folds away.
    private func choose() {
        model.selectForPaste(item.id)
        commands.choose(item.id)
    }

    private func toggleExpansion() {
        Task { await model.openPreview(item.id, from: PointerInPanel.location) }
    }

    private var dragSource: CardDragSource {
        model.dragSource(for: item)
    }

    private var accessibilityLabel: String {
        var parts: [String] = [item.kind.displayName, item.displayTitle]
        if let source = item.sourceApp?.kopiDisplayName {
            parts.append("from \(source)")
        }
        parts.append(timestamp)
        if item.isPinned { parts.append("pinned") }
        if item.isCollection { parts.append(folder.map { "in folder \($0.name)" } ?? "collected") }
        if isExpanded { parts.append("expanded") }
        return parts.joined(separator: ", ")
    }
}

/// Keeps a card's content inside it. Text only has to stay above the footer; a picture
/// fills the card to its edge and follows the corners.
private struct CardContentClip: ViewModifier {
    let reachesEdge: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if reachesEdge {
            content.clipShape(UnevenRoundedRectangle(topLeadingRadius: KopiTheme.cardCornerRadius,
                                                     topTrailingRadius: KopiTheme.cardCornerRadius, style: .continuous))
        } else {
            content.clipped()
        }
    }
}

/// Content of a card expanded in place, with everything only an expanded card needs, so
/// the ordinary ones do not carry it.
private struct ExpandedCardContent: View {
    let item: ClipboardItemSummary
    let model: PanelViewModel
    let previews: PreviewStore
    @StateObject private var detail = PanelState<ClipboardItemDetail?>(nil)
    @StateObject private var image = PanelState<CGImage?>(nil)
    @StateObject private var code = PanelState<CodeHighlight?>(nil)

    var body: some View {
        CardExpandedBody(item: item, detail: detail.value, image: image.value, code: code.value, previews: previews)
            .task(id: item.fingerprint) { await load() }
    }

    private func load() async {
        detail.value = nil
        image.value = nil
        code.value = nil
        let loaded = await model.detail(for: item.id)
        guard !Task.isCancelled else { return }
        detail.value = loaded
        if item.kind == .text {
            let highlight = await previews.codeHighlight(for: item, text: loaded?.plainText ?? item.excerpt)
            guard !Task.isCancelled else { return }
            code.value = highlight
        } else if item.kind == .richText {
            await previews.load(item, isWhole: true)
        } else if item.kind == .image {
            let large = await previews.largeImage(for: item)
            guard !Task.isCancelled else { return }
            image.value = large
        }
    }
}

/// The pin action of a card, offered everywhere except on a collected card, which is
/// already kept for good.
private struct PinAccessibilityAction: ViewModifier {
    let item: ClipboardItemSummary
    let action: () -> Void

    func body(content: Content) -> some View {
        if item.isCollection {
            content
        } else {
            content.accessibilityAction(named: item.isPinned ? "Unpin" : "Pin") { action() }
        }
    }
}
