import AppKit
import Carbon.HIToolbox

/// Presses ⌘V for the user, in whichever application has the keyboard.
///
/// macOS only lets an application do this once the user allowed it under Privacy & Security →
/// Accessibility. Kopi asks when direct pasting is switched on and copies without it.
@MainActor
struct PasteSender {
    /// Replaced in tests, which must never type into the user's applications.
    var isAllowed: @MainActor () -> Bool = { AXIsProcessTrusted() }
    var post: @MainActor () -> Bool = PasteSender.postCommandV
    var modifiersAreDown: @MainActor () -> Bool = {
        !NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    /// Shows the system's own request, which leads to the right place in System Settings.
    static func requestPermission() {
        // The constant is a global variable, which Swift 6 does not let the main actor read.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Pastes once the keys of the shortcut that asked for it are up. Together with them the
    /// other application would see a different shortcut.
    func paste() async -> Bool {
        guard isAllowed() else { return false }
        await waitForKeys(for: .milliseconds(1200))
        guard !modifiersAreDown() else { return false }
        return post()
    }

    /// Returns once ⌘, ⌥, ⌃ and ⇧ are up, or after `patience`.
    func waitForKeys(for patience: Duration = .seconds(8)) async {
        let end = ContinuousClock.now.advanced(by: patience)
        while modifiersAreDown(), ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private static func postCommandV() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
        return true
    }

    /// The key that types `character` with ⌘ held on the current keyboard. It is not the same
    /// one on every layout.
    static func keyCode(for character: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> CGKeyCode? in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in UInt16(0)..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8) & 0xFF, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
                if status == noErr, length == 1, let scalar = Unicode.Scalar(characters[0]), Character(scalar) == character { return CGKeyCode(code) }
            }
            return nil
        }
    }
}
