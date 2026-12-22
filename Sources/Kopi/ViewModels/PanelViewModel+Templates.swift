import Foundation
import KopiCore

/// A text with blanks, while they are being filled in.
struct TemplateDraft: Identifiable {
    let itemID: ClipboardItemID
    let title: String
    let template: SnippetTemplate
    let clipboard: String?
    var values: [String: String] = [:]
    var id: ClipboardItemID { itemID }

    var result: String { template.filled(with: values, clipboard: clipboard) }

    /// The result so far, with the name of every blank that is still open.
    var preview: String {
        var shown = values
        for field in template.fields where (values[field.name] ?? "").isEmpty && field.suggestion.isEmpty { shown[field.name] = "‹\(field.name)›" }
        return template.filled(with: shown, clipboard: clipboard)
    }
}

/// Snippets such as `Hi {{name}}`.
extension PanelViewModel {
    /// Asks for what a template needs. One that fills itself in is copied right away.
    func fillTemplate(_ itemID: ClipboardItemID) async {
        guard let detail = await detail(for: itemID), let text = detail.pasteableText, let template = SnippetTemplate(text) else {
            showStatus("This card has no blanks such as {{name}} to fill in")
            return
        }
        let clipboard = template.usesClipboard ? await service.currentText() : nil
        let draft = TemplateDraft(itemID: itemID, title: detail.summary.displayTitle, template: template, clipboard: clipboard,
                                  values: Dictionary(uniqueKeysWithValues: template.fields.map { ($0.name, $0.suggestion) }))
        guard !template.fields.isEmpty else {
            await copyTemplate(draft)
            return
        }
        closePreview()
        templateDraft = draft
    }

    func copyTemplate(_ draft: TemplateDraft) async {
        do {
            _ = try await service.copyPlainTextToPasteboard(draft.result)
            templateDraft = nil
            markCopied(draft.itemID)
            showStatus("Filled in and copied")
        } catch {
            report(error: error)
        }
    }

    /// Copies Markdown as the formatted text it describes.
    func copyRenderedMarkdown(_ itemID: ClipboardItemID) async {
        guard let text = await detail(for: itemID)?.pasteableText,
              let document = RichTextCoding.document(fromHTML: MarkdownDocument.html(from: text)) else { return }
        do {
            _ = try await service.copyRichTextToPasteboard(document)
            markCopied(itemID)
            showStatus("Copied as formatted text")
        } catch {
            report(error: error)
        }
    }

    /// Copies a picture in another format or size.
    func copyImage(_ itemID: ClipboardItemID, as conversion: ImageConversion) async {
        guard let asset = await detail(for: itemID)?.representations.first(where: { $0.kind.isImage })?.asset else { return }
        do {
            let converted = try await conversion.convert(imageAt: assetFileURL(for: asset))
            _ = try await service.copyImageToPasteboard(converted.data, kind: converted.kind)
            markCopied(itemID)
            showStatus("Copied: \(conversion.displayName)")
        } catch {
            report(error: error)
        }
    }
}
