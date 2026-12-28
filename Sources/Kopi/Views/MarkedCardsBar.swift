import SwiftUI
import KopiCore

/// Takes the place of the footer while several cards are chosen: what can be done with them.
struct MarkedCardsBar: View {
    @ObservedObject var model: PanelViewModel

    var body: some View {
        let ids = model.marks.itemIDs
        HStack(spacing: 6) {
            Text("\(ids.count) selected")
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(KopiTheme.accent)
                .fixedSize()
                .padding(.trailing, 4)
            HStack(spacing: 0) {
                action("Copy", "doc.on.doc", hint: "Copy together, in the order chosen (⌘C)") { Task { await model.copyMarked() } }
                Menu {
                    Section("Copy Joined With") {
                        ForEach(CardSeparator.allCases) { separator in
                            Button(separator.displayName) { Task { await model.copyMarked(separator: separator) } }
                        }
                    }
                } label: { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 16)
                    .accessibilityLabel("Copy joined with").kopiTooltip("What stands between the texts")
            }
            action("Queue", "list.number", hint: "Paste one after another (⌘L)") { model.queueForPasting(ids) }
            action("Pin", "pin", hint: "Pin or unpin (⌘P)") { Task { await model.togglePins(ids) } }
            FolderMenu(model: model, itemIDs: ids, isCollected: model.isShowingCollection, title: "Folder")
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .font(.system(size: 11, weight: .medium))
                .fixedSize()
                .padding(.horizontal, 6)
            if model.canCompareMarked {
                action("Compare", "arrow.left.arrow.right", hint: "Show the differences") { Task { await model.compareMarked() } }
            }
            action("Export…", "square.and.arrow.up", hint: "Save as files") { model.exportCards(ids) }
            action("Delete", "trash", hint: "Delete (⌘⌫)") { Task { await model.delete(ids) } }
            Spacer(minLength: 4)
            // This bar is where messages otherwise appear.
            if let status = model.statusMessage, status.isError {
                Label(status.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.orange).truncationMode(.tail).kopiTooltip(status.text)
            }
            Button { model.marks.clear() } label: { Image(systemName: "xmark") }
                .buttonStyle(KopiIconButtonStyle(size: 20))
                .accessibilityLabel("Clear selection").kopiTooltip("Clear selection (Esc)")
        }
        .lineLimit(1)
        .padding(.horizontal, KopiTheme.contentPadding + 2)
        .padding(.vertical, 4)
        .background(KopiTheme.accentWash)
    }

    private func action(_ title: String, _ symbol: String, hint: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(KopiPressStyle())
        .fixedSize()
        .kopiTooltip(hint)
    }
}

/// Cards waiting to be pasted, in the footer.
struct PasteQueueBadge: View {
    @ObservedObject var model: PasteQueueModel
    var open: () -> Void = {}

    var body: some View {
        if model.queue.isActive {
            HStack(spacing: 5) {
                Button(action: open) {
                    HStack(spacing: 5) {
                        Image(systemName: "list.number").font(.system(size: 10, weight: .semibold))
                        Text(model.queue.isEmpty ? "Collecting copies" : "\(model.queue.entries.count) to paste")
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(KopiPressStyle())
                .kopiTooltip("Show the paste queue")
                Button { model.clear() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                    .buttonStyle(KopiPressStyle())
                    .accessibilityLabel("Empty the paste queue").kopiTooltip("Empty the paste queue")
            }
            .foregroundStyle(KopiTheme.accent)
            .fixedSize()
        }
    }
}
