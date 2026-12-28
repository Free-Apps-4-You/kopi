import Foundation
import KopiCore

/// A folder being created or changed.
struct FolderDraft: Identifiable, Equatable {
    var folder: ClipFolder
    let isNew: Bool
    /// Cards that move into the folder once it exists.
    var itemIDs: [ClipboardItemID] = []
    var error: String?
    var id: ClipFolderID { folder.id }
}

/// Folders of the collection.
extension PanelViewModel {
    var selectedFolder: ClipFolder? { folders.first { $0.id == selectedFolderID } }

    func folder(of item: ClipboardItemSummary) -> ClipFolder? {
        item.folderID.flatMap { id in folders.first { $0.id == id } }
    }

    func reloadFolders() async {
        guard let loaded = try? await store.folders() else { return }
        if folders != loaded { folders = loaded }
        if let selectedFolderID, !loaded.contains(where: { $0.id == selectedFolderID }) { setFolder(nil) }
    }

    func beginNewFolder(for itemIDs: [ClipboardItemID] = []) {
        // A colour that is not in use yet makes the new folder easy to tell apart.
        let used = Set(folders.map(\.tint))
        let tint = ClipFolder.Tint.allCases.first { !used.contains($0) } ?? .teal
        folderDraft = FolderDraft(folder: ClipFolder(name: "", tint: tint), isNew: true, itemIDs: itemIDs)
    }

    func beginEditingFolder(_ folder: ClipFolder) { folderDraft = FolderDraft(folder: folder, isNew: false) }

    func saveFolder() async {
        guard var draft = folderDraft else { return }
        do {
            let saved = try await store.saveFolder(draft.folder)
            folderDraft = nil
            await reloadFolders()
            if !draft.itemIDs.isEmpty { await move(draft.itemIDs, to: saved.id) }
            else if draft.isNew, source == .collection { setFolder(saved.id) }
        } catch {
            draft.error = userFacingDescription(error)
            folderDraft = draft
        }
    }

    /// Removes a folder; its cards stay in the collection.
    func deleteFolder(_ folder: ClipFolder) async {
        do {
            try await store.deleteFolder(folder.id)
            folderDraft = nil
            await reloadFolders()
            await reload(.collection)
            showStatus("Folder “\(folder.name)” removed. Its cards are still in the collection")
        } catch {
            report(error: error)
        }
    }

    /// Puts cards into a folder. Cards of the history are collected on the way, as a copy.
    func move(_ itemIDs: [ClipboardItemID], to folderID: ClipFolderID?) async {
        do {
            var collected: [ClipboardItemID] = [], settled: Set<ClipboardItemID> = []
            for itemID in itemIDs {
                if summary(for: itemID)?.isCollection == true { collected.append(itemID); continue }
                let copy = try await store.addToCollection(itemID)
                collected.append(copy.itemID)
                // Collected before, maybe into a folder, and nobody asked to take it out of that.
                if folderID == nil, !copy.didCreateItem { settled.insert(copy.itemID) }
            }
            try await store.setFolder(folderID, for: collected.filter { !settled.contains($0) })
            marks.clear()
            await reloadAll()
            await reload(.collection)
            let name = folderID.flatMap { id in folders.first { $0.id == id }?.name } ?? "Collection"
            showStatus(collected.count == 1 ? "Moved to \(name)" : "Moved \(collected.count) cards to \(name)")
        } catch {
            report(error: error)
        }
    }
}
