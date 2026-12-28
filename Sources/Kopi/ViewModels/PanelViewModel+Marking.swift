import AppKit
import KopiCore

/// Two cards held against each other.
struct ComparisonState: Identifiable {
    let id = UUID()
    let firstTitle: String
    let secondTitle: String
    let result: TextComparison
    let rows: [TextComparison.Row]
}

/// Small windows on top of the cards, one at a time.
extension PanelViewModel {
    var hasSheet: Bool {
        let hasForm = folderDraft != nil || templateDraft != nil, hasPage = comparison != nil || qrCode != nil
        return showsRecentlyDeleted || showsPasteQueue || hasForm || hasPage
    }

    /// Whether the one on top has fields to type into.
    var sheetTakesText: Bool { !showsPasteQueue && !showsRecentlyDeleted && (folderDraft != nil || templateDraft != nil) }

    /// Closes the one on top. The queue and the deleted cards can be asked for in the menu bar while a
    /// form that was begun is kept, and are shown above it then.
    func closeSheet() {
        if showsPasteQueue { showsPasteQueue = false }
        else if showsRecentlyDeleted { showsRecentlyDeleted = false }
        else if folderDraft != nil { folderDraft = nil }
        else if templateDraft != nil { templateDraft = nil }
        else if comparison != nil { comparison = nil }
        else { qrCode = nil }
    }

    func openPasteQueue() {
        requestLeavingEditor { [weak self] in
            self?.closePreview()
            self?.showsPasteQueue = true
        }
    }

    /// Shows the text or the address of a card as a QR code.
    func showQRCode(of itemID: ClipboardItemID) async {
        guard let text = await detail(for: itemID)?.pasteableText, QRCode.canShow(text), let image = QRCode.image(for: text) else {
            showStatus("This text is too long for a QR code")
            return
        }
        closePreview()
        qrCode = QRCodeState(text: text, image: image)
    }

    func copyQRCode(_ code: QRCodeState) async {
        let bitmap = NSBitmapImageRep(cgImage: code.image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        do {
            _ = try await service.copyImageToPasteboard(data, kind: .png)
            qrCode = nil
            didCopy("QR code copied")
        } catch {
            report(error: error)
        }
    }

    func openRecentlyDeleted() {
        requestLeavingEditor { [weak self] in
            guard let self else { return }
            self.closePreview()
            self.showsRecentlyDeleted = true
            Task { await self.recentlyDeleted.load() }
        }
    }
}

/// Handling several cards at once.
extension PanelViewModel {
    /// The cards a command is about: all that were chosen, otherwise the one on show.
    var commandTargets: [ClipboardItemID] {
        marks.isEmpty || preview != nil ? [pasteTarget].compactMap { $0 } : marks.itemIDs
    }

    func toggleMark(_ itemID: ClipboardItemID) {
        marks.toggle(itemID)
        selectForPaste(itemID)
    }

    func extendMarks(to itemID: ClipboardItemID) {
        marks.extend(to: itemID, from: pasteTarget, in: visibleCards.map(\.id))
        selectForPaste(itemID)
    }

    /// ⇧ with an arrow key: the selection moves and takes the cards on its way along.
    func extendMarks(_ direction: GridDirection) {
        guard let start = pasteTarget else { return }
        moveSelection(direction)
        guard let end = pasteTarget else { return }
        marks.extend(to: end, from: start, in: visibleCards.map(\.id))
    }

    func markAll() { marks.markAll(visibleCards.map(\.id)) }

    /// Copies the chosen cards together, and has them pasted if that is wanted and all of them are there.
    func copyMarked(separator: CardSeparator = .line, pastes: Bool = false) async {
        let ids = marks.itemIDs
        guard !ids.isEmpty else { return }
        do {
            let copy = try await service.copyCards(ids, separator: separator.text)
            marks.clear()
            if pastes, copy.isComplete { onPasteRequested?() } else { didCopy(copy) }
        } catch {
            report(error: error)
        }
    }

    func queueForPasting(_ itemIDs: [ClipboardItemID]) {
        guard !itemIDs.isEmpty else { return }
        pasteQueue.add(itemIDs)
        marks.clear()
        let count = pasteQueue.queue.entries.count
        showStatus("\(count) in the paste queue. \(settings.settings.pasteQueueHotkey.displayString) pastes them in turn")
    }

    /// Pins all of them, or unpins them when every one is pinned already.
    func togglePins(_ itemIDs: [ClipboardItemID]) async {
        let cards = itemIDs.compactMap(summary(for:)).filter { !$0.isCollection }
        guard !cards.isEmpty else {
            showStatus("Collected cards are kept already")
            return
        }
        let pinning = !cards.allSatisfy(\.isPinned)
        var failure: (any Error)?
        var changed = 0
        for card in cards where card.isPinned != pinning {
            do { _ = try await store.setPinned(pinning, for: card.id); changed += 1 } catch { failure = error }
        }
        marks.clear()
        await reloadAll()
        if let failure { report(error: failure) }
        else { showStatus("\(pinning ? "Pinned" : "Unpinned") \(changed) card\(changed == 1 ? "" : "s")") }
    }

    var canCompareMarked: Bool {
        marks.count == 2 && marks.itemIDs.allSatisfy { id in
            guard let kind = summary(for: id)?.kind else { return false }
            return kind == .text || kind == .richText || kind == .link
        }
    }

    func compareMarked() async {
        let ids = marks.itemIDs
        guard ids.count == 2, let first = await detail(for: ids[0]), let second = await detail(for: ids[1]),
              let old = first.pasteableText, let new = second.pasteableText else { return }
        let (result, rows) = await Task.detached(priority: .userInitiated) {
            let result = TextComparison(old, new)
            return (result, result.rows())
        }.value
        comparison = ComparisonState(firstTitle: first.summary.displayTitle, secondTitle: second.summary.displayTitle, result: result, rows: rows)
    }

    func exportCards(_ itemIDs: [ClipboardItemID]) {
        guard !itemIDs.isEmpty, let window = NSApp.keyWindow else { return }
        let picker = NSOpenPanel()
        picker.title = "Export Cards"
        picker.message = itemIDs.count == 1 ? "Choose where to save this card." : "Choose where to save \(itemIDs.count) cards."
        picker.prompt = "Export"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let directory = picker.url, let self else { return }
            Task { await self.export(itemIDs, to: directory) }
        }
    }

    func export(_ itemIDs: [ClipboardItemID], to directory: URL) async {
        let report = await CardExport.write(itemIDs, from: store, to: directory)
        marks.clear()
        let written = "Exported \(report.writtenCount) card\(report.writtenCount == 1 ? "" : "s")"
        showStatus(report.failedCount == 0 ? written : "\(written). \(report.failedCount) could not be saved", isError: report.failedCount > 0)
    }
}
