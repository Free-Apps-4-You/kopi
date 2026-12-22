import AppKit
import QuartzCore
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Depth effects")
@MainActor
struct DepthTests {
    /// Where a corner of a layer ends up on screen, relative to the layer's own origin.
    private func project(_ point: CGPoint, _ transform: CATransform3D, anchor: CGPoint, size: CGSize) -> CGPoint {
        let x = point.x - anchor.x * size.width, y = point.y - anchor.y * size.height
        let w = x * transform.m14 + y * transform.m24 + transform.m44
        return CGPoint(x: (x * transform.m11 + y * transform.m21 + transform.m41) / w + anchor.x * size.width,
                       y: (x * transform.m12 + y * transform.m22 + transform.m42) / w + anchor.y * size.height)
    }

    @Test("The panel hangs from the top centre and never leaves its window while it opens",
          arguments: [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0.5)], [true, false])
    func openingStaysInside(anchor: CGPoint, isFlipped: Bool) {
        for size in [CGSize(width: 684, height: 464), CGSize(width: 924, height: 604)] {
            let topEdge = isFlipped ? 0 : size.height
            var previousDepth: CGFloat = -1
            for step in 0...20 {
                let transform = WindowTransition.swungTransform(progress: CGFloat(step) / 20, size: size, fromTop: true,
                                                                isFlipped: isFlipped, sourceWidth: 180, anchor: anchor)
                let hinge = project(CGPoint(x: size.width / 2, y: topEdge), transform, anchor: anchor, size: size)
                #expect(abs(hinge.x - size.width / 2) < 0.01)
                #expect(abs(hinge.y - topEdge) < 0.01)
                for corner in [CGPoint(x: 0, y: 0), CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: size.height), CGPoint(x: size.width, y: size.height)] {
                    let seen = project(corner, transform, anchor: anchor, size: size)
                    #expect(seen.x > -0.01 && seen.x < size.width + 0.01)
                    #expect(seen.y > -0.01 && seen.y < size.height + 0.01)
                }
                // It only ever opens further.
                let bottom = project(CGPoint(x: size.width / 2, y: size.height - topEdge), transform, anchor: anchor, size: size)
                #expect(abs(bottom.y - topEdge) > previousDepth)
                previousDepth = abs(bottom.y - topEdge)
            }
            #expect(abs(previousDepth - size.height) < 0.01)
        }
    }

    @Test("Without depth the panel still grows from the top centre of a layer anchored at its corner")
    func flatOpeningIsCentred() {
        let size = CGSize(width: 924, height: 604), corner = CGPoint(x: 0, y: 0)
        let transform = WindowTransition.collapsedTransform(size: size, fromTop: true, isFlipped: true, sourceWidth: 180, anchor: corner)
        let left = project(CGPoint(x: 0, y: 0), transform, anchor: corner, size: size)
        let right = project(CGPoint(x: 924, y: 0), transform, anchor: corner, size: size)
        #expect(abs((left.x + right.x) / 2 - 462) < 0.01)
        #expect(abs(right.x - left.x - 180) < 0.01)
        #expect(abs(left.y) < 0.01)
    }

    @Test("A real panel view is animated around the anchor its layer really has")
    func hostAnimatesAroundItsAnchor() throws {
        let host = WindowTransitionHost(rootView: Color.clear)
        host.frame = CGRect(x: 0, y: 0, width: 924, height: 604)
        WindowTransition.animate(host, opening: true, fromTop: true, duration: 0.3, sourceWidth: 180)
        let layer = try #require(host.animatedSurface.layer)
        let animation = try #require(layer.animation(forKey: WindowTransition.animationKey) as? CAKeyframeAnimation)
        let first = try #require(animation.values?.first as? NSValue).caTransform3DValue
        let hinge = project(CGPoint(x: 462, y: 0), first, anchor: layer.anchorPoint, size: host.bounds.size)
        #expect(abs(hinge.x - 462) < 0.01)
        #expect(abs(hinge.y) < 0.01)
        let last = try #require(animation.values?.last as? NSValue).caTransform3DValue
        #expect(CATransform3DIsIdentity(last))
        WindowTransition.clear(host)
    }

    @Test("A card leans toward the pointer, by no more than its limit, and rests level under its middle")
    func tilt() {
        let size = CGSize(width: 206, height: 176)
        let middle = KopiDepth.tilt(at: CGPoint(x: 103, y: 88), in: size)
        #expect(middle.x == 0 && middle.y == 0)
        let corner = KopiDepth.tilt(at: CGPoint(x: 206, y: 0), in: size)
        #expect(corner.x == KopiDepth.maximumTilt && corner.y == KopiDepth.maximumTilt)
        let outside = KopiDepth.tilt(at: CGPoint(x: -500, y: 900), in: size)
        #expect(outside.x == -KopiDepth.maximumTilt && outside.y == -KopiDepth.maximumTilt)
        #expect(KopiDepth.tilt(at: .zero, in: .zero) == (0, 0))
    }

    @Test("Only a change of a card or two is animated, never a different list")
    func smallChanges() async throws {
        let store = try TempWorkspace()
        var cards: [ClipboardItemSummary] = []
        for index in 0..<12 { cards.append(try await store.store.insert(textInsertion("card \(index)")).summary) }
        let list = Array(cards[0..<8])
        #expect(PanelViewModel.isSmallChange(from: list, to: Array(list.dropFirst())))
        #expect(PanelViewModel.isSmallChange(from: list, to: [cards[9]] + list))
        #expect(PanelViewModel.isSmallChange(from: list, to: list.reversed()))
        #expect(!PanelViewModel.isSmallChange(from: list, to: Array(cards[4..<12])))
        #expect(!PanelViewModel.isSmallChange(from: list, to: Array(cards[0..<3])))
        #expect(!PanelViewModel.isSmallChange(from: [], to: list))
    }

    @Test("Depth is on by default, kept when switched off, and reaches the panel")
    func setting() async throws {
        #expect(try JSONDecoder().decode(KopiSettings.self, from: Data("{}".utf8)).usesDepthEffects)
        let fixture = try await AppFixture()
        #expect(fixture.panel.usesDepthEffects)
        fixture.settings.update { $0.usesDepthEffects = false }
        #expect(!fixture.panel.usesDepthEffects)
        #expect(try !JSONDecoder().decode(KopiSettings.self, from: JSONEncoder().encode(fixture.settings.settings)).usesDepthEffects)
    }

    @Test("A copied card is marked for a moment, and again when it is copied again")
    func copyMark() async throws {
        let fixture = try await AppFixture()
        let id = try await fixture.capture.workspace.store.insert(textInsertion("mark me")).itemID
        await fixture.panel.copyPlainText(id)
        let first = try #require(fixture.panel.copyMark)
        await fixture.panel.copyPlainText(id)
        let second = try #require(fixture.panel.copyMark)
        #expect(first.itemID == id && second.itemID == id)
        #expect(first.token != second.token && first.token != 0)
        try await eventually { fixture.panel.copyMark == nil }
    }

    @Test("Another list starts at its beginning, a refresh of the same one stays where it is")
    func listToken() async throws {
        let fixture = try await AppFixture()
        let panel = fixture.panel
        _ = try await fixture.capture.workspace.store.insert(textInsertion("one"))
        panel.panelDidOpen()
        await panel.reload(.allClipboard)
        let start = panel.listToken
        _ = try await fixture.capture.workspace.store.insert(textInsertion("two"))
        await panel.reload(.allClipboard)
        #expect(panel.listToken == start)
        panel.setSection(.text)
        try await eventually { panel.listToken > start }
    }

    @Test("Search matches are marked whatever their case or accents")
    func searchHighlight() throws {
        let marked = try #require(SearchHighlight.marked("Résumé and RESUME", query: "resume"))
        #expect(marked.runs.count { $0.backgroundColor != nil } == 2)
        #expect(String(marked.characters) == "Résumé and RESUME")
        #expect(SearchHighlight.marked("nothing here", query: "resume") == nil)
        #expect(SearchHighlight.marked("anything", query: "  ") == nil)
    }

    @Test("A long formatted text is prepared only as far as a card shows it, and never splits a character")
    func cardText() throws {
        let long = try #require(RichCardText(RichTextDocument(plainText: String(repeating: "👩‍👩‍👧 ", count: 900))))
        #expect(long.attributed.length <= 1200)
        #expect(!long.attributed.string.unicodeScalars.contains("\u{FFFD}"))
        #expect(long.attributed.string.hasSuffix("👧") || long.attributed.string.hasSuffix(" "))
        #expect(RichCardText(RichTextDocument(plainText: "")) == nil)
    }
}
