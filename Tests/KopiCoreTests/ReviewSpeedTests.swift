import AppKit
import Foundation
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Review findings in speed and size")
struct ReviewSpeedTests {
    private func tiff(_ width: Int, _ height: Int, colorSpace: CFString = CGColorSpace.sRGB, bits: Int = 8) throws -> Data {
        let space = try #require(CGColorSpace(name: colorSpace))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0, space: space,
                                             bitmapInfo: colorSpace == CGColorSpace.genericCMYK ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.4, alpha: 0.5)
        context.fill(CGRect(x: width / 4, y: 0, width: width / 2, height: height / 2))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
        let image = try #require(context.makeImage())
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func pixels(_ data: Data) throws -> [UInt8] {
        let image = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    @Test("A picture copied without compression is kept as the same picture in a fraction of the room")
    func tiffBecomesPNG() async throws {
        let harness = try await CaptureHarness()
        let original = try tiff(1200, 800)
        let snapshot = PasteboardSnapshot(changeCount: 1, items: [PasteboardItemSnapshot(flavours: [PasteboardFlavour(type: "public.tiff", data: original)])])
        let insertion = try await harness.processor.insertion(from: snapshot, origin: .external(changeCount: 1))
        let stored = try #require(insertion.representations.first?.asset)
        #expect(insertion.representations.map(\.kind) == [.png] && stored.byteCount * 20 < original.count)
        let png = try await harness.workspace.assetStore.readData(for: stored)
        #expect(try pixels(png) == pixels(original))
        let properties = CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        #expect(properties?[kCGImagePropertyDPIWidth] as? Double == 144)
        // The same picture copied once more is the same card.
        let again = try await harness.processor.insertion(from: snapshot, origin: .external(changeCount: 2))
        #expect(again.fingerprint == insertion.fingerprint)
    }

    @Test("A TIFF that a PNG cannot hold stays one")
    func tiffStays() throws {
        #expect(CaptureProcessor.png(fromTIFF: try tiff(40, 40, colorSpace: CGColorSpace.genericCMYK)) == nil)
        #expect(CaptureProcessor.png(fromTIFF: Data("no picture".utf8)) == nil && CaptureProcessor.png(fromTIFF: pngData()) == nil)
        let pages = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(pages, "public.tiff" as CFString, 2, nil))
        let page = try #require(CGImageSourceCreateWithData(pngData() as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        for _ in 0..<2 { CGImageDestinationAddImage(destination, page, nil) }
        #expect(CGImageDestinationFinalize(destination) && CaptureProcessor.png(fromTIFF: pages as Data) == nil)
    }

    @Test("The beginning of a page is cut between words, behind any style sheet, and is nothing when it is all")
    func beginningOfHTML() throws {
        let style = String(repeating: "p.a { color: red } ", count: 500), body = (0..<200).map { "<p class=\"a\">Paragraph number \($0) of a page</p>" }.joined()
        let html = "<html><head><style>\(style)</style></head><body>\(body)</body></html>"
        let beginning = try #require(PlainTextExtraction.beginning(ofHTML: html, length: 300))
        let text = PlainTextExtraction.plainText(fromHTML: beginning)
        #expect((300..<320).contains(text.utf8.count) && PlainTextExtraction.plainText(fromHTML: html).hasPrefix(text) && beginning.utf8.count < html.utf8.count - 8_000)
        #expect(PlainTextExtraction.beginning(ofHTML: html, length: 100_000) == nil && PlainTextExtraction.beginning(ofHTML: "<p>short</p>", length: 6) == nil)
    }

    @Test("Deleting many pictures for good takes no longer than it has to, and the repair of old cards runs once")
    func deletingPictures() async throws {
        let workspace = try TempWorkspace()
        let store = workspace.store
        for index in 0..<400 { try await store.insert(textInsertion("card \(index)")) }
        var ids: [ClipboardItemID] = []
        for index in 0..<120 {
            let asset = try await workspace.assetStore.importData(pngData(width: 10 + index, height: 9), kind: .image, fileExtension: "png")
            ids.append(try await store.insert(imageInsertion(asset: asset.reference)).itemID)
        }
        let time = try await ContinuousClock().measure { for id in ids { _ = try await store.delete(id) } }
        #expect(time < .seconds(3), "took \(time)")
        let processor = CaptureProcessor(assetStore: workspace.assetStore)
        #expect(try await store.repairImageFileCardsOnce(using: processor) == 0)
        let left = try await store.statistics()
        #expect(left.itemCount == 400 && left.assetCount == 0)
    }
}

@Suite("Review findings in previews of long texts")
@MainActor
struct ReviewLongPreviewFeatureUITests {
    @Test("A card reads the beginning of a long page, and its preview all of it")
    func longPage() async throws {
        let fixture = try await AppFixture()
        let previews = fixture.panel.previews
        let html = "<meta charset='utf-8'>" + (0..<900).map { "<p style=\"color: rgb(31, 35, 40)\">Paragraph \($0) with <b>bold</b> words and <a href=\"https://example.com/\($0)\">a link</a>.</p>" }.joined()
        let text = PlainTextExtraction.plainText(fromHTML: html)
        let card = try await fixture.capture.workspace.store.insert(ClipboardItemInsertion(kind: .richText, text: text, representations: [
            ClipboardRepresentation(kind: .plainText, payload: .text(text)), ClipboardRepresentation(kind: .html, payload: .text(html))])).summary
        await previews.load(card)
        let beginning = try #require(previews.richText(for: card.id)?.plainText)
        #expect(beginning.count < 7_000 && beginning.hasPrefix("Paragraph 0 with bold words"))
        #expect(previews.entry(for: card.id).cardText?.attributed.length == RichCardText.characterLimit)
        await fixture.panel.openPreview(card.id)
        #expect(previews.richText(for: card.id)?.plainText.contains("Paragraph 899") == true)
        // Back in the grid nothing is read a third time.
        await previews.load(card)
        #expect(previews.richText(for: card.id)?.plainText.contains("Paragraph 899") == true)
    }
}
