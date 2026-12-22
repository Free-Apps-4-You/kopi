import Foundation
import KopiCore

extension SourceAppInfo {
    /// Present the current name without rewriting historical clipboard data.
    var kopiDisplayName: String? {
        if let bundleIdentifier,
           Self.canonicalBundleIdentifier(bundleIdentifier) == Self.kopiBundleIdentifier {
            return "Kopi"
        }
        return displayName
    }
}

/// Whether the keyboard belongs to Kopi's panel. Read by the capture worker, away from the
/// main thread.
final class KeyboardOwner: @unchecked Sendable {
    static let shared = KeyboardOwner()
    private let lock = NSLock()
    private var value = false
    var isKopi: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Where a copy comes from. The panel does not make Kopi the active application, so text
/// copied out of a preview would otherwise be credited to the application behind it.
struct PanelAwareFrontmostApp: FrontmostAppProviding {
    let workspace = WorkspaceFrontmostAppProvider()

    func frontmostApp() -> SourceAppInfo? {
        KeyboardOwner.shared.isKopi
            ? SourceAppInfo(bundleIdentifier: SourceAppInfo.kopiBundleIdentifier, name: "Kopi", processIdentifier: ProcessInfo.processInfo.processIdentifier)
            : workspace.frontmostApp()
    }
}
