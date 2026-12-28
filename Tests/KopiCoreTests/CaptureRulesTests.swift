import Foundation
import Testing

@testable import KopiCore

@Suite("Copies left out because of their content")
struct CaptureRulesTests {
    @Test("Numbers of payment cards are recognised however they are written", arguments: [
        "4111111111111111", "4111 1111 1111 1111", "5500-0000-0000-0004", "3400 000000 00009", "My card is 6011 0000 0000 0004, thanks",
        "Card: 4111 1111 1111 1111 12/27 123", "no. 12 4111 1111 1111 1111", "30569309025904", "Visa\t4012888888881881\n"
    ])
    func cardNumbers(text: String) { #expect(CaptureRules(skipsCardNumbers: true).excludes(text)) }

    @Test("Other long numbers are not taken for a card", arguments: [
        "4111111111111112", "1234567890123456", "+49 170 1234567", "2026-12-22 14:30:00", "978-3-16-148410-0", "1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6",
        "4111  1111  1111  1111", "00 11 22 33 44 55 66 77", "9999999999999999999999", "DE89 3704 0044 0532 0130 00", "41111111111111111111", "", "- - -"
    ])
    func otherNumbers(text: String) { #expect(!CaptureRules(skipsCardNumbers: true).excludes(text)) }

    @Test("Words are found in any case, and expressions between slashes")
    func texts() {
        let rules = CaptureRules(ignoredTexts: ["Geheim ", "/sk-[a-z0-9]{8,}/", "", "a/b"])
        #expect(rules.excludes("streng GEHEIM") && rules.excludes("key: SK-abcd1234") && rules.excludes("see a/b"))
        #expect(!rules.excludes("sk-abc") && !rules.excludes("ordinary") && !rules.excludes(nil))
        #expect(!CaptureRules(skipsCardNumbers: false, ignoredTexts: ["  "]).excludes("text"))
        #expect(CaptureRules.isValid("/a(b/") == false && CaptureRules.isValid("a(b") && CaptureRules.isValid("//") && !CaptureRules.isValid(" "))
    }

    @Test("An expression that never comes to an end does not hold up saving")
    func endlessExpression() {
        let time = ContinuousClock().measure {
            _ = CaptureRules(ignoredTexts: ["/^(a+)+$/"]).excludes(String(repeating: "a", count: 40) + "!")
        }
        #expect(time < .seconds(3), "took \(time)")
    }

    @Test("A copy that breaks a rule is not saved, and leaves no file behind")
    func capture() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        await harness.service.setRules(CaptureRules(skipsCardNumbers: true, ignoredTexts: ["secret"]))
        for text in ["the secret plan", "4111 1111 1111 1111"] {
            harness.pasteboard.copyText(text)
            #expect(await harness.service.tick() == .ruledOut(changeCount: harness.pasteboard.changeCount))
        }
        harness.pasteboard.copy([PasteboardItemSnapshot(flavours: [PasteboardFlavour(type: "public.html", string: "<b>sec</b>ret")])])
        #expect(await harness.service.tick() == .ruledOut(changeCount: harness.pasteboard.changeCount))
        #expect(try await harness.workspace.store.count() == 0)
        // It is not looked at again and again, and what the user collects on purpose is kept.
        #expect(await harness.service.tick() == .unchanged(changeCount: harness.pasteboard.changeCount))
        try await harness.service.captureClipboard(into: .collection)
        harness.pasteboard.copyText("ordinary")
        await harness.service.tick()
        #expect(try await harness.workspace.store.count() == 2)
    }

    @Test("Taking the formatting off leaves the text, or the paths of files, and never touches a password")
    func removingFormatting() async throws {
        let harness = try await CaptureHarness()
        await harness.service.start()
        func item(_ flavours: [(String, String)]) -> PasteboardItemSnapshot { PasteboardItemSnapshot(flavours: flavours.map { PasteboardFlavour(type: $0.0, string: $0.1) }) }
        func text() -> String? { harness.pasteboard.items.count == 1 ? harness.pasteboard.items.first?.string(for: "public.utf8-plain-text") : nil }

        harness.pasteboard.copy([item([("public.html", "<b>Hello</b> you"), ("public.utf8-plain-text", "Hello you")])])
        #expect(try await harness.service.removeFormatting())
        #expect(text() == "Hello you" && harness.pasteboard.items.first?.flavours.count == 1)
        // It is Kopi's own copy, which is not saved once more.
        if case .ownCopy = await harness.service.tick() {} else { Issue.record("captured its own copy") }

        harness.pasteboard.copy([item([("public.html", "<p>Only <i>formatted</i></p>")])])
        #expect(try await harness.service.removeFormatting())
        #expect(text() == "Only formatted")
        harness.pasteboard.copy([item([("public.file-url", "file:///tmp/a%20b.txt")]), item([("public.file-url", "file:///tmp/c.txt")])])
        #expect(try await harness.service.removeFormatting())
        #expect(text() == "/tmp/a b.txt\n/tmp/c.txt")
        harness.pasteboard.copy([item([("public.png", "not text")])])
        #expect(try await !harness.service.removeFormatting())

        harness.pasteboard.copy([item([("public.utf8-plain-text", "hunter2"), (ConfidentialPasteboardMarker.concealed, "")])])
        await harness.service.setSkipsConfidentialCopies(false)
        let writes = harness.pasteboard.writeRequests.count
        await #expect(throws: ClipboardServiceError.confidentialContent) { try await harness.service.removeFormatting() }
        #expect(harness.pasteboard.writeRequests.count == writes)
    }
}
