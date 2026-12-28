import SwiftUI
import KopiCore

/// Shown once, the first time Kopi runs. It has no Dock icon and no window of its own, so
/// without this a new user would see nothing happen at all.
struct WelcomeView: View {
    let hotkey: HotkeyDefinition?
    let radialTrigger: RadialTrigger?
    let hoverIsOn: Bool
    let onDone: () -> Void

    var body: some View {
        ZStack {
            OverlayBackdrop(onDismiss: onDone)
            OverlaySurface {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Welcome to Kopi").font(.system(size: 18, weight: .bold, design: .rounded))
                        Text("Everything you copy is kept here, on this Mac only.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        if hoverIsOn {
                            step("macwindow.on.rectangle", "Open it", "Rest the pointer on the notch, or the middle of the screen's top edge.")
                        }
                        if let hotkey {
                            step("keyboard", "Or press \(hotkey.displayString)", "The same shortcut closes it again.")
                        }
                        if let radialTrigger {
                            step("circle.grid.cross", "Tap \(radialTrigger.title) for recent copies", "They open in a wheel around your pointer.")
                        }
                        step("doc.on.clipboard", "Click a card to copy it", "Kopi closes by itself, and ⌘V pastes it wherever you need it.")
                    }
                    HStack {
                        Text("Copy something to begin.").font(.system(size: 11)).foregroundStyle(.tertiary)
                        Spacer()
                        Button("Get Started", action: onDone)
                            .buttonStyle(KopiActionButtonStyle(isPrimary: true))
                    }
                }
            }
            .frame(width: 400)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func step(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(KopiTheme.accent)
                .frame(width: 32, height: 32)
                .background(KopiTheme.accentWash, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
