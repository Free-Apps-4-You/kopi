import SwiftUI
import KopiCore

/// Deleted cards, to bring back or to remove for good.
struct RecentlyDeletedView: View {
    @ObservedObject var model: RecentlyDeletedModel
    let retention: DeletedCardRetention
    let close: () -> Void
    @StateObject private var isConfirming = PanelState(false)
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        SheetFrame(width: 560, height: 400, close: close) {
            VStack(alignment: .leading, spacing: 10) {
                PreviewCloseBar(close: close)
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Recently Deleted").font(.system(size: 15, weight: .semibold))
                        Text(explanation).font(.system(size: 11)).foregroundStyle(KopiTheme.secondaryText)
                    }
                    Spacer()
                    if !model.items.isEmpty {
                        Button("Delete All…") { isConfirming.value = true }.buttonStyle(KopiActionButtonStyle()).disabled(model.isBusy)
                    }
                }
                if let message = model.message {
                    Text(message).font(.system(size: 11)).foregroundStyle(.orange)
                }
                if model.items.isEmpty {
                    StatePanel(symbol: "trash", title: "Nothing here", message: "Cards you delete wait here in case you want them back.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) { ForEach(model.items) { row($0) } }.padding(1)
                    }
                }
            }
        }
        .alert("Delete \(model.totalCount) card\(model.totalCount == 1 ? "" : "s") for good?", isPresented: $isConfirming.value) {
            Button("Delete", role: .destructive) { Task { await model.empty() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("They cannot be brought back after this.") }
        .task { await model.load() }
    }

    private var explanation: String {
        let rule = retention == .none ? "Cards are only kept for a moment. You can change this in Settings → History."
            : "Cards stay here for \(retention.displayName), then they are removed for good."
        return model.totalCount > model.items.count ? "\(rule) These are the last \(model.items.count) of \(model.totalCount.formatted())." : rule
    }

    private func row(_ item: DeletedClipboardItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: KindBadge.symbol(for: item.summary.kind))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(KopiTheme.accent)
                .frame(width: 26, height: 26)
                .background(KopiTheme.accentWash, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.summary.displayTitle).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text("Deleted \(CardTimestamp.description(for: item.deletedAt).lowercased())\(item.summary.isPinned ? " · was pinned" : "")")
                    .font(.system(size: 10.5)).foregroundStyle(KopiTheme.secondaryText)
            }
            Spacer(minLength: 8)
            Button("Restore") { Task { await model.restore([item.id]) } }.buttonStyle(KopiActionButtonStyle())
            Button { Task { await model.removeForGood([item.id]) } } label: { Image(systemName: "trash") }
                .buttonStyle(KopiIconButtonStyle()).accessibilityLabel("Delete for good").kopiTooltip("Delete for good")
        }
        .disabled(model.isBusy)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(KopiTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 1))
    }
}
