import AppKit
import Foundation
import GRDB
import Testing

@testable import Kopi
@testable import KopiCore

@Suite("Backups")
struct HistoryBackupTests {
    private struct Source {
        let workspace: TempWorkspace
        let backup: URL
        let folder: ClipFolder
        let text: ClipboardItemID, picture: ClipboardItemID, file: ClipboardItemID, collected: ClipboardItemID, deleted: ClipboardItemID
    }

    /// A history with something of everything.
    private func makeSource() async throws -> Source {
        let workspace = try TempWorkspace()
        let store = workspace.store
        let text = try await store.insert(textInsertion("an old note about coffee", capturedAt: Date(timeIntervalSinceNow: -400 * 86_400))).itemID
        _ = try await store.edit(.label("Beans"), for: text)
        let asset = try await workspace.assetStore.importData(pngData(width: 31, height: 17), kind: .image, fileExtension: "png")
        let picture = try await store.insert(imageInsertion(asset: asset.reference)).itemID
        let file = try await store.insert(fileInsertion([try workspace.writeFile("Report 1.txt", contents: "figures")])).itemID
        _ = try await store.setPinned(true, for: file)
        let folder = try await store.saveFolder(ClipFolder(name: "Work"))
        let collected = try await store.insert(textInsertion("Hi {{name}}", destination: .collection)).itemID
        try await store.setFolder(folder.id, for: [collected])
        let deleted = try await store.insert(textInsertion("deleted secret")).itemID
        try await store.moveToTrash([deleted])
        return Source(workspace: workspace, backup: workspace.root.appendingPathComponent("Kopi.kopibackup"), folder: folder, text: text, picture: picture, file: file, collected: collected, deleted: deleted)
    }

    @Test("A backup brings everything back on another Mac, as it was")
    func roundTrip() async throws {
        let source = try await makeSource()
        let written = try await source.workspace.store.writeBackup(to: source.backup)
        #expect(written == HistoryBackupReport(cards: 4))
        let target = try TempWorkspace()
        // Rows of another database have the same numbers.
        for index in 0..<6 { try await target.store.insert(textInsertion("card \(index)")) }
        #expect(try await target.store.restoreBackup(from: source.backup) == HistoryBackupReport(cards: 4))
        for id in [source.text, source.picture, source.file, source.collected] {
            let before = try #require(await source.workspace.store.detail(for: id)), after = try #require(await target.store.detail(for: id))
            #expect(after.representations == before.representations && after.fileReferences == before.fileReferences)
            #expect(after.summary.label == before.summary.label && after.summary.isPinned == before.summary.isPinned && after.summary.createdAt == before.summary.createdAt)
            #expect(after.summary.isCollection == before.summary.isCollection && after.summary.fingerprint == before.summary.fingerprint)
        }
        let image = try #require(await target.store.detail(for: source.picture)?.representations.first?.asset)
        #expect(try await target.assetStore.readData(for: image) == pngData(width: 31, height: 17))
        // The copy Kopi keeps of a pinned file came along, and the file is found by what it is called.
        let kept = try #require(await target.store.detail(for: source.file)?.fileReferences.first?.snapshot)
        #expect(try String(contentsOf: target.assetStore.fileURL(for: kept), encoding: .utf8) == "figures")
        #expect(try await target.store.folders().map(\.name) == ["Work"])
        #expect(try await target.store.page(HistoryQuery(text: "coffee")).itemIDs == [source.text])
        #expect(try await target.store.page(HistoryQuery(text: "secret")).itemIDs.isEmpty)
        #expect(try await target.store.trashCount() == 0)
        #expect(try await target.store.statistics().itemCount == 10)
    }

    @Test("Bringing a backup back a second time adds nothing, and never takes anything away")
    func onlyAdds() async throws {
        let source = try await makeSource()
        let store = source.workspace.store
        try await store.writeBackup(to: source.backup)
        try await store.moveToTrash([source.picture])
        _ = try await store.edit(.label("Changed since"), for: source.text)
        // The same words copied on this Mac are the same card.
        #expect(try await store.restoreBackup(from: source.backup) == HistoryBackupReport(cards: 1, alreadyThere: 3))
        #expect(try await store.summary(for: source.text)?.label == "Changed since")
        #expect(try await store.summary(for: source.picture) != nil)
        #expect(try await store.trashedItems().map(\.id) == [source.deleted])
        #expect(try await store.restoreBackup(from: source.backup) == HistoryBackupReport(alreadyThere: 4))
        // Written over an existing backup, the new one takes its place.
        try await store.delete(source.text)
        #expect(try await store.writeBackup(to: source.backup).cards == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: source.workspace.root.path).filter { $0.hasSuffix("kopibackup") }.count == 1)
    }

    @Test("Cards whose time is over stay when they are brought back, in their order, and folders of the same name are one")
    func expired() async throws {
        let source = try await makeSource()
        let older = try await source.workspace.store.insert(textInsertion("older still", capturedAt: Date(timeIntervalSinceNow: -500 * 86_400))).itemID
        try await source.workspace.store.writeBackup(to: source.backup)
        let target = try TempWorkspace()
        _ = try await target.store.setRetention(.sevenDays)
        let folder = try await target.store.saveFolder(ClipFolder(name: "work"))
        try await target.store.restoreBackup(from: source.backup)
        _ = try await target.store.runCleanup()
        let order = try await target.store.page(HistoryQuery()).itemIDs
        #expect(order.contains(source.text) && order.contains(older) && order.firstIndex(of: source.text)! < order.firstIndex(of: older)!)
        #expect(try await target.store.folders().map(\.id) == [folder.id])
        #expect(try await target.store.summary(for: source.collected)?.folderID == folder.id)
    }

    @Test("A backup of the collection holds nothing else, not even in the empty parts of its file")
    func onlyCollection() async throws {
        let source = try await makeSource()
        #expect(try await source.workspace.store.writeBackup(to: source.backup, onlyCollection: true).cards == 1)
        let database = try Data(contentsOf: source.backup.appendingPathComponent("Kopi.sqlite"))
        for secret in ["coffee", "deleted secret", "Report 1"] { #expect(database.range(of: Data(secret.utf8)) == nil, "\(secret)") }
        #expect(database.range(of: Data("Hi {{name}}".utf8)) != nil)
        #expect(!FileManager.default.fileExists(atPath: source.backup.appendingPathComponent("Assets").path))
    }

    @Test("Missing and exchanged files are noticed")
    func damagedFiles() async throws {
        let source = try await makeSource()
        try await source.workspace.store.writeBackup(to: source.backup)
        let files = try #require(FileManager.default.enumerator(at: source.backup.appendingPathComponent("Assets"), includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        #expect(files.count == 2)
        for file in files { try Data("something else".utf8).write(to: file) }
        let target = try TempWorkspace()
        let report = try await target.store.restoreBackup(from: source.backup)
        // A picture without its bytes is nothing. The card of the file still says where that was.
        #expect(report == HistoryBackupReport(cards: 3, missingFiles: 2))
        #expect(try await target.store.summary(for: source.picture) == nil)
        #expect(try await target.store.detail(for: source.file)?.fileReferences.first?.snapshot == nil)
        #expect(try await target.store.statistics().assetCount == 0)
    }

    @Test("What is no backup, or one of the future, is refused and left alone")
    func refused() async throws {
        let workspace = try TempWorkspace()
        let folder = workspace.root.appendingPathComponent("Holiday", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await #expect(throws: HistoryBackupError.notABackup) { try await workspace.store.restoreBackup(from: folder) }
        let database = folder.appendingPathComponent("Kopi.sqlite")
        try Data("no database at all, but long enough to look like one could be here".utf8).write(to: database)
        await #expect(throws: HistoryBackupError.notABackup) { try await workspace.store.restoreBackup(from: folder) }
        try FileManager.default.removeItem(at: database)
        try await workspace.store.insert(textInsertion("card"))
        let backup = workspace.root.appendingPathComponent("a.kopibackup")
        try await workspace.store.writeBackup(to: backup)
        let queue = try DatabaseQueue(path: backup.appendingPathComponent("Kopi.sqlite").path)
        try await queue.write { db in try db.execute(sql: "INSERT INTO grdb_migrations(identifier) VALUES ('v99')") }
        try queue.close()
        let before = try Data(contentsOf: backup.appendingPathComponent("Kopi.sqlite"))
        await #expect(throws: HistoryBackupError.newerVersion) { try await workspace.store.restoreBackup(from: backup) }
        #expect(try Data(contentsOf: backup.appendingPathComponent("Kopi.sqlite")) == before)
    }

    @Test("A history that began with one of the first versions can be backed up and restored like any other")
    func earlySteps() async throws {
        let workspace = try TempWorkspace(), target = try TempWorkspace()
        let id = try await workspace.store.insert(textInsertion("card")).itemID
        // Two steps of version 0.2 and before, which later ones know nothing about.
        try await workspace.store.pool.write { db in
            try db.execute(sql: "INSERT INTO grdb_migrations(identifier) VALUES ('v3_copily_metadata'), ('v4_kopi_metadata')")
        }
        #expect(try await workspace.reopenStore().count() == 1)
        let backup = workspace.root.appendingPathComponent("a.kopibackup")
        try await workspace.store.writeBackup(to: backup)
        #expect(try await target.store.restoreBackup(from: backup).cards == 1)
        #expect(try await target.store.summary(for: id) != nil)
    }

    @Test("Two cards of the same content both come back, wherever they are in the backup, and so does a folder without cards")
    func twins() async throws {
        let source = try TempWorkspace()
        let start = Date(timeIntervalSinceNow: -1_000)
        let first = try await source.store.insert(textInsertion("alpha", capturedAt: start)).itemID
        // More than are restored in one go.
        for index in 0..<60 { try await source.store.insert(textInsertion("filler \(index)", capturedAt: start.addingTimeInterval(Double(index + 1)))) }
        let second = try await source.store.insert(textInsertion("beta", capturedAt: start.addingTimeInterval(100))).itemID
        _ = try await source.store.edit(ClipboardItemEdit(label: "Keep me", plainText: "alpha"), for: second)
        _ = try await source.store.setPinned(true, for: second)
        _ = try await source.store.saveFolder(ClipFolder(name: "Empty one"))
        let backup = source.root.appendingPathComponent("b.kopibackup")
        try await source.store.writeBackup(to: backup)
        let target = try TempWorkspace()
        #expect(try await target.store.restoreBackup(from: backup) == HistoryBackupReport(cards: 62))
        #expect(try await target.store.summary(for: first) != nil)
        let kept = try #require(await target.store.summary(for: second))
        #expect(kept.isPinned && kept.label == "Keep me")
        #expect(try await target.store.folders().map(\.name) == ["Empty one"])
        #expect(try await target.store.restoreBackup(from: backup) == HistoryBackupReport(alreadyThere: 62))
    }

    @Test("A copy of the same words does not stand in for a card with a label or a pin")
    func labelledTwin() async throws {
        let source = try TempWorkspace(), target = try TempWorkspace()
        let labelled = try await source.store.insert(textInsertion("alpha")).itemID, plain = try await source.store.insert(textInsertion("beta")).itemID
        _ = try await source.store.edit(.label("Address"), for: labelled)
        let backup = source.root.appendingPathComponent("b.kopibackup")
        try await source.store.writeBackup(to: backup)
        for text in ["alpha", "beta"] { try await target.store.insert(textInsertion(text)) }
        #expect(try await target.store.restoreBackup(from: backup) == HistoryBackupReport(cards: 1, alreadyThere: 1))
        #expect(try await target.store.summary(for: labelled)?.label == "Address")
        #expect(try await target.store.summary(for: plain) == nil)
    }

    @Test("What is deleted while a backup is written is still in it, with its picture")
    func deletedMeanwhile() async throws {
        let workspace = try TempWorkspace()
        var pictures: [ClipboardItemID] = []
        for index in 0..<150 {
            let asset = try await workspace.assetStore.importData(pngData(width: 8 + index, height: 6), kind: .image, fileExtension: "png")
            pictures.append(try await workspace.store.insert(imageInsertion(asset: asset.reference)).itemID)
        }
        let backup = workspace.root.appendingPathComponent("b.kopibackup"), ids = pictures
        async let report = workspace.store.writeBackup(to: backup)
        try await Task.sleep(for: .milliseconds(4))
        try await workspace.store.delete(ids)
        let written = try await report
        let target = try TempWorkspace()
        let restored = try await target.store.restoreBackup(from: backup)
        #expect(written.missingFiles == 0 && restored.missingFiles == 0 && restored.cards == written.cards)
    }
}
