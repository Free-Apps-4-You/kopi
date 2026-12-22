import os

/// What the panel was asked to do and what became of it. Clipboard content and window
/// titles are never logged.
///
/// The entries are kept by macOS for a while, so a panel that did not open can be looked
/// into afterwards:
/// `log show --last 1h --predicate 'subsystem == "com.kopi.app"'`
enum PanelDiagnostics {
    private static let logger = Logger(subsystem: "com.kopi.app", category: "Panel")
    static func event(_ event: String) { logger.notice("\(event, privacy: .public)") }
}
