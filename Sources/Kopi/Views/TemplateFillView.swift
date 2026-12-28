import SwiftUI
import KopiCore

/// Asks for the blanks of a text and shows what it becomes.
struct TemplateFillView: View {
    @ObservedObject var model: PanelViewModel
    /// Handed over, so it is still there while the closed view is on its way out.
    let draft: TemplateDraft
    @FocusState private var focusedField: String?

    var body: some View {
        SheetFrame(width: 480, close: { model.templateDraft = nil }) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Fill In").font(.system(size: 15, weight: .semibold))
                    Text(draft.title).font(.system(size: 11)).foregroundStyle(KopiTheme.secondaryText).lineLimit(1)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(draft.template.fields) { field in
                            HStack(spacing: 10) {
                                Text(field.name).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(width: 110, alignment: .trailing)
                                TextField(field.suggestion.isEmpty ? "Value" : field.suggestion, text: value(of: field))
                                    .textFieldStyle(.plain).font(.system(size: 12))
                                    .focused($focusedField, equals: field.id)
                                    .onSubmit { advance(from: field) }
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .kopiInputSurface(isFocused: focusedField == field.id)
                                    .accessibilityLabel(field.name)
                            }
                        }
                    }.padding(1)
                }
                .frame(maxHeight: min(CGFloat(draft.template.fields.count) * 40, 160))
                ScrollView {
                    Text(draft.preview).font(.system(size: 12)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .frame(height: 96)
                .background(KopiTheme.insetSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                HStack {
                    Spacer()
                    Button("Cancel") { model.templateDraft = nil }.buttonStyle(KopiActionButtonStyle())
                    Button(draft.pastes ? "Paste" : "Copy") { Task { await model.copyTemplate(draft) } }
                        .buttonStyle(KopiActionButtonStyle(isPrimary: true))
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .startsTyping(in: draft.template.fields.first?.id, $focusedField)
        // Still open from the last time, with what was filled in already.
        .onChange(of: model.revealToken) { focusedField = draft.template.fields.first { (draft.values[$0.name] ?? "").isEmpty }?.id ?? draft.template.fields.first?.id }
    }

    private func value(of field: SnippetTemplate.Field) -> Binding<String> {
        Binding(get: { model.templateDraft?.values[field.name] ?? "" }, set: { model.templateDraft?.values[field.name] = $0 })
    }

    /// Return moves on to the next blank, and copies from the last one.
    private func advance(from field: SnippetTemplate.Field) {
        let fields = draft.template.fields
        guard let index = fields.firstIndex(of: field), index + 1 < fields.count else {
            if let draft = model.templateDraft { Task { await model.copyTemplate(draft) } }
            return
        }
        focusedField = fields[index + 1].id
    }
}
