import AppKit
import Foundation
import Testing

@testable import Kopi
@testable import KopiCore

/// Cleared by an application that takes its time to fill it again.
private final class SlowPasteboard: PasteboardAccessing, @unchecked Sendable {
    var generation = 0
    var items: [PasteboardItemSnapshot] = []
    var changeCount: Int { generation }
    var isEmpty: Bool { items.isEmpty }
    func readSnapshot() throws -> PasteboardSnapshot { PasteboardSnapshot(changeCount: generation, items: items) }
    func write(_ request: PasteboardWriteRequest) throws -> Int { generation }
    func clear() -> Int { generation }
}

/// A real pasteboard with a name of its own, never the one of the person running the tests.
private final class PrivatePasteboard: PasteboardAccessing, @unchecked Sendable {
    let board = NSPasteboard.withUniqueName()
    private lazy var inner = NSPasteboardAccess(pasteboard: board)
    /// What the copying application does while Kopi reads.
    var duringRead: ((NSPasteboard) -> Void)?
    deinit { board.releaseGlobally() }

    var changeCount: Int { inner.changeCount }
    var isConfidential: Bool { inner.isConfidential }
    var isEmpty: Bool { inner.isEmpty }
    var offeredTypes: [String] { inner.offeredTypes }
    var isFromAnotherDevice: Bool { inner.isFromAnotherDevice }
    func readSnapshot() throws -> PasteboardSnapshot {
        let snapshot = try inner.readSnapshot()
        duringRead?(board)
        duringRead = nil
        return snapshot
    }
    func write(_ request: PasteboardWriteRequest) throws -> Int { try inner.write(request) }
    func clear() -> Int { inner.clear() }
}

/// Hands out its flavours when they are asked for, as spreadsheets do, and notes which were.
private final class LazyProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    let content: [String: Data]
    private let lock = NSLock()
    private var asked: [String] = []
    init(_ content: [String: Data]) { self.content = content }
    var requests: [String] { lock.withLock { asked } }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        lock.withLock { asked.append(type.rawValue) }
        item.setData(content[type.rawValue] ?? Data(), forType: type)
    }
}

@Suite("Review findings in capturing", .serialized)
struct ReviewCaptureTests {
    private func service(_ pasteboard: PrivatePasteboard, _ workspace: TempWorkspace, front: StubFrontmostApp = StubFrontmostApp(), excluding: Set<String> = []) async -> ClipboardService {
        let service = ClipboardService(store: workspace.store, pasteboard: pasteboard, processor: CaptureProcessor(assetStore: workspace.assetStore),
                                       lifecycle: ManualLifecycleObserver(), frontmostApp: front, ticker: ManualCaptureTicker(),
                                       excludedApplications: ExcludedApplications(bundleIdentifiers: excluding))
        await service.start()
        return service
    }
    private func texts(_ workspace: TempWorkspace) async throws -> [String] { try await workspace.store.page(HistoryQuery()).items.map(\.excerpt) }

    @Test("A copy is not lost when Kopi looks between clearing and filling the clipboard")
    func emptyInBetween() async throws {
        let workspace = try TempWorkspace(), pasteboard = PrivatePasteboard()
        let service = await service(pasteboard, workspace)
        pasteboard.board.clearContents()
        for _ in 0..<3 { await service.tick() }
        pasteboard.board.writeObjects(["the copy" as NSString])
        await service.tick()
        #expect(try await texts(workspace) == ["the copy"])

        // Somebody may just as well clear it for good, which is not looked at for ever.
        pasteboard.board.clearContents()
        for _ in 0..<12 { await service.tick() }
        #expect(await service.tick() == .unsupported(changeCount: pasteboard.changeCount))
        #expect(await service.tick() == .unchanged(changeCount: pasteboard.changeCount))
    }

    @Test("A password is not saved when the mark that says so arrives after the text")
    func lateMark() async throws {
        let workspace = try TempWorkspace(), pasteboard = PrivatePasteboard()
        let service = await service(pasteboard, workspace)
        pasteboard.board.clearContents()
        pasteboard.board.setString("hunter2", forType: .string)
        pasteboard.duringRead = { $0.setString("", forType: NSPasteboard.PasteboardType(ConfidentialPasteboardMarker.concealed)) }
        #expect(await service.tick() == .confidential(changeCount: pasteboard.changeCount))
        #expect(try await workspace.store.count() == 0)
        for marker in ["net.antelle.keeweb", "org.nspasteboard.TransientType"] {
            pasteboard.board.clearContents()
            pasteboard.board.setString("x", forType: .string)
            pasteboard.board.setString("", forType: NSPasteboard.PasteboardType(marker))
            await service.tick()
        }
        #expect(try await workspace.store.count() == 0)
    }

    @Test("Formatting that arrives after the text belongs to the copy")
    func lateFormatting() async throws {
        let workspace = try TempWorkspace(), pasteboard = PrivatePasteboard()
        let service = await service(pasteboard, workspace)
        pasteboard.board.clearContents()
        pasteboard.board.setString("hello", forType: .string)
        pasteboard.duringRead = { $0.setData(rtfData("hello", bold: true), forType: .rtf) }
        await service.tick()
        await service.tick()
        #expect(try await workspace.store.page(HistoryQuery()).items.map(\.kind) == [.richText])
    }

    @Test("The first of two quick copies is kept as well")
    func quickCopies() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        harness.pasteboard.copyText("first")
        async let first = harness.service.tick()
        _ = await first
        harness.pasteboard.copyText("second")
        await harness.service.tick()
        #expect(try await harness.workspace.store.count() == 2)
    }

    @Test("Only what is stored is asked for, and a picture that merely shows the text is not")
    func neededFlavours() async throws {
        let workspace = try TempWorkspace(), pasteboard = PrivatePasteboard()
        let service = await service(pasteboard, workspace)
        func copy(_ content: [String: Data]) -> LazyProvider {
            let provider = LazyProvider(content), item = NSPasteboardItem()
            item.setDataProvider(provider, forTypes: content.keys.sorted().map { NSPasteboard.PasteboardType($0) })
            pasteboard.board.clearContents()
            pasteboard.board.writeObjects([item])
            return provider
        }
        let cells = copy(["public.utf8-plain-text": Data("ID:4711".utf8), "public.html": Data("<table><tr><td>ID:4711</td></tr></table>".utf8), "public.png": pngData(), "public.tiff": pngData()])
        await service.tick()
        #expect(Set(cells.requests) == ["public.utf8-plain-text", "public.html"])
        #expect(try await texts(workspace) == ["ID:4711"])
        let picture = copy(["public.png": pngData(width: 9), "public.tiff": pngData(width: 9), "public.html": Data("<img src=\"https://example.com/a.png\">".utf8), "public.utf8-plain-text": Data("https://example.com/a.png".utf8)])
        let outcome = await service.tick()
        #expect(outcome.summary?.kind == .image && !picture.requests.contains("public.tiff"))
        withExtendedLifetime((cells, picture)) {}
    }

    @Test("Cells that look like an address are text", arguments: ["ID:4711", "C:\\Users", "Note:", "https://example.com/a", "a:b"])
    func cells(text: String) {
        let item = PasteboardItemSnapshot(flavours: [flavour(.plainText, text), flavour(.html, "<table><tr><td>\(text)</td></tr></table>")] + imageItem(pngData()).flavours)
        #expect(CaptureProcessor.kind(of: PasteboardSnapshot(changeCount: 1, items: [item])) == .richText)
    }

    @Test("Several pictures become a card each, in their order")
    func severalPictures() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        harness.pasteboard.copy([imageItem(pngData(width: 8)), imageItem(pngData(width: 9)), imageItem(pngData(width: 10))])
        let first = await harness.service.tick().summary
        let cards = try await harness.workspace.store.page(HistoryQuery()).items
        #expect(cards.count == 3 && cards.first?.id == first?.id)
    }

    @Test("Excluded applications only cost their own copies")
    func excludedApplications() async throws {
        let workspace = try TempWorkspace(), pasteboard = PrivatePasteboard(), front = StubFrontmostApp()
        let service = await service(pasteboard, workspace, front: front, excluding: ["com.example.vault"])
        let vault = SourceAppInfo(bundleIdentifier: "com.example.vault"), browser = SourceAppInfo(bundleIdentifier: "com.apple.Safari", name: "Safari")
        front.current = vault
        await service.tick()
        // Kopi's own copy is made while the vault is in front, and then the user goes on in the browser.
        _ = try await service.copyPlainTextToPasteboard("own")
        await service.tick()
        front.current = browser
        await service.tick()
        pasteboard.board.clearContents()
        pasteboard.board.writeObjects(["from the browser" as NSString])
        await service.tick()
        #expect(try await texts(workspace) == ["from the browser"])
        // What comes over from the phone does not come from the application that happens to be in front.
        front.current = vault
        pasteboard.board.clearContents()
        pasteboard.board.setString("from the phone", forType: .string)
        pasteboard.board.setString("", forType: NSPasteboard.PasteboardType(SourceAppInfo.anotherDeviceIdentifier))
        #expect(await service.tick().summary?.sourceApp?.displayName == "Another Device")
    }

    @Test("Formatted text in other encodings keeps its text", arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf16, .isoLatin1, .utf8])
    func encodings(encoding: String.Encoding) async throws {
        let workspace = try TempWorkspace(), pasteboard = PrivatePasteboard()
        let service = await service(pasteboard, workspace)
        let html = "<html><head><meta charset=\"\(encoding == .isoLatin1 ? "iso-8859-1" : "utf-8")\"></head><body><p>Grüße an café</p></body></html>"
        pasteboard.board.clearContents()
        pasteboard.board.setData(try #require(html.data(using: encoding)), forType: .html)
        await service.tick()
        #expect(try await texts(workspace) == ["Grüße an café"])
        let detail = try #require(await workspace.store.detail(for: try await workspace.store.page(HistoryQuery()).items[0].id))
        #expect(detail.representation(.html)?.text?.contains("iso-8859-1") == false)
    }

    @Test("A character with the number zero does not cut a text off")
    func zeroCharacter() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        harness.pasteboard.copyText("first\0second")
        let id = try #require(await harness.service.tick().summary?.id)
        #expect(try await harness.workspace.store.detail(for: id)?.plainText == "firstsecond")
    }

    @Test("A picture copied as a file keeps its name and is pasted as that file")
    func pictureFile() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        let file = harness.workspace.root.appendingPathComponent("Holiday.png")
        try pngData(width: 12).write(to: file)
        harness.pasteboard.copy([fileItem(file)])
        let card = try #require(await harness.service.tick().summary)
        #expect(card.kind == .image && card.displayTitle == "Holiday.png")
        #expect(try await harness.workspace.store.page(HistoryQuery(text: "holiday")).itemIDs == [card.id])
        let request = try await harness.service.writeRequest(for: card.id)
        #expect(request.items.count == 1 && Set(request.flavours.map(\.type)) == ["public.file-url", "public.png"])
        // The same picture from elsewhere is still the same card.
        harness.pasteboard.copy([imageItem(pngData(width: 12))])
        #expect(await harness.service.tick().insertionResult?.didCreateItem == false)
        _ = try await harness.workspace.store.setPinned(true, for: card.id)
        #expect(try await harness.workspace.store.detail(for: card.id)?.fileSnapshots.isEmpty == true)
        try FileManager.default.removeItem(at: file)
        #expect(try await harness.service.writeRequest(for: card.id).flavours.map(\.type) == ["public.png"])
    }

    @Test("A picture in the private folder of an application is kept as a file, without opening it")
    func privatePicture() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        harness.pasteboard.copy([fileItem(URL(fileURLWithPath: "/Users/example/Library/Application Support/game/shot.png"))])
        #expect(await harness.service.tick().summary?.kind == .files)
    }

    @Test("A copied password stays on this Mac")
    func passwordStaysHere() async throws {
        let workspace = try TempWorkspace(), pasteboard = PrivatePasteboard()
        let service = await service(pasteboard, workspace)
        let state = try await service.copyConfidentialToPasteboard("hunter2")
        #expect(state.changeCount == pasteboard.changeCount && pasteboard.board.string(forType: .string) == "hunter2" && pasteboard.isConfidential)
        await service.clearConfidentialCopy()
        #expect(pasteboard.isEmpty)
    }

    @Test("Collected files are kept when the originals are gone")
    func collectedFiles() async throws {
        let harness = try await CaptureHarness()
        let store = harness.workspace.store
        let file = try harness.workspace.writeFile("Contract.pdf", contents: "%PDF"), other = try harness.workspace.writeFile("Letter.txt", contents: "Dear")
        let history = try await store.insert(fileInsertion([file])).itemID
        let collected = try await store.addToCollection(history).itemID
        let dropped = try await harness.service.capture(PasteboardSnapshot(changeCount: 0, items: [fileItem(other)]), into: .collection).itemID
        for url in [file, other] { try FileManager.default.removeItem(at: url) }
        for (id, name) in [(collected, "Contract.pdf"), (dropped, "Letter.txt")] {
            let copy = try await harness.service.copyCard(id)
            #expect(copy.isComplete)
            #expect(harness.pasteboard.items.first?.string(for: "public.file-url").flatMap(URL.init)?.lastPathComponent == name)
        }
        // The history card never had a copy, and its file is not kept longer than the collected one.
        #expect(try await store.detail(for: history)?.fileSnapshots.isEmpty == true)
        try await store.delete([collected, dropped])
        #expect(try await store.statistics().assetCount == 0)
    }

    @Test("A dragged card hands over the address of its file, not what is in it")
    @MainActor func drags() async throws {
        let fixture = try await AppFixture()
        let workspace = fixture.capture.workspace
        let file = try workspace.writeFile("Report.txt", contents: "the contents of the report")
        func address(_ card: ClipboardItemSummary) async -> URL? {
            let provider = CardDrag.provider(for: fixture.panel.dragSource(for: card))
            let data: Data? = await withCheckedContinuation { done in _ = provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, _ in done.resume(returning: data) } }
            return data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        }
        let card = try await workspace.store.insert(fileInsertion([file])).summary
        #expect(await address(card)?.path == file.path)
        _ = try await workspace.store.setPinned(true, for: card.id)
        try FileManager.default.removeItem(at: file)
        #expect(await address(card)?.lastPathComponent == "Report.txt")
        let asset = try await workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
        let image = try await address(workspace.store.insert(imageInsertion(asset: asset.reference, label: "Logo")).summary)
        #expect(image?.lastPathComponent == "Logo.png" && image.map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    @Test("Every press of the paste queue's shortcut pastes one card, however quickly they follow each other")
    @MainActor func quickPasting() async throws {
        let fixture = try await AppFixture()
        let queue = fixture.panel.pasteQueue
        var pasted: [String] = [], keysAreDown = true
        queue.settlingTime = .milliseconds(1)
        queue.sender = PasteSender(isAllowed: { true }, post: {
            pasted.append(fixture.capture.pasteboard.items.first?.string(for: "public.utf8-plain-text") ?? "")
            return true
        }, modifiersAreDown: { keysAreDown })
        var ids: [ClipboardItemID] = []
        for index in 1...3 { ids.append(try await fixture.capture.workspace.store.insert(textInsertion("card \(index)")).itemID) }
        queue.add(ids)
        let first = Task { await queue.pasteNext(shortcut: "⌃⌥V") }
        try await Task.sleep(for: .milliseconds(30))
        for _ in 0..<2 { await queue.pasteNext(shortcut: "⌃⌥V") }
        #expect(pasted.isEmpty)
        keysAreDown = false
        await first.value
        #expect(pasted == ["card 1", "card 2", "card 3"])
    }

    @Test("Collecting while saving is paused says why nothing arrives")
    @MainActor func collectingWhilePaused() async throws {
        let fixture = try await AppFixture()
        var messages: [String] = []
        fixture.panel.pasteQueue.announce = { messages.append($0) }
        await fixture.capture.service.start()
        await fixture.capture.service.setCapturePaused(true)
        fixture.panel.pasteQueue.setCollects(true)
        #expect(messages.count == 1 && fixture.panel.pasteQueue.queue.collectsCopies)
    }

    /// Without the gate this ended the process, within a second or two.
    @Test("A text field copies and pastes while the clipboard is read in the background")
    @MainActor
    func twoThreads() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let access = NSPasteboardAccess(pasteboard: board), gate = PasteboardGate.shared
        let end = Date(timeIntervalSinceNow: 1.5)
        let reader = Task.detached { () -> [String] in
            var last = -1, texts = Set<String>()
            while Date() < end {
                let count = access.changeCount
                if count != last, !access.isConfidential, let snapshot = try? access.readSnapshot() {
                    last = count
                    if let text = snapshot.string(for: "public.utf8-plain-text") { texts.insert(text) }
                }
                usleep(300)
            }
            return texts.sorted()
        }
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        view.string = "Some text to copy"
        var copies = 0
        while Date() < end {
            view.setSelectedRange(NSRange(location: 0, length: copies % 2 == 0 ? 4 : 9))
            var generation: Int?
            #expect(gate.passOnMain(copyingTo: board, didCopy: { generation = $0 }) { view.writeSelection(to: board, types: view.writablePasteboardTypes) })
            #expect(generation == board.changeCount)
            _ = gate.passOnMain { board.availableType(from: view.readablePasteboardTypes) }
            copies += 1
            try await Task.sleep(for: .microseconds(400))
        }
        #expect(copies > 100)
        gate.passOnMain(copyingTo: board, didCopy: { _ in Issue.record("Nothing was copied") }) {}
        #expect(await reader.value == ["Some", "Some text"])
    }

    @Test("A copy that takes long does not replace what was copied after it was asked for")
    func supersededCopies() async throws {
        let harness = try await CaptureHarness()
        let service = harness.service, board = harness.pasteboard
        func text() -> String? { board.items.first?.string(for: "public.utf8-plain-text") }
        // Copied in another application meanwhile.
        let slow = await service.copyRequest()
        board.copyText("from Safari")
        await #expect(throws: ClipboardServiceError.superseded) { try await service.copyPlainTextToPasteboard("slow", asked: slow) }
        #expect(text() == "from Safari")
        // And in Kopi itself, where the later of two counts whichever is ready first.
        for isFirstReadyFirst in [true, false] {
            let first = await service.copyRequest(), second = await service.copyRequest()
            if isFirstReadyFirst { try await service.copyPlainTextToPasteboard("first", asked: first) }
            try await service.copyPlainTextToPasteboard("second", asked: second)
            if !isFirstReadyFirst {
                await #expect(throws: ClipboardServiceError.superseded) { try await service.copyPlainTextToPasteboard("first", asked: first) }
            }
            #expect(text() == "second")
        }
        // A password that leaves the clipboard by itself in the meantime is no copy.
        try await service.copyConfidentialToPasteboard("hunter2")
        let last = await service.copyRequest()
        await service.clearConfidentialCopy()
        try await service.copyPlainTextToPasteboard("last", asked: last)
        #expect(text() == "last")
        // One that has nothing to wait for is always the latest.
        board.copyText("anything")
        try await service.copyPlainTextToPasteboard("now")
        #expect(text() == "now")
    }

    @Test("Text copied in Kopi is credited to Kopi, whichever app is in front by the time it is noticed", arguments: [false, true])
    func ownText(excludesAnApp: Bool) async throws {
        let harness = try await CaptureHarness(excludedApplications: ExcludedApplications(bundleIdentifiers: excludesAnApp ? ["com.example.vault"] : []))
        let kopi = SourceAppInfo(bundleIdentifier: SourceAppInfo.kopiBundleIdentifier, name: "Kopi"), editor = SourceAppInfo(bundleIdentifier: "com.example.editor", name: "Editor")
        let vault = SourceAppInfo(bundleIdentifier: "com.example.vault", name: "Vault")
        harness.frontmostApp.current = editor
        await harness.service.start()
        harness.frontmostApp.setKnownSource(kopi, of: harness.pasteboard.changeCount + 1)
        harness.pasteboard.copyText("a piece of a preview")
        guard case .captured(let own, _) = await harness.service.tick() else { Issue.record("Not captured"); return }
        #expect(own.sourceApp?.name == "Kopi")
        harness.pasteboard.copyText("something else")
        guard case .captured(let next, _) = await harness.service.tick() else { Issue.record("Not captured"); return }
        #expect(next.sourceApp?.name == "Editor")
        // Text copied in Kopi says nothing about the copy after it, which may come from an app that was left at once.
        guard excludesAnApp else { return }
        harness.frontmostApp.setKnownSource(kopi, of: harness.pasteboard.changeCount + 1)
        harness.pasteboard.copyText("another piece")
        harness.frontmostApp.current = vault
        await harness.service.tick()
        harness.pasteboard.copyText("a secret")
        harness.frontmostApp.current = editor
        #expect(await harness.service.tick() == .excludedApp(changeCount: harness.pasteboard.changeCount))
    }

    @Test("An excluded app that fills the clipboard slowly is still the one the copy came from", arguments: [1, 2, 5])
    func slowExcludedApp(emptyLooks: Int) async throws {
        let workspace = try TempWorkspace()
        let board = SlowPasteboard(), front = StubFrontmostApp()
        let vault = SourceAppInfo(bundleIdentifier: "com.example.vault", name: "Vault"), editor = SourceAppInfo(bundleIdentifier: "com.example.editor", name: "Editor")
        let service = ClipboardService(store: workspace.store, pasteboard: board, processor: CaptureProcessor(assetStore: workspace.assetStore),
                                       lifecycle: ManualLifecycleObserver(), frontmostApp: front, ticker: ManualCaptureTicker(),
                                       excludedApplications: ExcludedApplications(bundleIdentifiers: ["com.example.vault"]))
        front.current = vault
        await service.start()
        await service.tick()
        // Cleared, and not filled yet when somebody goes on to another app.
        board.generation = 1
        for _ in 0..<emptyLooks {
            await service.tick()
            front.current = editor
        }
        board.items = [textItem("hunter2")]
        await service.tick()
        #expect(try await workspace.store.count() == 0)
        // The next copy is the editor's own.
        board.generation = 2
        board.items = [textItem("a line of code")]
        await service.tick()
        await service.tick()
        #expect(try await workspace.store.page(HistoryQuery()).items.map(\.sourceApp?.name) == ["Editor"])
    }

    @Test("A rule looks at the address behind a title and at the names of files", arguments: ["token=", "Reset", "salaries"])
    func rulesLookEverywhere(rule: String) async throws {
        let harness = try await CaptureHarness()
        await harness.service.setRules(CaptureRules(ignoredTexts: [rule]))
        await harness.service.start()
        if rule == "salaries" {
            harness.pasteboard.copy([item([("public.file-url", "file:///tmp/Salaries%202026.txt")])])
        } else {
            harness.pasteboard.copy([item([("public.utf8-plain-text", "Reset your password"), ("public.url", "https://example.com/reset?token=abc123")])])
        }
        let outcome = await harness.service.tick()
        #expect(try await harness.workspace.store.count() == 0, "\(outcome)")
    }

    private func item(_ flavours: [(String, String)]) -> PasteboardItemSnapshot {
        PasteboardItemSnapshot(flavours: flavours.map { PasteboardFlavour(type: $0.0, string: $0.1) })
    }
}
