import SwiftUI
import KopiCore

/// The folders of the collection, above its cards. Cards and other content can be dropped on
/// a folder.
struct FolderBar: View {
    @ObservedObject var model: PanelViewModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                FolderChip(title: "All", symbol: "tray.full", tint: KopiTheme.accent, isSelected: model.selectedFolderID == nil) {
                    model.setFolder(nil)
                }
                ForEach(model.folders) { folder in
                    FolderChip(title: folder.name, symbol: folder.symbol, tint: folder.tint.color, isSelected: model.selectedFolderID == folder.id,
                               onDrop: { model.collectDropped($0, into: folder.id) }) {
                        model.setFolder(model.selectedFolderID == folder.id ? nil : folder.id)
                    }
                    .contextMenu {
                        Button("Edit Folder…") { model.beginEditingFolder(folder) }
                        Button("Remove Folder", role: .destructive) { Task { await model.deleteFolder(folder) } }
                    }
                }
                Button { model.beginNewFolder() } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(KopiTheme.secondaryText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .contentShape(Capsule())
                }
                .buttonStyle(KopiPressStyle())
                .kopiTooltip("Create a folder in the collection")
            }
            .padding(.horizontal, KopiTheme.contentPadding)
        }
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

private struct FolderChip: View {
    let title: String
    let symbol: String
    let tint: Color
    let isSelected: Bool
    var onDrop: (([NSItemProvider]) -> Void)?
    let action: () -> Void
    @StateObject private var hover = PanelState(false)
    @StateObject private var isTargeted = PanelState(false)
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text(title).font(.system(size: 11, weight: isSelected ? .semibold : .medium)).lineLimit(1)
                    .foregroundStyle(isSelected ? Color.primary : KopiTheme.secondaryText)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(isSelected ? tint.opacity(0.16) : (hover.value ? Color.primary.opacity(0.07) : KopiTheme.controlSurface)))
            .overlay(Capsule().strokeBorder(isSelected || isTargeted.value ? tint.opacity(0.75) : KopiTheme.border(contrast: contrast), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(KopiPressStyle())
        .onHover { hover.value = $0 }
        .onDrop(of: onDrop == nil ? [] : DroppedContent.supportedTypes, isTargeted: $isTargeted.value) { providers in
            guard let onDrop else { return false }
            onDrop(providers)
            return true
        }
        .accessibilityLabel("Folder \(title)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// Moves cards into a folder, from their menu or for several at once.
struct FolderMenu: View {
    let model: PanelViewModel
    let itemIDs: [ClipboardItemID]
    var current: ClipFolderID?
    var isCollected = false
    var title: String?

    var body: some View {
        Menu(title ?? (isCollected ? "Move to Folder" : "Add to Collection")) {
            Button(isCollected ? "No Folder" : "Collection") { move(to: nil) }
            if !model.folders.isEmpty { Divider() }
            ForEach(model.folders) { folder in
                Button { move(to: folder.id) } label: {
                    Label(folder.id == current ? "\(folder.name) ✓" : folder.name, systemImage: folder.symbol)
                }
            }
            Divider()
            Button("New Folder…") { model.beginNewFolder(for: itemIDs) }
        }
    }

    private func move(to folderID: ClipFolderID?) { Task { await model.move(itemIDs, to: folderID) } }
}

/// Name, colour and symbol of a folder.
struct FolderEditorView: View {
    @ObservedObject var model: PanelViewModel
    /// Handed over, so it is still there while the closed editor is on its way out.
    let draft: FolderDraft
    @FocusState private var focusedField: Field?
    private enum Field: Hashable { case name }

    private var folder: Binding<ClipFolder> {
        Binding(get: { model.folderDraft?.folder ?? draft.folder }, set: { model.folderDraft?.folder = $0 })
    }

    var body: some View {
        SheetFrame(width: 400, close: { model.folderDraft = nil }) {
            VStack(alignment: .leading, spacing: 14) {
                Text(draft.isNew ? "New Folder" : "Edit Folder").font(.system(size: 15, weight: .semibold))
                TextField("Name", text: folder.name)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focusedField, equals: .name)
                    .onSubmit { Task { await model.saveFolder() } }
                    .padding(.horizontal, 11).padding(.vertical, 9)
                    .kopiInputSurface(isFocused: focusedField == .name)
                    .accessibilityLabel("Folder name")
                HStack(spacing: 8) {
                    ForEach(ClipFolder.Tint.allCases) { tint in
                        Button { folder.wrappedValue.tint = tint } label: {
                            Circle().fill(tint.color).frame(width: 20, height: 20)
                                .overlay { if folder.wrappedValue.tint == tint { Circle().strokeBorder(Color.primary, lineWidth: 2).padding(-3) } }
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(KopiPressStyle())
                        .accessibilityLabel(tint.displayName)
                        .accessibilityAddTraits(folder.wrappedValue.tint == tint ? [.isSelected] : [])
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 10), alignment: .leading, spacing: 6) {
                    ForEach(ClipFolder.symbols, id: \.self) { symbol in
                        let isChosen = folder.wrappedValue.symbol == symbol
                        Button { folder.wrappedValue.symbol = symbol } label: {
                            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isChosen ? folder.wrappedValue.tint.color : KopiTheme.secondaryText)
                                .frame(width: 30, height: 28)
                                .background(isChosen ? folder.wrappedValue.tint.color.opacity(0.16) : KopiTheme.controlSurface,
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(KopiPressStyle())
                        .accessibilityLabel(symbol.replacingOccurrences(of: ".", with: " "))
                        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
                    }
                }
                if let error = draft.error {
                    Text(error).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if !draft.isNew {
                        Button("Remove Folder") { Task { await model.deleteFolder(draft.folder) } }
                            .buttonStyle(KopiActionButtonStyle())
                            .kopiTooltip("Its cards stay in the collection")
                    }
                    Spacer()
                    Button("Cancel") { model.folderDraft = nil }.buttonStyle(KopiActionButtonStyle())
                    Button(draft.isNew ? "Create" : "Save") { Task { await model.saveFolder() } }
                        .buttonStyle(KopiActionButtonStyle(isPrimary: true))
                        .disabled(folder.wrappedValue.normalizedName.isEmpty)
                }
            }
        }
        .startsTyping(in: .name, $focusedField)
    }
}

/// A surface in the middle of the panel that takes the size of what is in it.
struct SheetFrame<Content: View>: View {
    let width: CGFloat
    var height: CGFloat?
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                OverlayBackdrop(onDismiss: close)
                OverlaySurface { content.frame(maxWidth: .infinity, maxHeight: height == nil ? nil : .infinity, alignment: .topLeading) }
                    .frame(width: min(width, max(260, proxy.size.width - 48)))
                    .frame(height: height.map { min($0, max(200, proxy.size.height - 24)) })
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}
