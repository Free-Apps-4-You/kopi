import Foundation
import KopiCore

/// A text with blanks, while they are being filled in.
struct TemplateDraft: Identifiable {
    let itemID: ClipboardItemID
    let title: String
    let template: SnippetTemplate
    /// The formatted text the blanks are in, which keeps its formatting.
    var document: RichTextDocument?
    let clipboard: String?
    /// The card was chosen to be pasted, and is once it is filled in.
    var pastes = false
    var values: [String: String] = [:]
    var id: ClipboardItemID { itemID }

    /// Something was typed that is not just the suggestion.
    var hasChanges: Bool { template.fields.contains { (values[$0.name] ?? "") != $0.suggestion } }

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
    /// What a card with blanks needs before it can be copied, or `nil` for one without any.
    func template(of itemID: ClipboardItemID) async -> TemplateDraft? {
        guard let detail = await detail(for: itemID) else { return nil }
        let document = detail.summary.kind == .richText ? storedRichText(of: detail) : nil
        // The positions of the blanks have to be those of the text that is filled in.
        guard let text = document.map({ RichTextCoding.attributedString(from: $0).string }) ?? detail.pasteableText,
              let template = SnippetTemplate(text) else { return nil }
        let clipboard = template.usesClipboard ? await service.currentText() : nil
        return TemplateDraft(itemID: itemID, title: detail.summary.displayTitle, template: template, document: document, clipboard: clipboard,
                             values: Dictionary(uniqueKeysWithValues: template.fields.map { ($0.name, $0.suggestion) }))
    }

    /// The same for a snippet that is about to be used. Braces in an ordinary copy are more likely
    /// code than blanks, so only collected cards ask by themselves.
    func snippet(of itemID: ClipboardItemID) async -> TemplateDraft? {
        guard let card = (try? await store.summary(for: itemID)) ?? nil, card.isCollection, card.kind == .text || card.kind == .richText else { return nil }
        return await template(of: itemID)
    }

    /// Asks for what a template needs. One that fills itself in is copied right away.
    func fillTemplate(_ itemID: ClipboardItemID) async {
        guard let draft = await template(of: itemID) else {
            showStatus("This card has no blanks such as {{name}} to fill in")
            return
        }
        await fill(draft)
    }

    func fill(_ draft: TemplateDraft) async {
        guard !draft.template.fields.isEmpty else {
            await copyTemplate(draft)
            return
        }
        closePreview()
        // It would be covered by these, which hold nothing that could be lost.
        showsPasteQueue = false
        showsRecentlyDeleted = false
        var draft = draft
        // What was filled in before somebody went to fetch the rest is still there, also when the
        // snippet is chosen on the wheel or in the menu bar this time.
        if let begun = templateDraft, begun.itemID == draft.itemID, begun.hasChanges {
            draft.values.merge(begun.values.filter { draft.values[$0.key] != nil }) { $1 }
        }
        templateDraft = draft
    }

    /// Puts the finished text on the clipboard, with the formatting the card has.
    func write(_ draft: TemplateDraft) async throws {
        if let document = draft.document {
            let replacements = draft.template.replacements(with: draft.values, clipboard: draft.clipboard)
            _ = try await service.copyRichTextToPasteboard(RichTextCoding.document(document, replacing: replacements))
        } else {
            _ = try await service.copyPlainTextToPasteboard(draft.result)
        }
    }

    func copyTemplate(_ draft: TemplateDraft) async {
        do {
            try await write(draft)
            templateDraft = nil
            if draft.pastes {
                onPasteRequested?()
                return
            }
            markCopied(draft.itemID)
            didCopy("Filled in and copied")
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
            didCopy("Copied as formatted text")
        } catch {
            report(error: error)
        }
    }

    /// Copies a picture in another format or size.
    func copyImage(_ itemID: ClipboardItemID, as conversion: ImageConversion) async {
        let opening = openingToken, asked = await service.copyRequest()
        guard let asset = await detail(for: itemID)?.representations.first(where: { $0.kind.isImage })?.asset else { return }
        do {
            let converted = try await conversion.convert(imageAt: assetFileURL(for: asset))
            _ = try await service.copyImageToPasteboard(converted.data, kind: converted.kind, asked: asked)
            markCopied(itemID)
            didCopy("Copied: \(conversion.displayName)", askedIn: opening)
        } catch {
            report(error: error)
        }
    }
}
