import AppKit

/// Says short messages aloud for somebody who uses VoiceOver. They appear for a moment beside what
/// has the keyboard, where VoiceOver would never come across them.
@MainActor
enum Announcement {
    /// Replaced in tests.
    static var speak: (String) -> Void = { message in
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }

    static func post(_ message: String) { speak(message) }
}
