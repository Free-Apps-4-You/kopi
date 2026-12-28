import CryptoKit
import Foundation

/// SHA-256 helpers shared by content fingerprints and the asset store.
public enum ContentHasher {
    /// Hex encoded SHA-256 of `data`.
    public static func sha256Hex(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    /// Hex encoded SHA-256 of the UTF-8 bytes of `text`.
    public static func sha256Hex(text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    /// Hex encoded SHA-256 of the file contents, streamed so large files do not
    /// have to fit in memory.
    public static func sha256Hex(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        // Every part is let go of at once. Without the pool all of the file stayed in memory.
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hex(hasher.finalize())
    }

    /// Hex encoded SHA-256 over the layout and the contents of a directory tree.
    ///
    /// Contents are part of the digest: two folders with the same file names and sizes
    /// are not the same folder, and a snapshot must never stand in for another one.
    public static func sha256Hex(directoryAt url: URL) throws -> String {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys)
        ) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        var entries: [String] = []
        let rootDepth = url.standardizedFileURL.pathComponents.count
        for case let child as URL in enumerator {
            let relativePath = child.standardizedFileURL.pathComponents.dropFirst(rootDepth).joined(separator: "/")
            let values = try child.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true {
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: child.path)
                entries.append("l:\(relativePath):\(target)")
            } else if values.isDirectory == true {
                entries.append("d:\(relativePath)")
            } else {
                entries.append("f:\(relativePath):\(try sha256Hex(fileAt: child))")
            }
        }
        entries.sort()
        return sha256Hex(text: entries.joined(separator: "\n"))
    }

    /// Hex encoded SHA-256 over an ordered list of digests.
    public static func sha256Hex(digests: [String]) -> String {
        sha256Hex(text: digests.joined(separator: "\u{1F}"))
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        let bytes = Array(digest)
        var output = String()
        output.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            output.append(Character(UnicodeScalar(hexDigits[Int(byte >> 4)])))
            output.append(Character(UnicodeScalar(hexDigits[Int(byte & 0x0F)])))
        }
        return output
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
}
