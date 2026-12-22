import SwiftUI
import KopiCore

/// Markdown beside what it turns into.
struct MarkdownEditorView: View {
    @Binding var text: String
    @StateObject private var preview = PanelState(RichTextDocument(plainText: ""))

    var body: some View {
        HStack(spacing: 10) {
            PlainTextEditorView(text: $text)
                .kopiInputSurface()
                .accessibilityLabel("Markdown")
            ScrollView {
                if preview.value.isEmpty {
                    Text("# Heading\n**bold**, *italic*, `code`\n- list\n- [ ] to do\n[link](https://example.com)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    RichTextPreviewView(document: preview.value)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(KopiTheme.cardSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityLabel("Preview")
        }
        // Rendered once typing rests: it goes through the system's HTML import.
        .task(id: text) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            preview.value = text.isEmpty ? RichTextDocument(plainText: "")
                : RichTextCoding.document(fromHTML: MarkdownDocument.html(from: text)) ?? RichTextDocument(plainText: text)
        }
    }
}

/// A row of choices in Kopi's own colours. The system's segmented control takes the accent
/// colour of macOS instead.
struct KopiSegments<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    var symbol: ((Option) -> String)?
    let select: (Option) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button { select(option) } label: {
                    HStack(spacing: 5) {
                        if let symbol { Image(systemName: symbol(option)).font(.system(size: 10.5, weight: .medium)) }
                        Text(title(option)).font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? KopiTheme.accent : KopiTheme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(isSelected ? KopiTheme.accent.opacity(contrast == .increased ? 0.24 : 0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(KopiPressStyle())
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(KopiTheme.insetSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(KopiTheme.border(contrast: contrast), lineWidth: 1))
    }
}
