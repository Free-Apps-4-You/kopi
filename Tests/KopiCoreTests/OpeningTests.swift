import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Opening and keyboard")
@MainActor
struct OpeningTests {
    /// Becoming the active application is what another one could undo halfway, leaving the
    /// panel open without a keyboard and the next request closing it.
    @Test("The panel takes the keyboard without activating Kopi, over any Space")
    func panelNeverActivates() {
        let panel = KopiPanel.make()
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(!panel.hidesOnDeactivate)
        #expect(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
    }

    @Test("Text fields find their shortcuts in the Edit menu")
    func editMenu() throws {
        final class Target: NSObject { @objc func open() {} }
        let target = Target()
        let menu = MainMenu.make(settingsTarget: target, settingsAction: #selector(Target.open))
        let items = menu.items.compactMap(\.submenu).flatMap(\.items)
        func action(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> String? {
            items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers }?.action.map(NSStringFromSelector)
        }
        #expect(action("a") == "selectAll:")
        #expect(action("c") == "copy:")
        #expect(action("x") == "cut:")
        #expect(action("v") == "paste:")
        #expect(action("z") == "undo:")
        #expect(action("z", [.command, .shift]) == "redo:")
        #expect(action("w") == "performClose:")
        let edit = try #require(items.first { $0.keyEquivalent == "a" })
        #expect(edit.target == nil)
        #expect(items.first { $0.keyEquivalent == "," }?.target === target)
    }

    @Test("Copies made in the panel are credited to Kopi, not to the application behind it")
    func sourceOfPanelCopies() {
        KeyboardOwner.shared.isKopi = true
        #expect(PanelAwareFrontmostApp().frontmostApp()?.bundleIdentifier == SourceAppInfo.kopiBundleIdentifier)
        KeyboardOwner.shared.isKopi = false
        // Whatever is in front on this Mac, which may well be an installed Kopi.
        #expect(PanelAwareFrontmostApp().frontmostApp()?.bundleIdentifier == NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        // The panel has given the keyboard back when somebody looks at what was copied in it.
        KeyboardOwner.shared.ownCopy = 41
        #expect(PanelAwareFrontmostApp().knownSource(of: 41)?.bundleIdentifier == SourceAppInfo.kopiBundleIdentifier)
        #expect(PanelAwareFrontmostApp().knownSource(of: 42) == nil)
        KeyboardOwner.shared.ownCopy = nil
    }

    @Test("Tapping the radial shortcut keeps the wheel open, holding it does not")
    func radialTap() {
        #expect(RadialHold.staysOpen(after: 0.08, hasSelection: false))
        #expect(!RadialHold.staysOpen(after: 0.08, hasSelection: true))
        #expect(!RadialHold.staysOpen(after: 0.9, hasSelection: false))
        #expect(!RadialHold.staysOpen(after: RadialHold.tapDuration, hasSelection: false))
    }
}

@Suite("Copied passwords")
struct CopiedPasswordTests {
    @Test("A copied password is marked as concealed, never becomes a card, and leaves the clipboard")
    func passwordLeavesTheClipboard() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        _ = try await harness.service.copyConfidentialToPasteboard("hunter2", clearsAfter: .milliseconds(80))
        #expect(harness.pasteboard.writeRequests.last?.flavours.map(\.type).contains(ConfidentialPasteboardMarker.concealed) == true)
        await harness.service.tick()
        #expect(try await harness.workspace.store.count() == 0)
        for _ in 0..<200 where !harness.pasteboard.items.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(harness.pasteboard.items.isEmpty)
        await harness.service.tick()
        #expect(harness.pasteboard.snapshotReadCount == 0)
    }

    @Test("Something copied afterwards is never cleared")
    func laterCopyStays() async throws {
        let harness = try await CaptureHarness()
        _ = try await harness.service.copyConfidentialToPasteboard("hunter2", clearsAfter: .milliseconds(30))
        harness.pasteboard.copyText("my own copy")
        try await Task.sleep(for: .milliseconds(120))
        #expect(harness.pasteboard.items == [textItem("my own copy")])
    }

    @Test("Quitting takes a copied password along")
    func quittingClears() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        _ = try await harness.service.copyConfidentialToPasteboard("hunter2")
        await harness.service.stop()
        #expect(harness.pasteboard.items.isEmpty)
    }

    @Test("Copying asks macOS like Show does, shows nothing, and a refusal copies nothing")
    @MainActor func copyNeedsAuthentication() async throws {
        let workspace = try TempWorkspace()
        let authentication = TestVaultAuthentication()
        let vault = PasswordVault(url: workspace.root.appendingPathComponent("Vault/vault.json"), authentication: authentication)
        let model = PasswordsViewModel(vault: vault)
        var copied: [String] = []
        model.onCopy = { copied.append($0) }
        model.setVisible(true)
        _ = try await vault.add(title: "Mail", secret: PasswordSecret(username: "me", password: "secret"))
        await model.reload()
        let record = try #require(model.records.first)

        await model.copy(record)
        #expect(copied == ["secret"])
        #expect(model.revealed == nil)
        #expect(model.copiedID == record.id)
        #expect(await authentication.attempts == 1)

        // Already on screen, it was approved a moment ago.
        await model.reveal(record)
        await model.copy(record)
        #expect(copied.count == 2)
        #expect(await authentication.attempts == 2)

        model.lock()
        await authentication.deny()
        await model.copy(record)
        #expect(copied.count == 2)
        #expect(model.message != nil)
    }

    @Test("Real clipboards carry the mark, and Kopi itself would skip such a copy")
    func markOnARealPasteboard() async throws {
        let workspace = try TempWorkspace()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let access = NSPasteboardAccess(pasteboard: board)
        let service = ClipboardService(store: workspace.store, pasteboard: access, processor: CaptureProcessor(assetStore: workspace.assetStore),
                                       lifecycle: ManualLifecycleObserver(), frontmostApp: StubFrontmostApp(), ticker: ManualCaptureTicker())
        _ = try await service.copyConfidentialToPasteboard("hunter2")
        #expect(board.string(forType: .string) == "hunter2")
        #expect(access.isConfidential)
        await service.clearConfidentialCopy()
        #expect(board.string(forType: .string) == nil)
    }
}

@Suite("Notes keyboard")
@MainActor
struct NotesKeyboardTests {
    @Test("Arrow keys move through notes, and through previews once one is open")
    func arrows() async throws {
        let fixture = try await AppFixture()
        await fixture.notes.connect()
        let notes = fixture.notes
        let ids = notes.filteredNotes.map(\.id)
        try #require(ids.count >= 2)
        notes.gridColumns = 4
        notes.moveSelection(.right)
        #expect(notes.selection == ids[0])
        notes.moveSelection(.right)
        #expect(notes.selection == ids[1])
        #expect(notes.scrollRequest?.noteID == ids[1])
        notes.moveSelection(.left)
        await notes.preparePreview(notes.filteredNotes[0])
        notes.moveSelection(.right)
        try await eventually { notes.preview?.id == ids[1] && notes.preview?.isLoading == false }
        #expect(notes.selection == ids[1])
    }
}
