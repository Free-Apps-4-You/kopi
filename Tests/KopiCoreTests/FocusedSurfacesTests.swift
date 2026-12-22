import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

/// A window that tells its content it has the keyboard, without taking it from anybody.
///
/// SwiftUI only works out where the keyboard can go in a window that has it. That is when a
/// surface moving in depth once stopped the application: tests without this never saw it.
private final class FocusedWindow: NSPanel {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@Suite("Surfaces with the keyboard", .serialized)
@MainActor
struct FocusedSurfacesTests {
    private func show(_ view: NSView, _ size: CGSize) -> FocusedWindow {
        _ = NSApplication.shared
        let window = FocusedWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: size), display: true)
        window.orderFrontRegardless()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        return window
    }

    private func wait(_ milliseconds: Int = 260) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    @Test("The radial picker opens before its cards are there, turns its pages and closes")
    func radialPicker() async throws {
        let fixture = try await AppFixture()
        for index in 0..<9 { _ = try await fixture.capture.workspace.store.insert(textInsertion("card \(index)")) }
        let state = RadialState()
        let content = RadialWindowContent(rootView: RadialView(state: state, previews: fixture.panel.previews, choose: { _ in }, page: { _ in }, cancel: {}))
        let window = show(content, CGSize(width: RadialGeometry.windowWidth, height: RadialGeometry.windowHeight))
        state.loading = true
        state.presented = true
        content.setPresented(true)
        await wait(20)
        state.items = try await fixture.capture.workspace.store.page(HistoryQuery(page: HistoryPage(limit: 8))).items
        state.totalCount = 9
        state.loading = false
        await wait()
        state.page = 1
        state.shownPage = 1
        await wait()
        for source in RadialSource.allCases {
            state.source = source
            state.selected = source == .pinned ? 2 : nil
            await wait(60)
        }
        state.presented = false
        await wait(120)
        window.orderOut(nil)
    }

    @Test("Everything that opens on top of the cards survives having the keyboard")
    func sheets() async throws {
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store, model = fixture.panel
        var ids: [ClipboardItemID] = []
        for index in 0..<4 { ids.append(try await store.insert(textInsertion("card \(index) {{name}}")).itemID) }
        let host = WindowTransitionHost(rootView: PanelRootView(model: model, commands: PanelCommands(copy: { _ in }, dismiss: {}, openSettings: {})))
        let window = show(host, CGSize(width: 924, height: 604))
        model.panelDidOpen()
        model.panelDidReveal()
        await model.reload(.allClipboard)
        model.toggleMark(ids[0])
        model.toggleMark(ids[1])
        await wait(120)
        await model.compareMarked()
        await wait(160)
        #expect(model.hasSheet && !model.sheetTakesText)
        model.closeSheet()
        model.marks.clear()
        await model.fillTemplate(ids[2])
        await wait(160)
        #expect(model.sheetTakesText)
        model.closeSheet()
        await model.delete(ids[3])
        model.openRecentlyDeleted()
        await wait(160)
        model.closeSheet()
        _ = try await store.saveFolder(ClipFolder(name: "Work"))
        await model.reloadFolders()
        model.setSource(.collection)
        model.beginNewFolder()
        await wait(160)
        model.closeSheet()
        model.addItem()
        model.selectNewItemMode(.markdown)
        model.updateNewItemText("# Title\n- one")
        await wait(320)
        model.discardAndContinue()
        await wait(120)
        #expect(!model.hasSheet)
        // The window keeps the size it was given, whatever is on top.
        #expect(window.frame.size == CGSize(width: 924, height: 604))
        window.orderOut(nil)
    }

    @Test("Every part of the panel that moves in depth survives having the keyboard")
    func panel() async throws {
        let fixture = try await AppFixture()
        let store = fixture.capture.workspace.store, model = fixture.panel
        for index in 0..<6 { _ = try await store.insert(textInsertion("card \(index)", capturedAt: Date(timeIntervalSinceNow: Double(index) - 60))) }
        _ = try await store.insert(richTextInsertion("formatted"))
        _ = try await store.insert(linkInsertion("https://example.com"))
        let host = WindowTransitionHost(rootView: PanelRootView(model: model, commands: PanelCommands(copy: { _ in }, dismiss: {}, openSettings: {})))
        let window = show(host, CGSize(width: 924, height: 604))
        model.panelDidOpen()
        model.panelDidReveal()
        await model.reload(.allClipboard)
        await wait()
        await fixture.notes.connect()
        for section in PanelSection.allCases + [.all] {
            model.setSection(section)
            await wait(160)
        }
        let first = try #require(model.visibleCards.first)
        await model.openPreview(first.id)
        await wait()
        model.moveSelection(.right)
        await wait()
        model.closePreview()
        await model.beginEditing(first.id)
        await wait()
        model.cancelEditor()
        await model.delete(first.id)
        await wait()
        await model.undoDeletion()
        model.markCopied(first.id)
        await wait()
        model.addItem()
        await wait()
        model.cancelNewItem()
        model.setSource(.collection)
        await wait()
        await model.finishPendingDeletion()

        // Out of a corner of the panel, where the surface is farthest from its place.
        await model.openPreview(first.id, from: CGPoint(x: 2, y: 2))
        await wait()
        model.closePreview()
        await wait(120)
        window.contentView = NSHostingView(rootView: WelcomeView(hotkey: .default, radialTrigger: .optionSpace, hoverIsOn: true) {})
        await wait()
        window.contentView = NSHostingView(rootView: PanelToastView(message: "Copied"))
        await wait()
        window.orderOut(nil)
    }

    @Test("Turning something that has no size yet leaves everything inside where it is")
    func emptyViewsStayInPlace() {
        for size in [CGSize.zero, CGSize(width: 200, height: 0), CGSize(width: 0, height: 50), CGSize(width: CGFloat.nan, height: 10)] {
            for degrees in [0.0, 20, -80] {
                #expect(CATransform3DIsIdentity(DepthRotation.transform(degrees: degrees, axis: (x: 0, y: 1, z: 0), anchor: .center, size: size)))
            }
        }
        let size = CGSize(width: 300, height: 200)
        // At rest there is no transform at all, so nothing is ever drawn slightly off.
        #expect(CATransform3DIsIdentity(DepthRotation.transform(degrees: 0, axis: (x: 1, y: 0, z: 0), anchor: .top, size: size)))
        for degrees in [-90.0, -45, 7, 62, 90, 180, .infinity, .nan] {
            let t = DepthRotation.transform(degrees: degrees, axis: (x: 0, y: 1, z: 0), anchor: .center, size: size)
            for x in [0.0, 150, 300] {
                let w = x * t.m14 + 100 * t.m24 + t.m44
                #expect(w.isFinite && w > 0)
                #expect(((x * t.m11 + 100 * t.m21 + t.m41) / w).isFinite)
            }
        }
    }
}

@Suite("Losing the keyboard")
struct KeyboardLossTests {
    private func response(clicked: Bool = false, changed: Bool = false, panel: Bool = false, returns: Int = 0, closes: Bool = true) -> KeyboardLoss {
        KeyboardLoss.response(userClicked: clicked, applicationChanged: changed, anotherPanelOpened: panel, returns: returns, closesOnOutsideClick: closes)
    }

    @Test("The panel closes when the user goes elsewhere, and only then")
    func reasons() {
        #expect(response(clicked: true) == .close)
        #expect(response(changed: true) == .close)
        // The application behind it reached for the keyboard by itself.
        #expect(response() == .takeBack)
        // Spotlight and system prompts keep it.
        #expect(response(panel: true) == .stay)
        // Two applications that both insist do not fight for ever.
        #expect(response(returns: KeyboardLoss.maximumReturns) == .stay)
        // Asked to stay open, it neither closes nor pulls the keyboard away from a click.
        #expect(response(clicked: true, closes: false) == .stay)
        #expect(response(changed: true, closes: false) == .stay)
    }
}
