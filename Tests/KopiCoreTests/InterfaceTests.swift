import AppKit
import SwiftUI
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Interface details")
@MainActor
struct InterfaceTests {
    @Test("Times on cards are short enough never to be cut off")
    func shortTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func short(_ secondsAgo: Double) -> String { CardTimestamp.short(for: now.addingTimeInterval(-secondsAgo), now: now, calendar: calendar) }
        #expect(short(5) == "now")
        // A clock that was set back must not show a negative time.
        #expect(short(-500) == "now")
        #expect(short(300) == "5m")
        #expect(short(3 * 3600) == "3h")
        #expect(short(26 * 3600) == "Yesterday")
        #expect(short(20 * 86_400) == "Oct 25")
        #expect(short(400 * 86_400).contains("2022"))
        for seconds in stride(from: 0.0, to: 700 * 86_400, by: 40_000) { #expect(short(seconds).count <= 12) }
    }

    @Test("The introduction greets new users once, and nobody who knows Kopi already")
    func welcome() async throws {
        #expect(KopiSettings().hasSeenWelcome == false)
        #expect(try JSONDecoder().decode(KopiSettings.self, from: Data("{}".utf8)).hasSeenWelcome)

        let new = try await AppFixture()
        #expect(await new.panel.welcomeIfNew())
        #expect(new.panel.showsWelcome)
        new.panel.dismissWelcome()
        #expect(!new.panel.showsWelcome)
        #expect(await new.panel.welcomeIfNew() == false)

        let known = try await AppFixture()
        _ = try await known.capture.workspace.store.insert(textInsertion("an old card"))
        #expect(await known.panel.welcomeIfNew() == false)
        #expect(known.settings.settings.hasSeenWelcome)
    }

    @Test("A preview knows the point of the panel it grows out of")
    func previewOrigin() async throws {
        let area = CGRect(x: 20, y: 100, width: 800, height: 400)
        let centre = try #require(PointerInPanel.unitPoint(CGPoint(x: 420, y: 300), in: area, surface: CGSize(width: 200, height: 100)))
        #expect(centre == UnitPointValue(x: 0.5, y: 0.5))
        let corner = try #require(PointerInPanel.unitPoint(CGPoint(x: 320, y: 250), in: area, surface: CGSize(width: 200, height: 100)))
        #expect(corner == UnitPointValue(x: 0, y: 0))
        #expect(PointerInPanel.unitPoint(.zero, in: area, surface: .zero) == nil)

        let fixture = try await AppFixture()
        let id = try await fixture.capture.workspace.store.insert(textInsertion("clicked")).itemID
        await fixture.panel.openPreview(id, from: CGPoint(x: 12, y: 34))
        #expect(fixture.panel.previewOrigin == CGPoint(x: 12, y: 34))
        fixture.panel.closePreview()
        // Opened from the keyboard, it comes from nowhere in particular.
        await fixture.panel.openPreview(id)
        #expect(fixture.panel.previewOrigin == nil)
    }

    @Test("The shortcut bar leaves out what does not fit, never half of it")
    func fittingHints() {
        let widths: [CGFloat] = [50, 60, 70]
        #expect(FittingRow.count(of: widths, fitting: 204, spacing: 12) == 3)
        #expect(FittingRow.count(of: widths, fitting: 203, spacing: 12) == 2)
        #expect(FittingRow.count(of: widths, fitting: 122, spacing: 12) == 2)
        #expect(FittingRow.count(of: widths, fitting: 121, spacing: 12) == 1)
        #expect(FittingRow.count(of: widths, fitting: 10, spacing: 12) == 0)
        #expect(FittingRow.count(of: [], fitting: 10, spacing: 12) == 0)
    }

    @Test("Applications that are gone have no icon, and asking again is free")
    func appIcons() {
        #expect(AppIcons.icon(for: nil) == nil)
        #expect(AppIcons.icon(for: "com.example.never-installed") == nil)
        #expect(AppIcons.menuImage(for: "com.example.never-installed") == nil)
        if let finder = AppIcons.icon(for: "com.apple.finder") {
            #expect(finder.width == 32 && finder.height == 32)
            #expect(AppIcons.icon(for: "com.apple.finder") === finder)
        }
    }
}
