import Foundation

/// App-managed files under Kopi's Application Support directory.
///
/// Asset files are content addressed: the digest of the bytes is the asset
/// identity, so importing the same image or snapshotting the same file twice
/// stores and references a single file.
public actor AssetStore {
    public nonisolated let rootDirectory: URL

    private let copier: any AssetFileCopying
    private nonisolated let leases = AssetLeases()

    public init(rootDirectory: URL, copier: any AssetFileCopying = FileManagerAssetCopier()) throws {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.copier = copier
        try Self.createDirectoryIfNeeded(rootDirectory)
    }

    /// `~/Library/Application Support/Kopi/Assets`.
    public static func defaultRootDirectory() throws -> URL {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw AssetStoreError.sourceUnavailable("Application Support directory is unavailable")
        }
        return support.appendingPathComponent("Kopi", isDirectory: true)
            .appendingPathComponent("Assets", isDirectory: true)
    }

    // MARK: - Leases

    /// Keeps a stored file from being collected until it is released.
    nonisolated func retain(_ relativePath: String) {
        leases.retain(relativePath)
    }

    /// Lets go of a file that was retained or imported with `leased: true`, once a card refers to it
    /// or nothing ever will.
    nonisolated func release(_ relativePath: String) {
        leases.release(relativePath)
    }

    // MARK: - Writing

    /// Stores bytes as an asset and returns the reference to persist.
    ///
    /// A leased file is not removed by garbage collection until it is released, which is
    /// what a capture needs between writing the file and committing its card.
    public func importData(
        _ data: Data,
        kind: AssetKind,
        fileExtension: String? = nil,
        originalPath: String? = nil,
        createdAt: Date = Date(),
        leased: Bool = false
    ) throws -> AssetSnapshot {
        let digest = ContentHasher.sha256Hex(data)
        let relativePath = Self.relativePath(
            kind: kind,
            digest: digest,
            fileExtension: fileExtension,
            fileNameHint: originalPath.map { URL(fileURLWithPath: $0).lastPathComponent }
        )
        let destination = try fileURL(forRelativePath: relativePath)
        // Leased before looking for the file: a removal either happened already, and the
        // file is written again below, or it can no longer happen.
        if leased { leases.retain(relativePath) }
        let existed = FileManager.default.fileExists(atPath: destination.path)
        let existingAttributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let existingSize = (existingAttributes?[.size] as? NSNumber)?.intValue
        if existingSize != data.count {
            do {
                try Self.createDirectoryIfNeeded(destination.deletingLastPathComponent())
                try data.write(to: destination, options: [.atomic])
            } catch {
                if leased { leases.release(relativePath) }
                throw Self.writeError(error, path: destination)
            }
        }
        return AssetSnapshot(
            reference: AssetReference(
                id: AssetID(rawValue: digest),
                kind: kind,
                relativePath: relativePath,
                byteCount: data.count,
                contentHash: digest,
                createdAt: createdAt,
                originalPath: originalPath
            ),
            wasCreated: !existed
        )
    }

    /// Copies a file or folder into Kopi's storage so a pinned card keeps working
    /// after the original moves or disappears. The copy itself is delegated to the
    /// injected ``AssetFileCopying`` implementation and, like the hashing, runs off this
    /// actor, so pinning something large never holds up thumbnails or captures.
    ///
    /// The copy is made beside the store and moved into place only once it is complete,
    /// so an interrupted copy is never mistaken for the finished one.
    public func snapshotFile(at source: URL, createdAt: Date = Date(), leased: Bool = false) async throws -> AssetSnapshot {
        // A link stands for what it leads to. A copy of the link itself would be lost with that.
        let name = source
        let source = source.standardizedFileURL.resolvingSymlinksInPath()
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw AssetStoreError.sourceUnavailable(source.path)
        }
        let isFolder = isDirectory.boolValue

        let digest: String
        let byteCount: Int
        do {
            (digest, byteCount) = try await Task.detached(priority: .utility) {
                isFolder
                    ? (try ContentHasher.sha256Hex(directoryAt: source), try Self.byteCount(ofDirectory: source))
                    : (try ContentHasher.sha256Hex(fileAt: source), Self.byteCount(ofFile: source))
            }.value
        } catch {
            throw AssetStoreError.sourceUnavailable(source.path)
        }

        let relativePath = Self.relativePath(
            kind: .fileSnapshot,
            digest: digest,
            fileExtension: isFolder ? nil : name.pathExtension,
            fileNameHint: isFolder ? name.lastPathComponent : name.deletingPathExtension().lastPathComponent
        )
        let destination = try fileURL(forRelativePath: relativePath)
        if leased { leases.retain(relativePath) }
        var created = false
        do {
            if !Self.isComplete(destination, isDirectory: isFolder, byteCount: byteCount) {
                created = try await copy(source, to: destination, isDirectory: isFolder, byteCount: byteCount)
            }
        } catch {
            if leased { leases.release(relativePath) }
            throw Self.copyError(error, path: source.path)
        }
        return AssetSnapshot(
            reference: AssetReference(
                id: AssetID(rawValue: digest),
                kind: .fileSnapshot,
                relativePath: relativePath,
                byteCount: byteCount,
                contentHash: digest,
                createdAt: createdAt,
                originalPath: name.path
            ),
            wasCreated: created
        )
    }

    /// Takes a stored file over from the same place in another folder of assets, such as a backup,
    /// once it proves to be what its entry says. The file is leased as an import is.
    func adopt(_ reference: AssetReference, from directory: URL) async throws {
        let destination = try fileURL(forRelativePath: reference.relativePath)
        let source = directory.appendingPathComponent(reference.relativePath).standardizedFileURL
        // A link would lead out of the backup.
        guard source.resolvingSymlinksInPath().path.hasPrefix(directory.standardizedFileURL.resolvingSymlinksInPath().path + "/") else { throw AssetStoreError.assetNotFound(reference.id) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory) else { throw AssetStoreError.assetNotFound(reference.id) }
        let isFolder = isDirectory.boolValue
        let digest = try? await Task.detached(priority: .utility) {
            isFolder ? try ContentHasher.sha256Hex(directoryAt: source) : try ContentHasher.sha256Hex(fileAt: source)
        }.value
        guard digest == reference.contentHash else { throw AssetStoreError.assetNotFound(reference.id) }
        leases.retain(reference.relativePath)
        do {
            guard !Self.isComplete(destination, isDirectory: isFolder, byteCount: reference.byteCount) else { return }
            _ = try await copy(source, to: destination, isDirectory: isFolder, byteCount: reference.byteCount)
        } catch {
            leases.release(reference.relativePath)
            throw Self.copyError(error, path: source.path)
        }
    }

    /// Copies through the staging folder, returning whether this call put the file there.
    private func copy(_ source: URL, to destination: URL, isDirectory: Bool, byteCount: Int) async throws -> Bool {
        let staged = try stagingURL()
        defer { try? FileManager.default.removeItem(at: staged) }
        try await copier.copyItem(at: source, to: staged)
        guard Self.isComplete(staged, isDirectory: isDirectory, byteCount: byteCount) else {
            throw AssetStoreError.copyFailed(source.path)
        }
        try Self.createDirectoryIfNeeded(destination.deletingLastPathComponent())
        // Another pin of the same content may have finished while this one was copying.
        if Self.isComplete(destination, isDirectory: isDirectory, byteCount: byteCount) { return false }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: staged, to: destination)
        return true
    }

    /// Whether everything that was meant to be stored is there. Sizes are compared, which
    /// also catches a copy an earlier version left unfinished.
    private static func isComplete(_ url: URL, isDirectory: Bool, byteCount: Int) -> Bool {
        var storedAsDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &storedAsDirectory),
              storedAsDirectory.boolValue == isDirectory else { return false }
        return (isDirectory ? (try? Self.byteCount(ofDirectory: url)) : Self.byteCount(ofFile: url)) == byteCount
    }

    private nonisolated func stagingURL() throws -> URL {
        let directory = rootDirectory.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true)
        try Self.createDirectoryIfNeeded(directory)
        return directory.appendingPathComponent(UUID().uuidString)
    }

    // MARK: - Handing out

    /// A stored file under the name the user knows, for pasting into other applications.
    ///
    /// Stored names start with a digest. The copy made here is a clone on the same
    /// volume, and is cleared away with the other leftovers at the next launch.
    public func exportedFile(for reference: AssetReference, named name: String) throws -> URL {
        let source = fileURL(for: reference)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw AssetStoreError.assetNotFound(reference.id)
        }
        let directory = rootDirectory
            .appendingPathComponent(Self.exportDirectoryName, isDirectory: true)
            .appendingPathComponent(String(reference.id.rawValue.prefix(32)), isDirectory: true)
        let destination = directory.appendingPathComponent(Self.exportName(name) ?? source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return destination }
        do {
            try Self.createDirectoryIfNeeded(directory)
            let staged = try stagingURL()
            defer { try? FileManager.default.removeItem(at: staged) }
            try FileManager.default.copyItem(at: source, to: staged)
            try FileManager.default.moveItem(at: staged, to: destination)
        } catch {
            throw Self.copyError(error, path: source.path)
        }
        return destination
    }

    // MARK: - Reading

    /// The stored file. A snapshot may be a file or a folder, which only the disk can
    /// tell: a file URL with a trailing slash is refused by the applications it is
    /// handed to.
    public nonisolated func fileURL(for reference: AssetReference) -> URL {
        reference.kind == .fileSnapshot
            ? rootDirectory.appendingPathComponent(reference.relativePath)
            : rootDirectory.appendingPathComponent(reference.relativePath, isDirectory: false)
    }

    public func readData(for reference: AssetReference) throws -> Data {
        let url = fileURL(for: reference)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AssetStoreError.assetNotFound(reference.id)
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw AssetStoreError.assetNotFound(reference.id)
        }
    }

    public func contains(_ reference: AssetReference) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: reference).path)
    }

    public func byteCount() throws -> Int {
        guard FileManager.default.fileExists(atPath: rootDirectory.path) else { return 0 }
        return try Self.byteCount(ofDirectory: rootDirectory)
    }

    // MARK: - Removing

    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: rootDirectory.path) else { return }
        do {
            try FileManager.default.removeItem(at: rootDirectory)
            try Self.createDirectoryIfNeeded(rootDirectory)
        } catch {
            throw AssetStoreError.writeFailed(error.localizedDescription)
        }
    }

    /// Moves a stored file out of the store unless a capture still needs it, returning
    /// where it went so it can be deleted outside any transaction or lock.
    ///
    /// Synchronous on purpose: ``HistoryStore`` calls it while it holds the database
    /// writer, so no card can start referring to the file in between.
    nonisolated func detachUnlessLeased(_ relativePath: String) -> URL? {
        guard let url = try? fileURL(forRelativePath: relativePath), let staged = try? stagingURL() else { return nil }
        let moved = leases.removeUnlessLeased(relativePath) {
            (try? FileManager.default.moveItem(at: url, to: staged)) != nil
        }
        return moved ? staged : nil
    }

    /// Detaches every stored entry that is neither in `kept` nor leased. An entry is a
    /// file, or a whole pinned folder: what is inside a folder is never judged on its own.
    /// Entries changed within `minimumAge` are left for a later sweep.
    nonisolated func detachEntries(notIn kept: Set<String>, minimumAge: TimeInterval, now: Date = Date()) -> [URL] {
        let manager = FileManager.default
        var detached: [URL] = []
        for kind in AssetKind.allCases {
            let directory = rootDirectory.appendingPathComponent(kind.directoryName, isDirectory: true)
            for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] {
                let relativePath = "\(kind.directoryName)/\(name)"
                guard !kept.contains(relativePath) else { continue }
                if minimumAge > 0 {
                    let entry = directory.appendingPathComponent(name)
                    let changed = try? entry.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate
                    guard let changed, now.timeIntervalSince(changed) >= minimumAge else { continue }
                }
                if let url = detachUnlessLeased(relativePath) { detached.append(url) }
            }
        }
        return detached
    }

    /// Deletes files that were detached from the store, and the named copies of the
    /// assets they belonged to.
    func discard(_ detached: [URL], assetIDs: [AssetID] = []) {
        for url in detached {
            try? FileManager.default.removeItem(at: url)
        }
        let exports = rootDirectory.appendingPathComponent(Self.exportDirectoryName, isDirectory: true)
        for id in assetIDs {
            try? FileManager.default.removeItem(at: exports.appendingPathComponent(String(id.rawValue.prefix(32))))
        }
    }

    /// Clears copies that were interrupted, or handed out, during an earlier run. Only
    /// call it at launch, before anything is copied.
    public func clearTemporaryFiles() {
        for name in [Self.stagingDirectoryName, Self.exportDirectoryName] {
            try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(name, isDirectory: true))
        }
    }

    // MARK: - Paths

    private static let stagingDirectoryName = ".staging"
    private static let exportDirectoryName = ".exports"

    nonisolated func fileURL(forRelativePath relativePath: String) throws -> URL {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativePath.hasPrefix("/"), !components.contains(".."), !components.contains("") else {
            throw AssetStoreError.invalidRelativePath(relativePath)
        }
        return rootDirectory.appendingPathComponent(relativePath)
    }

    static func relativePath(kind: AssetKind, digest: String, fileExtension: String?, fileNameHint: String?) -> String {
        let shortDigest = String(digest.prefix(32))
        var name = shortDigest
        if let hint = sanitizedName(fileNameHint) {
            name += "-\(hint)"
        }
        if let fileExtension, !fileExtension.isEmpty {
            name += ".\(fileExtension.lowercased())"
        }
        return "\(kind.directoryName)/\(name)"
    }

    /// Room for a name beside the digest and the extension. macOS counts the bytes of a file name,
    /// and a character of Korean or an emoji has many.
    private static let longestHint = 160
    private static let longestFileName = 250

    private static func sanitizedName(_ hint: String?) -> String? {
        guard let hint, !hint.isEmpty else { return nil }
        let cleaned = String(withoutSeparators(hint).prefix(64)).limited(toBytes: longestHint).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The whole name, for a file somebody is going to see. Only one that is too long for a file is
    /// cut, and never its extension, which tells what the file is.
    private static func exportName(_ name: String) -> String? {
        let name = withoutSeparators(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let fileExtension = (name as NSString).pathExtension
        guard name.utf8.count > longestFileName, !fileExtension.isEmpty, fileExtension.utf8.count < 20 else { return name.limited(toBytes: longestFileName) }
        return (name as NSString).deletingPathExtension.limited(toBytes: longestFileName - fileExtension.utf8.count - 1) + "." + fileExtension
    }

    private static func withoutSeparators(_ name: String) -> String {
        String(name.map { character -> Character in
            switch character {
            case "/", ":", "\\", "\0", "\n": "-"
            default: character
            }
        })
    }

    private static func createDirectoryIfNeeded(_ url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw writeError(error, path: url)
        }
    }

    private static func byteCount(ofFile url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }

    private static func byteCount(ofDirectory url: URL) throws -> Int {
        var total = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else {
            throw AssetStoreError.sourceUnavailable(url.path)
        }
        for case let child as URL in enumerator {
            guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += values.fileSize ?? 0
        }
        return total
    }

    private static func writeError(_ error: any Error, path: URL) -> AssetStoreError {
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
            return .insufficientSpace(path.path)
        }
        return .writeFailed("\(path.path): \(error.localizedDescription)")
    }

    private static func copyError(_ error: any Error, path: String) -> AssetStoreError {
        if let error = error as? AssetStoreError { return error }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
            return .insufficientSpace(path)
        }
        return .copyFailed("\(path): \(error.localizedDescription)")
    }
}

extension String {
    /// The beginning that fits into `count` bytes, without cutting a character in half.
    func limited(toBytes count: Int) -> String {
        guard utf8.count > count else { return self }
        var used = 0
        return String(prefix { character in
            used += character.utf8.count
            return used <= count
        })
    }
}
