import AppKit
import Foundation
import ImageIO
import KopiCore

/// Bounded card previews. Each card observes its own entry, so loading a thumbnail
/// does not invalidate the entire grid. The renderer's cache alone cannot bound
/// memory while the UI also retains every image it has ever requested.
@MainActor
final class PreviewStore {
    enum Payload {
        case image(CGImage, pixelSize: CGSize)
        case richText(RichTextDocument)
        case code(CodeExcerpt)

        var byteCost: Int {
            switch self {
            case .image(let image, _): image.bytesPerRow * image.height
            case .richText(let document): document.runs.reduce(0) { $0 + $1.text.utf8.count * 4 + 64 } + (document.preservedRTF?.count ?? 0) + (document.preservedHTML?.utf8.count ?? 0)
            case .code(let excerpt): excerpt.text.utf8.count + excerpt.highlight.tokens.count * 64
            }
        }
    }

    final class Entry: ObservableObject {
        @Published fileprivate(set) var payload: Payload?
        fileprivate var pixelSizeLimit = 0
        fileprivate var fingerprint: ContentFingerprint?
        /// The beginning of a formatted text, ready to be drawn on its card.
        fileprivate(set) var cardText: RichCardText?
        /// The text has blanks to fill in, maybe further down than the card shows.
        fileprivate(set) var hasBlanks = false
        /// Only the beginning of a long formatted text was read, which is all a card shows.
        fileprivate(set) var isBeginning = false

        var image: CGImage? {
            if case .image(let image, _)? = payload { return image }
            return nil
        }

        var richText: RichTextDocument? {
            if case .richText(let document)? = payload { return document }
            return nil
        }

        var code: CodeExcerpt? {
            if case .code(let excerpt)? = payload { return excerpt }
            return nil
        }
    }

    private struct Request {
        let token: UUID
        let fingerprint: ContentFingerprint
        let pixelSizeLimit: Int
        let isWhole: Bool
    }

    private let store: HistoryStore
    private let processor: CaptureProcessor
    private let code: CodeHighlightService
    private let entryLimit: Int
    private let byteLimit: Int
    private var entries: [ClipboardItemID: Entry] = [:]
    /// Evicted entries a card still holds. Scrolling back to that card has to fill the
    /// entry it observes; a new one would leave the card blank.
    private var evicted: [ClipboardItemID: WeakEntry] = [:]
    private struct WeakEntry { weak var entry: Entry? }
    private var order: [ClipboardItemID] = []
    private var inFlight: [ClipboardItemID: Request] = [:]

    init(
        store: HistoryStore,
        processor: CaptureProcessor,
        code: CodeHighlightService = CodeHighlightService(),
        entryLimit: Int = 120,
        byteLimit: Int = 32 * 1024 * 1024
    ) {
        self.store = store
        self.processor = processor
        self.code = code
        self.entryLimit = max(1, entryLimit)
        self.byteLimit = max(0, byteLimit)
    }

    var cachedEntryCount: Int { entries.count }
    var cachedByteCount: Int { entries.values.reduce(0) { $0 + ($1.payload?.byteCost ?? 0) } }

    func entry(for itemID: ClipboardItemID) -> Entry {
        if let entry = entries[itemID] {
            touch(itemID)
            return entry
        }
        let entry = evicted.removeValue(forKey: itemID)?.entry ?? Entry()
        entries[itemID] = entry
        touch(itemID)
        return entry
    }

    func invalidate(_ itemID: ClipboardItemID) {
        inFlight[itemID] = nil
        entries[itemID]?.fingerprint = nil
        entries[itemID]?.pixelSizeLimit = 0
        entries[itemID]?.cardText = nil
        entries[itemID]?.payload = nil
    }

    /// - Parameter isWhole: Reads all of a formatted text, for a preview that shows all of it.
    func load(_ item: ClipboardItemSummary, maxPixelSize: Int = 320, isWhole: Bool = false) async {
        let entry = entry(for: item.id)
        let requiredSize = item.kind == .image ? max(1, maxPixelSize) : 0
        guard entry.fingerprint != item.fingerprint || entry.pixelSizeLimit < requiredSize || (isWhole && entry.isBeginning) else { return }
        if let running = inFlight[item.id], running.fingerprint == item.fingerprint,
           running.pixelSizeLimit >= requiredSize, running.isWhole || !isWhole { return }
        let token = UUID()
        inFlight[item.id] = Request(token: token, fingerprint: item.fingerprint, pixelSizeLimit: requiredSize, isWhole: isWhole)
        defer {
            if inFlight[item.id]?.token == token { inFlight[item.id] = nil }
            trim()
        }

        let payload: Payload?
        var cardText: RichCardText?, isBeginning = false
        switch item.kind {
        case .image:
            payload = await imagePayload(for: item.id, maxPixelSize: maxPixelSize)
        case .richText:
            (payload, isBeginning) = await richTextPayload(for: item.id, isWhole: isWhole)
            if case .richText(let document)? = payload {
                cardText = await Task.detached(priority: .userInitiated) { RichCardText(document) }.value
            }
        case .text:
            let beginning = (try? await store.beginning(of: item.id, limit: CodeDetector.maximumAnalyzedLength)) ?? item.excerpt
            payload = await code.excerpt(of: beginning, sourceApp: item.sourceApp).map(Payload.code)
        case .link, .files:
            payload = nil
        }
        let hasBlanks = await textHasBlanks(item)
        guard !Task.isCancelled, inFlight[item.id]?.token == token,
              entries[item.id] === entry else { return }
        // A retry must remain possible if an image/record failed to load.
        guard payload != nil || item.kind == .text || item.kind == .link || item.kind == .files else { return }
        entry.hasBlanks = hasBlanks
        entry.isBeginning = isBeginning
        entry.cardText = cardText
        entry.payload = payload
        entry.fingerprint = item.fingerprint
        entry.pixelSizeLimit = requiredSize
        touch(item.id)
    }

    /// Only a snippet of the collection is worth reading past its beginning for this.
    private func textHasBlanks(_ item: ClipboardItemSummary) async -> Bool {
        guard item.kind == .text || item.kind == .richText else { return false }
        if item.excerpt.contains("{{") { return true }
        guard item.isCollection, item.excerpt.hasSuffix("…"), let detail = try? await store.detail(for: item.id) else { return false }
        return detail.pasteableText.flatMap(SnippetTemplate.init) != nil
    }

    func largeImage(for item: ClipboardItemSummary, maxPixelSize: Int = 1600) async -> CGImage? {
        guard item.kind == .image,
              case .image(let image, _)? = await imagePayload(for: item.id, maxPixelSize: maxPixelSize)
        else { return nil }
        return image
    }

    /// What there is to know about a card besides its content: the length of a text, or the size of a
    /// picture and of copied files.
    func facts(about detail: ClipboardItemDetail, code: CodeLanguage? = nil) async -> String? {
        let assets = store.assetStore
        return await Task.detached(priority: .userInitiated) { () -> String? in
            switch detail.summary.kind {
            case .text, .richText:
                guard let text = detail.plainText, !text.isEmpty else { return nil }
                return [code?.displayName, TextFacts(text).description()].compactMap { $0 }.joined(separator: " · ")
            case .image:
                guard let image = detail.representations.first(where: { $0.kind.isImage }), let asset = image.asset else { return nil }
                let size = CGImageSourceCreateWithURL(assets.fileURL(for: asset) as CFURL, nil)
                    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                    .flatMap { properties -> String? in
                        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
                        // Photographs may be stored lying on their side.
                        let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) > 4
                        return isTurned ? "\(height) × \(width)" : "\(width) × \(height)"
                    }
                return [size, image.kind.fileExtension?.uppercased(), asset.byteCount.formatted(.byteCount(style: .file))].compactMap { $0 }.joined(separator: " · ")
            case .files:
                let sizes = detail.fileReferences.compactMap(\.byteSize)
                guard sizes.count == detail.fileReferences.count, !sizes.isEmpty else { return nil }
                return sizes.reduce(0, +).formatted(.byteCount(style: .file))
            case .link:
                return nil
            }
        }.value
    }

    func codeHighlight(for item: ClipboardItemSummary, text: String) async -> CodeHighlight? {
        await code.highlight(text: text, sourceApp: item.sourceApp)
    }

    func image(for itemID: ClipboardItemID) -> CGImage? { entries[itemID]?.image }
    func richText(for itemID: ClipboardItemID) -> RichTextDocument? { entries[itemID]?.richText }
    func code(for itemID: ClipboardItemID) -> CodeExcerpt? { entries[itemID]?.code }

    private func touch(_ itemID: ClipboardItemID) {
        order.removeAll { $0 == itemID }
        order.append(itemID)
    }

    /// Lets go of everything no card on screen is showing.
    func releaseUnused() {
        for (itemID, entry) in entries { evicted[itemID] = WeakEntry(entry: entry) }
        entries = [:]
        order = []
        evicted = evicted.filter { $0.value.entry != nil }
        // What a card still holds stays complete, and is found again by its next look-up.
        for (itemID, held) in evicted {
            guard let entry = held.entry, entry.payload != nil else { continue }
            entries[itemID] = entry
            order.append(itemID)
            evicted[itemID] = nil
        }
    }

    private func trim() {
        while entries.count > entryLimit || cachedByteCount > byteLimit {
            guard let oldest = order.first else { break }
            // A single oversized preview is not retained either.
            order.removeFirst()
            if let entry = entries.removeValue(forKey: oldest) {
                entry.cardText = nil
                entry.payload = nil
                entry.fingerprint = nil
                entry.pixelSizeLimit = 0
                evicted[oldest] = WeakEntry(entry: entry)
            }
            inFlight[oldest] = nil
        }
        if evicted.count > entryLimit { evicted = evicted.filter { $0.value.entry != nil } }
    }

    private func imagePayload(for itemID: ClipboardItemID, maxPixelSize: Int) async -> Payload? {
        guard let detail = try? await store.detail(for: itemID),
              let reference = detail.representations.first(where: { $0.kind.isImage })?.asset,
              let thumbnail = try? await processor.thumbnail(for: reference, maxPixelSize: maxPixelSize)
        else { return nil }
        return .image(thumbnail.cgImage, pixelSize: thumbnail.pixelSize)
    }

    private func richTextPayload(for itemID: ClipboardItemID, isWhole: Bool) async -> (payload: Payload?, isBeginning: Bool) {
        guard let detail = try? await store.detail(for: itemID) else { return (nil, false) }
        if let data = detail.representation(.rtf)?.data {
            // Reading RTF does not need the main thread, and doing it there made scrolling
            // through formatted cards stutter. Only HTML has to be imported on it.
            let document = await Task.detached(priority: .userInitiated) { RichTextCoding.document(fromRTF: data) }.value
            if let document { return (.richText(document), false) }
        }
        if let html = detail.representation(.html)?.text {
            // A long page held the panel up for a tenth of a second when its card came into view.
            let beginning = isWhole ? nil : PlainTextExtraction.beginning(ofHTML: html, length: RichCardText.characterLimit * 4)
            if let document = RichTextCoding.document(fromHTML: beginning ?? html) { return (.richText(document), beginning != nil) }
        }
        return (detail.plainText.map { .richText(RichTextDocument(plainText: $0)) }, false)
    }
}
