import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@MainActor private final class Said { var messages: [String] = [] }

/// Collects what the panel, and the message that remains once it is gone, say meanwhile.
@MainActor
private func listening(_ body: (Said) async throws -> Void) async rethrows {
    let said = Said(), speak = Announcement.speak
    Announcement.speak = { said.messages.append($0) }
    defer { Announcement.speak = speak }
    try await body(said)
}

/// What is copied in the panel is meant for another application, so the panel gets out of the way.
@Suite("Copying makes way for pasting", .serialized)
@MainActor
struct CopyAndCloseFeatureUITests {
    enum Way: String, CaseIterable, Sendable {
        case click, returnKey, commandC, digit, plainText, changed, color, markdown, picture, qrCode, snippet, several, password, note
    }

    @Test("Whatever is copied closes the panel, gives the keyboard back at once, and says what it was", arguments: Way.allCases)
    func closes(_ way: Way) async throws {
        let rig = try await WindowRig { $0.animationSpeed = .fast }
        let panel = rig.panel, passwords = rig.panel.passwords, notes = rig.fixture.notes
        let other = try await rig.store.insert(textInsertion("other", capturedAt: Date(timeIntervalSinceNow: -60))).itemID
        let card = try await rig.store.insert(textInsertion("# Title")).itemID
        switch way {
        case .password: panel.setSection(.passwords)
        case .note:
            await notes.connect()
            panel.setSection(.notes)
        default: break
        }
        try await listening { said in
            try await rig.open()
            #expect(rig.isKey && said.messages.isEmpty)
            var text: String? = "# Title", message = "Copied to clipboard"
            switch way {
            case .click: rig.controller.choose(card)
            case .returnKey: #expect(rig.controller.handleKeyDown(rig.key(36, "\r")))
            case .commandC: #expect(rig.controller.handleKeyDown(rig.key(8, "c", .command)))
            case .digit:
                #expect(rig.controller.handleKeyDown(rig.key(19, "2", .command)))
                text = "other"
            case .plainText:
                #expect(rig.controller.handleKeyDown(rig.key(8, "c", [.command, .shift])))
                message = "Copied as plain text"
            case .changed:
                await panel.copyPlainText(card, transform: .uppercase)
                (text, message) = ("# TITLE", "Copied: \(TextTransform.uppercase.displayName)")
            case .color:
                #expect(await panel.copyColorValue("#FF0000"))
                (text, message) = ("#FF0000", "Color value copied")
            case .markdown:
                await panel.copyRenderedMarkdown(card)
                (text, message) = ("Title", "Copied as formatted text")
            case .picture:
                let asset = try await rig.fixture.capture.workspace.assetStore.importData(pngData(), kind: .image, fileExtension: "png")
                await panel.copyImage(try await rig.store.insert(imageInsertion(asset: asset.reference)).itemID, as: .jpeg)
                (text, message) = (nil, "Copied: JPEG")
            case .qrCode:
                await panel.showQRCode(of: card)
                await panel.copyQRCode(try #require(panel.qrCode))
                (text, message) = (nil, "QR code copied")
            case .snippet:
                await panel.fillTemplate(try await rig.store.insert(textInsertion("Hi {{name}}")).itemID)
                panel.templateDraft?.values["name"] = "Ada"
                await panel.copyTemplate(try #require(panel.templateDraft))
                (text, message) = ("Hi Ada", "Filled in and copied")
            case .several:
                panel.toggleMark(card)
                panel.toggleMark(other)
                #expect(rig.controller.handleKeyDown(rig.key(8, "c", .command)))
                (text, message) = ("# Title\nother", "Copied 2 cards together")
            case .password:
                passwords.beginCreate()
                passwords.draft = .init(title: "Bank", username: "", password: "secret")
                await passwords.save()
                await passwords.copy(try #require(passwords.records.first))
                (text, message) = ("secret", "Password copied. It leaves the clipboard in 45 seconds")
            case .note:
                let note = try #require(notes.pasteTarget)
                #expect(rig.controller.handleKeyDown(rig.key(36, "\r")))
                try await rig.wait { rig.copied != nil }
                (text, message) = (rig.copied?.trimmingCharacters(in: .newlines), "Note copied with formatting")
                #expect(notes.selection == note.id && text?.isEmpty == false)
            }
            try await rig.wait { !rig.controller.isVisible }
            // Return is let go of. A key pressed with ⌘ is not waited for.
            if way == .returnKey || way == .note { rig.controller.panel?.sendEvent(rig.key(36, "\r", type: .keyUp)) }
            // It is still folding away, and what is typed goes to the application in front already.
            if rig.controller.isClosing { #expect(rig.controller.panel?.isVisible == true && !rig.isKey) }
            try await rig.wait { !said.messages.isEmpty }
            #expect(!rig.controller.isVisible && !rig.controller.isClosing && rig.controller.panel?.isVisible == false && !rig.isKey)
            #expect(rig.copied?.trimmingCharacters(in: .newlines) == text && !rig.fixture.capture.pasteboard.items.isEmpty)
            #expect(said.messages == [message] && panel.statusMessage == nil && !panel.hasSheet)
        }
    }

    @Test("What Kopi pastes itself is pasted once and needs no message", arguments: [Way.returnKey, .several, .snippet])
    func pasting(_ way: Way) async throws {
        let rig = try await WindowRig { ($0.pastesDirectly, $0.animationSpeed) = (true, .fast) }
        let card = try await rig.store.insert(textInsertion("Hi {{name}}", destination: way == .snippet ? .collection : .history)).itemID
        try await listening { said in
            try await rig.open()
            switch way {
            case .several:
                rig.panel.toggleMark(card)
                #expect(rig.controller.handleKeyDown(rig.key(36, "\r")))
            case .snippet:
                rig.controller.choose(card)
                try await rig.wait { rig.panel.templateDraft != nil }
                #expect(rig.controller.isVisible)
                await rig.panel.copyTemplate(try #require(rig.panel.templateDraft))
            default: #expect(rig.controller.handleKeyDown(rig.key(36, "\r")))
            }
            try await rig.wait { rig.pastes > 0 }
            try await Task.sleep(for: .milliseconds(150))
            #expect(rig.pastes == 1 && said.messages.isEmpty && !rig.controller.isVisible)
            // ⌘C never pastes.
            try await rig.open()
            rig.controller.copy(card)
            try await rig.wait { !said.messages.isEmpty }
            #expect(rig.pastes == 1 && said.messages == ["Copied to clipboard"] && !rig.controller.isVisible)
        }
    }
}

/// What happens around a copy: another one, one that fails, and whatever else is open at that time.
@Suite("Around a copy", .serialized)
@MainActor
struct AroundACopyFeatureUITests {
    @Test("Kopi asked for again right after a copy stays, with the keyboard and without a word about that copy")
    func askedForAgain() async throws {
        let rig = try await WindowRig()
        let card = try await rig.store.insert(textInsertion("card")).itemID
        try await listening { said in
            try await rig.open()
            var isBack = false
            rig.onceItCloses {
                // A click on what is left of the panel does not take the keyboard away again.
                #expect(rig.controller.panel?.canBecomeKey == false && !rig.isKey)
                rig.controller.toggle()
                isBack = true
            }
            rig.controller.choose(card)
            try await rig.wait { isBack && rig.controller.isVisible && !rig.controller.isOpening }
            #expect(isBack)
            try await Task.sleep(for: .milliseconds(250))
            #expect(rig.controller.isVisible && rig.isKey && rig.copied == "card")
            try await rig.close()
            try await Task.sleep(for: .milliseconds(120))
            #expect(said.messages.isEmpty)
        }
    }

    @Test("Of two copies right after each other the last one counts, and is spoken of once")
    func twice() async throws {
        let rig = try await WindowRig()
        let first = try await rig.store.insert(textInsertion("first")).itemID, second = try await rig.store.insert(textInsertion("second")).itemID
        try await listening { said in
            try await rig.open()
            rig.controller.choose(first)
            rig.controller.choose(second)
            try await rig.wait { !said.messages.isEmpty }
            try await Task.sleep(for: .milliseconds(150))
            #expect(said.messages == ["Copied to clipboard"] && rig.copied == "second" && !rig.controller.isVisible)
            #expect(rig.fixture.capture.pasteboard.writeRequests.count == 1)
            // One that is finished when the panel is gone already still says so.
            await rig.panel.copyPlainText(first)
            try await rig.wait { said.messages.count > 1 }
            #expect(said.messages.last == "Copied as plain text" && !rig.controller.isVisible)
            // The next opening is as good as any other.
            try await rig.open()
            #expect(rig.controller.isVisible && rig.isKey && rig.panel.statusMessage == nil)
            try await rig.close()
        }
    }

    @Test("A note that takes its time does not replace what was copied after it, and leaves a panel alone that was opened again", arguments: [false, true])
    func slowNote(somethingElseIsCopied: Bool) async throws {
        let runner = FakeNotesRunner.sample()
        let rig = try await WindowRig(notes: runner), notes = rig.fixture.notes
        let card = try await rig.store.insert(textInsertion("card")).itemID
        await notes.connect()
        rig.panel.setSection(.notes)
        let note = try #require(notes.pasteTarget)
        await runner.holdContentReads()
        try await listening { said in
            try await rig.open()
            let copying = Task { await notes.copyText(of: note) }
            // Nothing seems to happen, so Kopi is closed and opened again.
            try await Task.sleep(for: .milliseconds(40))
            rig.panel.setSection(.all)
            try await rig.close()
            try await rig.open()
            if somethingElseIsCopied {
                rig.controller.choose(card)
                try await rig.wait { !said.messages.isEmpty }
                #expect(rig.copied == "card")
                try await rig.open()
            }
            await runner.releaseContentReads()
            #expect(await copying.value == !somethingElseIsCopied)
            try await Task.sleep(for: .milliseconds(60))
            #expect((rig.copied == "card") == somethingElseIsCopied && rig.controller.isVisible && rig.isKey)
            #expect(said.messages.filter { $0.hasPrefix("Copied") }.count == (somethingElseIsCopied ? 1 : 0))
            #expect(somethingElseIsCopied ? notes.statusMessage?.hasPrefix("Something else") == true : rig.panel.statusMessage?.text == "Note copied with formatting")
            try await rig.close()
        }
    }

    @Test("What was filled into a snippet stays when the same one is chosen again outside of the panel")
    func keptSnippet() async throws {
        let rig = try await WindowRig()
        let snippet = try await rig.store.insert(textInsertion("Hi {{name}}, see you in {{city}} on {{date}}", destination: .collection)).itemID
        let other = try await rig.store.insert(textInsertion("Dear {{name}}", destination: .collection)).itemID
        try await rig.open()
        rig.controller.choose(snippet)
        try await rig.wait { rig.panel.templateDraft != nil }
        rig.panel.templateDraft?.values["name"] = "Ada Lovelace"
        // The city is looked up in another application.
        rig.controller.dismiss(restoreFocus: false, reason: "clicked in another application")
        try await rig.wait { !rig.controller.isClosing }
        await rig.controller.use(snippet)
        try await rig.wait { !rig.controller.isOpening }
        #expect(rig.controller.isVisible && rig.panel.templateDraft?.values["name"] == "Ada Lovelace" && rig.panel.templateDraft?.values["city"] == "")
        // Another one begins empty, also where its blanks have the same names.
        await rig.controller.use(other)
        #expect(rig.panel.templateDraft?.itemID == other && rig.panel.templateDraft?.values["name"] == "")
        rig.panel.closeSheet()
        try await rig.close()
    }

    @Test("When something is missing, the panel stays to say so", arguments: [false, true])
    func incomplete(pastesDirectly: Bool) async throws {
        let rig = try await WindowRig { $0.pastesDirectly = pastesDirectly }
        let workspace = rig.fixture.capture.workspace
        let kept = try workspace.writeFile("kept.txt", contents: "1"), moved = try workspace.writeFile("moved.txt", contents: "2")
        let files = try await rig.store.insert(fileInsertion([kept, moved])).itemID
        try FileManager.default.removeItem(at: moved)
        try await rig.open()
        for isMarked in [false, true] {
            rig.panel.showStatus("")
            if isMarked { rig.panel.toggleMark(files) }
            #expect(rig.controller.handleKeyDown(rig.key(36, "\r")))
            try await rig.wait { rig.panel.statusMessage?.text != "" }
            #expect(rig.panel.statusMessage?.isError == true && rig.panel.statusMessage?.text.hasPrefix("Copied 1 of 2 files") == true)
        }
        try await Task.sleep(for: .milliseconds(100))
        // The same when nothing can be copied.
        try FileManager.default.removeItem(at: kept)
        rig.panel.showStatus("")
        rig.controller.choose(files)
        try await rig.wait { rig.panel.statusMessage?.text != "" }
        #expect(rig.panel.statusMessage?.isError == true && rig.controller.isVisible && rig.isKey && rig.pastes == 0)
        try await rig.close()
    }

    @Test("Something that is being written stays open, whatever is copied beside it")
    func draft() async throws {
        let rig = try await WindowRig()
        rig.panel.setSection(.passwords)
        try await rig.open()
        rig.panel.passwords.beginCreate()
        rig.panel.passwords.draft?.title = "Bank"
        rig.panel.didCopy("Password copied")
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.controller.isVisible && rig.panel.passwords.draft?.title == "Bank" && !rig.panel.showsSavePrompt)
        #expect(rig.panel.statusMessage?.text == "Password copied")
        rig.panel.passwords.discardDraft()
        try await rig.close()
    }

    @Test("An offer to undo a deletion outlives a copy, and any other message does not")
    func undoRemains() async throws {
        let rig = try await WindowRig()
        let card = try await rig.store.insert(textInsertion("card")).itemID, deleted = try await rig.store.insert(textInsertion("deleted")).itemID
        try await rig.open()
        rig.panel.showStatus("Reading the text…", duration: .seconds(60))
        rig.controller.choose(card)
        try await rig.wait { !rig.controller.isVisible && !rig.controller.isClosing }
        #expect(rig.panel.statusMessage == nil)
        try await rig.open()
        await rig.panel.delete(deleted)
        rig.controller.choose(card)
        try await rig.wait { !rig.controller.isVisible && !rig.controller.isClosing }
        #expect(rig.panel.statusMessage?.offersUndo == true && rig.panel.canUndoDeletion)
    }

    @Test("Text selected in a preview closes the panel when it is copied, and text in a field does not")
    func selectedText() async throws {
        let rig = try await WindowRig()
        try await listening { said in
            // Nothing is open, as when text is copied in the Settings window.
            rig.controller.textWasCopied()
            try await rig.open()
            let window = try #require(rig.controller.panel), view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
            #expect(rig.searchHasKeyboard)
            rig.controller.textWasCopied()
            view.string = "Some text"
            window.contentView?.addSubview(view)
            for (isEditable, length) in [(true, 4), (false, 0), (false, 4)] {
                #expect(rig.controller.isVisible && said.messages.isEmpty)
                view.isEditable = isEditable
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: 0, length: length))
                rig.controller.textWasCopied()
            }
            #expect(!rig.controller.isVisible && !rig.isKey)
            try await rig.wait { !said.messages.isEmpty }
            #expect(said.messages == ["Selected text copied"])
            view.removeFromSuperview()
        }
    }

    @Test("Every way to close the panel gives the keyboard back at once, except on the way to another window")
    func keyboard() async throws {
        let rig = try await WindowRig()
        for restores in [true, false] {
            try await rig.open()
            rig.controller.dismiss(restoreFocus: restores)
            #expect(rig.controller.isClosing && rig.controller.panel?.isVisible == true && rig.isKey == !restores)
            try await rig.wait { !rig.controller.isClosing }
            #expect(rig.controller.panel?.isVisible == false && !rig.isKey)
        }
    }

    @Test("The key that closes the panel ends in it, and the keyboard goes back right after", arguments: [UInt16(36), 53])
    func release(_ code: UInt16) async throws {
        let rig = try await WindowRig()
        try await rig.store.insert(textInsertion("card"))
        for ending in [rig.key(code, type: .keyUp), rig.key(55, "", .command, type: .flagsChanged), nil] {
            try await rig.open()
            #expect(rig.controller.handleKeyDown(rig.key(code)))
            try await rig.wait { rig.controller.isClosing }
            #expect(rig.isKey)
            // The end of a letter typed just before is not what is waited for.
            rig.controller.panel?.sendEvent(rig.key(0, "a", type: .keyUp))
            #expect(rig.isKey)
            if let ending {
                // It is let go, or ⌘ goes down for ⌘V.
                rig.controller.panel?.sendEvent(ending)
                #expect(!rig.isKey && rig.controller.isClosing && rig.controller.panel?.isVisible == true)
            }
            if ending == nil {
                // Held for longer than the panel needs to go, it can be seen no more, and waits for the end of the key.
                try await rig.wait { rig.controller.panel?.alphaValue == 0 }
                try await Task.sleep(for: .milliseconds(100))
                #expect(rig.isKey && rig.controller.isClosing && rig.controller.panel?.alphaValue == 0 && !rig.controller.isVisible)
                rig.controller.panel?.sendEvent(rig.key(code, type: .keyUp))
            }
            try await rig.wait { !rig.controller.isClosing }
            #expect(!rig.isKey && rig.controller.panel?.isVisible == false && rig.controller.panel?.alphaValue == 1)
        }
        guard code == 36 else { return }
        // One that never seems to end, for instance because another program took the end of it, does not keep the panel.
        try await rig.open()
        #expect(rig.controller.handleKeyDown(rig.key(code)))
        try await rig.wait { rig.controller.isClosing }
        try await rig.wait { !rig.controller.isClosing }
        #expect(!rig.isKey && !rig.controller.isClosing && rig.controller.panel?.isVisible == false)
        // A key that does not close it changes nothing when it is let go.
        try await rig.open()
        #expect(rig.controller.handleKeyDown(rig.key(49, " ")))
        rig.controller.panel?.sendEvent(rig.key(49, " ", type: .keyUp))
        #expect(rig.isKey && rig.controller.isVisible)
        rig.panel.closePreview()
        try await rig.close()
    }

    @Test("The wheel gives the keyboard back as soon as a card is chosen on it")
    func wheel() async throws {
        let rig = try await WindowRig()
        var window: KopiPanel?
        rig.wheel.makePanel = {
            let panel = OffstagePanel.makeOffstage()
            window = panel
            return panel
        }
        try await rig.store.insert(textInsertion("card"))
        rig.wheel.pointer = { NSPoint(x: 600, y: 400) }
        for _ in 0..<2 {
            rig.wheel.show()
            try await rig.wait { !rig.wheel.state.loading }
            #expect(window?.isKeyWindow == true)
            _ = rig.wheel.handleKey(rig.key(18, "1"))
            _ = rig.wheel.handleKey(rig.key(36))
            #expect(!rig.wheel.isOpen && window?.isKeyWindow == true)
            window?.sendEvent(rig.key(36, type: .keyUp))
            #expect(window?.isVisible == true && window?.isKeyWindow == false)
            try await rig.wait { window?.isVisible == false && rig.copied != nil }
            #expect(rig.copied == "card" && window?.isVisible == false)
        }
    }
}
