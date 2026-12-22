import AppKit
import KopiCore

/// Tells why the keyboard left a panel of Kopi, by comparing with the moment it opened.
@MainActor
struct KeyboardWatch {
    /// Long enough for a click elsewhere to have been reported, too short to be noticed.
    static let settlingTime: TimeInterval = 0.12
    /// A click this recent is what moved the keyboard.
    private static let clickAge: TimeInterval = 0.6

    private let application: pid_t?
    private let panels: Set<Int>
    private(set) var returns = 0

    init() {
        application = Self.frontmost
        panels = Self.foreignPanels()
    }

    mutating func response(closesOnOutsideClick: Bool) -> KeyboardLoss {
        let response = KeyboardLoss.response(
            userClicked: Self.secondsSinceClick < Self.clickAge,
            applicationChanged: Self.frontmost != application,
            anotherPanelOpened: !Self.foreignPanels().isSubset(of: panels),
            returns: returns,
            closesOnOutsideClick: closesOnOutsideClick
        )
        if response == .takeBack { returns += 1 }
        return response
    }

    private static var frontmost: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    private static var secondsSinceClick: TimeInterval {
        [CGEventType.leftMouseDown, .rightMouseDown]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }

    /// Windows other applications show above ordinary ones, large enough to be typed into.
    /// Their numbers and sizes are all that is read.
    private static func foreignPanels() -> Set<Int> {
        let own = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer > 0,
                  let owner = window[kCGWindowOwnerPID as String] as? pid_t, owner != own, owner != frontmost,
                  let number = window[kCGWindowNumber as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double,
                  width >= 120, height >= 40 else { return nil }
            return number
        })
    }
}
