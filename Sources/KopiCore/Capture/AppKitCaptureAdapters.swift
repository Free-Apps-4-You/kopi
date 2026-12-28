#if canImport(AppKit)
import AppKit
import Foundation

/// Pasteboard access backed by `NSPasteboard`.
///
/// AppKit is imported for the adapters only: the capture pipeline works with
/// ``PasteboardAccessing`` and immutable snapshots, so capture behaviour is verified
/// without the user's real clipboard.
///
/// The reference to `NSPasteboard` is `@unchecked Sendable` because every use of it goes
/// through ``PasteboardGate``, and no state is held here beyond the pasteboard itself.
public final class NSPasteboardAccess: @unchecked Sendable, PasteboardAccessing {
    /// The flavours Kopi stores. Everything else is left untouched on the pasteboard.
    public static let supportedTypes: Set<String> = Set(
        ClipboardRepresentationKind.allCases
            .filter { $0 != .pdf }
            .map(\.pasteboardType)
    )

    private let pasteboard: NSPasteboard
    private let gate = PasteboardGate.shared

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int { gate.pass { pasteboard.changeCount } }

    public var isConfidential: Bool { offeredTypes.contains(where: ConfidentialPasteboardMarker.types.contains) }

    public var isEmpty: Bool { gate.pass { pasteboard.types?.isEmpty ?? true } }

    public var offeredTypes: [String] {
        gate.pass { ((pasteboard.types ?? []) + (pasteboard.pasteboardItems ?? []).flatMap(\.types)).map(\.rawValue) }
    }

    /// Set by macOS on what Universal Clipboard brings from an iPhone, an iPad or another Mac.
    public var isFromAnotherDevice: Bool {
        gate.pass { pasteboard.types?.contains(NSPasteboard.PasteboardType(SourceAppInfo.anotherDeviceIdentifier)) == true }
    }

    /// Reads the supported flavours of every item.
    ///
    /// macOS 15.4 and later expose the user's clipboard access choice. When it is
    /// `alwaysDeny` the read is refused outright, which the capture loop treats as a
    /// block instead of retrying. A read the user refuses while the system is set to
    /// ask simply returns an empty snapshot.
    public func readSnapshot() throws -> PasteboardSnapshot {
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .alwaysDeny {
            throw PasteboardAccessError.accessDenied
        }
        return gate.pass {
            let start = pasteboard.changeCount
            let items = (pasteboard.pasteboardItems ?? []).map { PasteboardItemSnapshot(flavours: Self.flavours(of: $0)) }
            return PasteboardSnapshot(changeCount: start, items: items)
        }
    }

    /// The flavours of an item that Kopi would store.
    ///
    /// Many applications only produce a flavour when it is asked for, and a spreadsheet can take
    /// seconds to draw a picture of the copied cells. Of several pictures only the best is read,
    /// and none that merely illustrates a text.
    private static func flavours(of item: NSPasteboardItem) -> [PasteboardFlavour] {
        func read(_ type: String) -> PasteboardFlavour? {
            guard let data = item.data(forType: NSPasteboard.PasteboardType(type)) else { return nil }
            guard type == ClipboardRepresentationKind.html.pasteboardType else { return PasteboardFlavour(type: type, data: data) }
            return PasteboardFlavour(type: type, data: HTMLEncoding.utf8(data))
        }
        let offered = item.types.map(\.rawValue).filter(supportedTypes.contains)
        let pictures = ClipboardRepresentationKind.allCases.filter { $0.isImage && offered.contains($0.pasteboardType) }.map(\.pasteboardType)
        var flavours = offered.filter { !pictures.contains($0) }.compactMap(read)
        if !pictures.isEmpty, !CaptureProcessor.isTextWithPicture(PasteboardItemSnapshot(flavours: flavours)),
           let picture = pictures.lazy.compactMap(read).first(where: { !$0.data.isEmpty }) {
            flavours.append(picture)
        }
        return flavours
    }

    @discardableResult
    public func clear() -> Int { gate.pass { pasteboard.clearContents() } }

    @discardableResult
    public func write(_ request: PasteboardWriteRequest) throws -> Int { try gate.pass { try replaceContents(with: request) } }

    private func replaceContents(with request: PasteboardWriteRequest) throws -> Int {
        let items = request.items.map { snapshot in
            let item = NSPasteboardItem()
            for flavour in snapshot.flavours {
                item.setData(flavour.data, forType: NSPasteboard.PasteboardType(flavour.type))
            }
            return item
        }
        guard !items.isEmpty else {
            throw PasteboardAccessError.writeFailed("the request has no pasteboard items")
        }
        if request.flavours.contains(where: { $0.type == ConfidentialPasteboardMarker.concealed }) {
            // Universal Clipboard would hand a password to every other device nearby.
            pasteboard.prepareForNewContents(with: .currentHostOnly)
        } else {
            pasteboard.clearContents()
        }
        guard pasteboard.writeObjects(items) else {
            throw PasteboardAccessError.writeFailed("the pasteboard rejected the content")
        }
        return pasteboard.changeCount
    }
}

/// Lets one thread at a time use the clipboard.
///
/// `NSPasteboard` is a single object for the whole application, and breaks when two threads use it
/// at once. The capture service reads it in the background, because an application can take seconds
/// to deliver what was copied from it. A text field uses it on the main thread at the same time,
/// whenever somebody presses ⌘V in it. The two seldom met, but when they did, Kopi was gone.
public final class PasteboardGate: @unchecked Sendable {
    public static let shared = PasteboardGate()
    /// Recursive, since a key press that is a menu shortcut passes twice.
    private let lock = NSRecursiveLock()

    func pass<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// For the main thread, which waits for a slow copy only so long that nobody takes it for hanging.
    @MainActor
    public func passOnMain<T>(_ body: () throws -> T) rethrows -> T {
        let isOpen = lock.lock(before: Date(timeIntervalSinceNow: 0.3))
        defer { if isOpen { lock.unlock() } }
        return try body()
    }

    /// Something that may copy out of a text field. Such a copy only promises its contents, and
    /// whoever asks for them has the field answer on its own thread, the capture service too. So all
    /// of it is delivered at once.
    ///
    /// - Parameter didCopy: Told the generation of such a copy before anybody else can look at it.
    @MainActor
    public func passOnMain<T>(copyingTo pasteboard: NSPasteboard, didCopy: (_ changeCount: Int) -> Void = { _ in }, _ body: () throws -> T) rethrows -> T {
        try passOnMain {
            let before = pasteboard.changeCount
            let result = try body()
            if pasteboard.changeCount != before {
                for item in pasteboard.pasteboardItems ?? [] { for type in item.types { _ = item.data(forType: type) } }
                didCopy(pasteboard.changeCount)
            }
            return result
        }
    }
}

/// Source application of a copy, from `NSWorkspace`.
public struct WorkspaceFrontmostAppProvider: FrontmostAppProviding {
    public init() {}

    public func frontmostApp() -> SourceAppInfo? {
        guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
        return SourceAppInfo(
            bundleIdentifier: application.bundleIdentifier,
            name: application.localizedName,
            processIdentifier: application.processIdentifier
        )
    }
}

/// System sleep and wake from `NSWorkspace`.
public struct WorkspaceLifecycleObserver: PasteboardLifecycleObserving {
    public init() {}

    public func observe(
        _ handler: @Sendable @escaping (PasteboardLifecycleEvent) async -> Void
    ) async -> any PasteboardLifecycleObservation {
        let center = NSWorkspace.shared.notificationCenter
        let tokens: [any NSObjectProtocol] = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
                Task { await handler(.willSleep) }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
                Task { await handler(.didWake) }
            }
        ]
        return WorkspaceLifecycleObservation(center: center, tokens: tokens)
    }
}

final class WorkspaceLifecycleObservation: PasteboardLifecycleObservation, @unchecked Sendable {
    private let center: NotificationCenter
    private let tokens: [any NSObjectProtocol]

    init(center: NotificationCenter, tokens: [any NSObjectProtocol]) {
        self.center = center
        self.tokens = tokens
    }

    func cancel() {
        for token in tokens {
            center.removeObserver(token)
        }
    }
}
#endif
