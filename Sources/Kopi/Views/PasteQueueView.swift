import SwiftUI
import KopiCore

/// The cards waiting to be pasted, to put them in another order or take one out.
struct PasteQueueView: View {
    @ObservedObject var model: PasteQueueModel
    let shortcut: String
    let close: () -> Void

    var body: some View {
        SheetFrame(width: 500, height: 380, close: close) {
            VStack(alignment: .leading, spacing: 10) {
                PreviewCloseBar(close: close)
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Paste Queue").font(.system(size: 15, weight: .semibold))
                        Text(model.queue.collectsCopies ? "Everything you copy joins the queue. \(shortcut) pastes the next card."
                             : "\(shortcut) pastes the next card.")
                            .font(.system(size: 11)).foregroundStyle(KopiTheme.secondaryText)
                    }
                    Spacer()
                    if model.queue.entries.count > 1 {
                        Button("Reverse") { model.reverse() }.buttonStyle(KopiActionButtonStyle()).kopiTooltip("The last one first")
                    }
                    if !model.queue.isEmpty { Button("Empty") { model.clear() }.buttonStyle(KopiActionButtonStyle()) }
                }
                if model.queue.isEmpty {
                    StatePanel(symbol: "list.number", title: "Nothing waiting", message: "Add cards with ⌘L, or copy them while Kopi collects copies.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(Array(model.queue.entries.enumerated()), id: \.element.id) { index, entry in row(entry, at: index) }
                        }
                        .padding(1)
                    }
                }
            }
        }
        .task(id: model.queue.entries) { await model.loadCards() }
    }

    private func row(_ entry: PasteQueue.Entry, at index: Int) -> some View {
        QueueRow(position: index + 1, card: model.cards[entry.itemID], isFirst: index == 0, isLast: index == model.queue.entries.count - 1,
                 move: { model.move(entry.id, by: $0) }, remove: { model.remove(entry.id) })
    }
}

private struct QueueRow: View {
    let position: Int
    let card: ClipboardItemSummary?
    let isFirst: Bool
    let isLast: Bool
    let move: (Int) -> Void
    let remove: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 10) {
            Text("\(position)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .foregroundStyle(isFirst ? KopiTheme.accent : KopiTheme.secondaryText).frame(width: 22, alignment: .trailing)
            Image(systemName: card.map { KindBadge.symbol(for: $0.kind) } ?? "questionmark")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(KopiTheme.accent).frame(width: 18)
            Text(card?.displayTitle ?? "…").font(.system(size: 12, weight: .medium)).lineLimit(1)
            Spacer(minLength: 8)
            Button { move(-1) } label: { Image(systemName: "chevron.up") }
                .disabled(isFirst).accessibilityLabel("Move up").kopiTooltip("Earlier")
            Button { move(1) } label: { Image(systemName: "chevron.down") }
                .disabled(isLast).accessibilityLabel("Move down").kopiTooltip("Later")
            Button(action: remove) { Image(systemName: "xmark") }
                .accessibilityLabel("Take out of the queue").kopiTooltip("Take out of the queue")
        }
        .buttonStyle(KopiIconButtonStyle(size: 22))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(isFirst ? KopiTheme.accentWash : KopiTheme.cardSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 1))
    }
}
