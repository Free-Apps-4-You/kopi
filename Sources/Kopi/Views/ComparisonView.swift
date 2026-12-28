import SwiftUI
import KopiCore

/// Two texts line by line: what only the first has, and what only the second has.
struct ComparisonView: View {
    let comparison: ComparisonState
    let close: () -> Void

    var body: some View {
        SheetFrame(width: 720, height: 430, close: close) {
            VStack(alignment: .leading, spacing: 10) {
                PreviewCloseBar(close: close)
                HStack(spacing: 14) {
                    legend("minus", comparison.firstTitle, count: comparison.result.removedCount, color: Self.removed)
                    legend("plus", comparison.secondTitle, count: comparison.result.addedCount, color: Self.added)
                    Spacer(minLength: 0)
                }
                if comparison.result.isIdentical {
                    StatePanel(symbol: "equal", title: "No differences", message: "Both cards contain the same text.")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(comparison.rows) { row in
                                switch row {
                                case .line(let content): line(content)
                                case .equalLines(let count, _): equalLines(count)
                                }
                            }
                        }
                        .textSelection(.enabled)
                    }
                    .background(KopiTheme.insetSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                if comparison.result.isCut {
                    Text("The texts differ in more than \(TextComparison.lineLimit.formatted()) lines. Only the first of them are shown.")
                        .font(.system(size: 11)).foregroundStyle(KopiTheme.secondaryText)
                }
            }
        }
    }

    private static let removed = ClipFolder.Tint.red.color
    private static let added = ClipFolder.Tint.green.color

    private func legend(_ symbol: String, _ title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "\(symbol).square.fill").foregroundStyle(color)
            Text(title).lineLimit(1).truncationMode(.tail)
            Text("\(count)").monospacedDigit().foregroundStyle(KopiTheme.secondaryText)
        }
        .font(.system(size: 12, weight: .medium))
        .frame(maxWidth: 300, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func equalLines(_ count: Int) -> some View {
        Text("\(count.formatted()) equal lines")
            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(KopiTheme.secondaryText)
            .frame(maxWidth: .infinity).padding(.vertical, 5)
            .background(KopiTheme.controlSurface.opacity(0.6))
    }

    private func line(_ line: TextComparison.Line) -> some View {
        let color: Color? = switch line.change { case .same: nil; case .removed: Self.removed; case .added: Self.added }
        // Marked with a sign as well: colour alone is not visible to everybody.
        let sign = switch line.change { case .same: " "; case .removed: "−"; case .added: "+" }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(sign).foregroundStyle(color ?? .clear).frame(width: 10)
            Text(line.text.isEmpty ? " " : line.text).foregroundStyle(color == nil ? KopiTheme.secondaryText : Color.primary)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.horizontal, 10).padding(.vertical, 2)
        .background((color ?? .clear).opacity(0.14))
    }
}
