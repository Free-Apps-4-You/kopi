import AppKit
import Foundation
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Review findings in Settings and the menu bar", .serialized)
@MainActor
struct ReviewSettingsFeatureUITests {
    @MainActor private struct Fixture {
        let workspace: TempWorkspace
        let environment: AppEnvironment
        let model: SettingsViewModel
        var store: HistoryStore { environment.store }
    }

    private func make() async throws -> Fixture {
        let workspace = try TempWorkspace()
        let environment = try AppEnvironment.showcase(rootDirectory: workspace.root.appendingPathComponent("App", isDirectory: true), defaults: MemoryDefaults(), pasteboard: FakePasteboard())
        let model = SettingsViewModel(environment: environment)
        await model.load()
        return Fixture(workspace: workspace, environment: environment, model: model)
    }

    @Test("A rule that would remove cards at once asks first, and says how many")
    func rulesAskFirst() async throws {
        let fixture = try await make()
        let model = fixture.model
        await model.requestRetention(.ninetyDays)
        #expect(model.pendingRule == nil && model.retention == .ninetyDays)
        for age in [40.0, 50, 1] { try await fixture.store.insert(textInsertion("card of \(age)", capturedAt: Date(timeIntervalSinceNow: -age * 86_400))) }
        await model.requestRetention(.thirtyDays)
        let rule = try #require(model.pendingRule)
        #expect(rule.title == "Remove 2 cards now?" && rule.message.contains("30 days") && model.retention == .ninetyDays)
        #expect(try await fixture.store.statistics().itemCount == 3)
        await rule.apply()
        #expect(model.retention == .thirtyDays)
        #expect(try await fixture.store.statistics().itemCount == 1)
    }

    @Test("Shortcuts that collide, or that others need, are refused with a reason")
    func shortcuts() async throws {
        let fixture = try await make()
        let model = fixture.model, settings = fixture.environment.settings
        let before = settings.settings.hotkey
        for (hotkey, reason) in [(settings.settings.pasteQueueHotkey, "already"), (HotkeyDefinition(keyCode: 8, modifiers: .command, keyLabel: "C"), "belongs to the application in front"),
                                 (HotkeyDefinition(keyCode: 40, modifiers: .shift, keyLabel: "K"), "needed for typing")] {
            model.setHotkey(hotkey, for: .open)
            #expect(model.message?.contains(reason) == true && settings.settings.hotkey == before, "\(hotkey.displayString)")
        }
        let free = HotkeyDefinition(keyCode: 40, modifiers: [.control, .option], keyLabel: "K")
        model.setHotkey(free, for: .open)
        #expect(settings.settings.hotkey == free)
        model.setHotkey(free, for: .plainPaste)
        #expect(settings.settings.plainPasteHotkey != free && model.message?.contains("Open Kopi") == true)
    }

    @Test("Texts to leave out are checked when they are added")
    func ignoredTexts() async throws {
        let fixture = try await make()
        fixture.model.addIgnoredText("/(unfinished/")
        #expect(fixture.environment.settings.settings.ignoredTexts.isEmpty && fixture.model.message?.contains("not complete") == true)
        fixture.model.addIgnoredText("  internal only ")
        fixture.model.addIgnoredText("internal only")
        #expect(fixture.environment.settings.settings.ignoredTexts == ["internal only"])
    }

    @Test("A backup says what it holds, and what came back")
    func backup() async throws {
        let fixture = try await make()
        for index in 0..<3 { try await fixture.store.insert(textInsertion("card \(index)")) }
        let url = fixture.workspace.root.appendingPathComponent("Kopi 2026-12-23.kopibackup")
        await fixture.model.writeBackup(to: url, onlyCollection: false)
        #expect(fixture.model.message == "Backed up 3 cards." && !fixture.model.isBackingUp)
        _ = try await fixture.store.clearHistory()
        try await fixture.store.insert(textInsertion("card 2"))
        await fixture.model.restoreBackup(from: url)
        #expect(fixture.model.message == "Restored 2 cards. You had 1 already.")
        #expect(fixture.model.statistics?.itemCount == 3)
        await fixture.model.restoreBackup(from: url)
        #expect(fixture.model.message == "You have everything in this backup already.")
        await fixture.model.restoreBackup(from: fixture.workspace.root)
        #expect(fixture.model.message == "That is not a backup made by Kopi, or it is damaged.")
    }

    @Test("The menu bar names the last copies in a line each")
    func menuItems() async throws {
        let workspace = try TempWorkspace()
        let long = try await workspace.store.insert(textInsertion("A first line\nand a second one that goes on for quite a while longer")).summary
        let color = try await workspace.store.insert(textInsertion("#336699")).summary
        let items = MenuBarController.items(for: [long, color], target: NSObject(), action: #selector(NSText.copy(_:)))
        #expect(items.map(\.title) == ["A first line and a second one that goes on fo…", "#336699"])
        #expect(items.map(\.keyEquivalent) == ["1", "2"] && items.map { $0.representedObject as? String } == [long.id.rawValue, color.id.rawValue])
        #expect(items.allSatisfy { $0.image != nil })
    }
}
