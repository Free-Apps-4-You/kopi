import Foundation

/// Writes cards as ordinary files: text, formatted text, web locations, pictures, and copies of
/// copied files.
public enum CardExport {
    public struct Report: Sendable, Hashable {
        public var writtenCount = 0
        /// Cards of which nothing, or not all, could be written.
        public var failedCount = 0
    }

    public static func write(_ itemIDs: [ClipboardItemID], from store: HistoryStore, to directory: URL) async -> Report {
        var report = Report()
        for itemID in itemIDs {
            do {
                guard let detail = try await store.detail(for: itemID) else { throw HistoryStoreError.itemNotFound(itemID) }
                if try await write(detail, assets: store.assetStore, to: directory) { report.writtenCount += 1 } else { report.failedCount += 1 }
            } catch {
                report.failedCount += 1
            }
        }
        return report
    }

    /// Reports whether all of the card was written.
    private static func write(_ detail: ClipboardItemDetail, assets: AssetStore, to directory: URL) async throws -> Bool {
        let name = fileName(for: detail.summary)
        switch detail.summary.kind {
        case .text:
            try Data((detail.plainText ?? "").utf8).write(to: free(name, "txt", in: directory), options: .withoutOverwriting)
        case .richText:
            if let rtf = detail.representation(.rtf)?.data {
                try rtf.write(to: free(name, "rtf", in: directory), options: .withoutOverwriting)
            } else if let html = detail.representation(.html)?.text {
                try Data(html.utf8).write(to: free(name, "html", in: directory), options: .withoutOverwriting)
            } else {
                try Data((detail.plainText ?? "").utf8).write(to: free(name, "txt", in: directory), options: .withoutOverwriting)
            }
        case .link:
            guard let url = detail.summary.primaryURL else { throw ClipboardServiceError.nothingToWrite(detail.id) }
            let location = try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
            try location.write(to: free(name, "webloc", in: directory), options: .withoutOverwriting)
        case .image:
            guard let image = detail.representations.first(where: { $0.kind.isImage }), let asset = image.asset else {
                throw ClipboardServiceError.nothingToWrite(detail.id)
            }
            try await assets.readData(for: asset).write(to: free(name, image.kind.fileExtension ?? "png", in: directory), options: .withoutOverwriting)
        case .files:
            var written = 0
            for file in detail.fileReferences {
                let source: URL
                if !CaptureProcessor.isPrivateAppStorage(file.url), file.isOriginalAvailable { source = file.url }
                else if let snapshot = file.snapshot { source = assets.fileURL(for: snapshot) }
                else { continue }
                // A copy of a file is called like the file, however long or unusual that is.
                try FileManager.default.copyItem(at: source.resolvingSymlinksInPath(), to: free(file.displayName, in: directory))
                written += 1
            }
            return written == detail.fileReferences.count
        }
        return true
    }

    /// A name made of the card's title, without anything a file name cannot have.
    public static func fileName(for item: ClipboardItemSummary) -> String {
        let title = item.label.flatMap { $0.isEmpty ? nil : $0 } ?? (item.kind == .link ? item.domain ?? item.displayTitle : item.displayTitle)
        return clean(title)
    }

    private static func clean(_ text: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        let name = text.components(separatedBy: forbidden).joined(separator: " ").split(separator: " ").joined(separator: " ")
        // A leading dot would hide the file.
        let visible = String(name.drop { $0 == "." || $0 == " " }.prefix(60)).limited(toBytes: 200).trimmingCharacters(in: .whitespaces)
        return visible.isEmpty ? "Card" : visible
    }

    private static func free(_ fileName: String, in directory: URL) -> URL {
        let name = fileName as NSString
        // What follows the dot of `.env` is no extension.
        guard !name.deletingPathExtension.isEmpty, !fileName.hasPrefix(".") || name.deletingPathExtension.dropFirst().contains(".") else { return free(fileName, "", in: directory) }
        return free(name.deletingPathExtension, name.pathExtension, in: directory)
    }

    /// A file that is there already is never replaced.
    private static func free(_ name: String, _ fileExtension: String, in directory: URL) -> URL {
        func url(_ name: String) -> URL {
            let url = directory.appendingPathComponent(name)
            return fileExtension.isEmpty ? url : url.appendingPathExtension(fileExtension)
        }
        var candidate = url(name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url("\(name) \(number)")
            number += 1
        }
        return candidate
    }
}
