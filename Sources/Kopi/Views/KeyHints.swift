import SwiftUI

/// What the bottom of the panel tells about the keyboard.
enum PanelHints: Equatable {
    case keys([KeyHint])
    case note(String)
}

struct KeyHint: Equatable, Identifiable {
    let keys: String
    let label: String
    var id: String { label }

    init(_ keys: String, _ label: String) {
        self.keys = keys
        self.label = label
    }
}

/// Shortcuts as key caps, the most useful first. As many are shown as there is room for,
/// instead of cutting the last one off.
struct KeyHintBar: View, Equatable {
    let hints: [KeyHint]

    var body: some View {
        FittingRow(spacing: 12) {
            ForEach(hints) { hint in
                HStack(spacing: 5) {
                    KeyCap(keys: hint.keys)
                    Text(hint.label)
                        .font(.system(size: 11))
                        .foregroundStyle(KopiTheme.secondaryText)
                }
                .fixedSize()
            }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hints.map { "\($0.label): \($0.keys)" }.joined(separator: ", "))
    }
}

/// A row that leaves out what does not fit any more, from the end.
struct FittingRow: Layout {
    let spacing: CGFloat

    /// How many items of the given widths fit into `width`.
    static func count(of widths: [CGFloat], fitting width: CGFloat, spacing: CGFloat) -> Int {
        var used: CGFloat = 0
        for (index, item) in widths.enumerated() {
            used += item + (index > 0 ? spacing : 0)
            if used > width { return index }
        }
        return widths.count
    }

    func makeCache(subviews: Subviews) -> [CGSize] { subviews.map { $0.sizeThatFits(.unspecified) } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let natural = cache.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, cache.count - 1))
        return CGSize(width: min(natural, proposal.width ?? natural), height: cache.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        let shown = Self.count(of: cache.map(\.width), fitting: bounds.width + 0.5, spacing: spacing)
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            // What is left out still has to be placed somewhere: beyond the clipped edge.
            let isShown = index < shown
            subview.place(at: CGPoint(x: isShown ? x : bounds.maxX + 10_000, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            if isShown { x += cache[index].width + spacing }
        }
    }
}

struct KeyCap: View {
    let keys: String
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Text(keys)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary.opacity(0.85))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(contrast == .increased ? 0.16 : 0.07), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 0.5))
    }
}
