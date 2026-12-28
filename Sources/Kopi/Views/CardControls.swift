import SwiftUI

/// Whether a card shows working controls or only their picture.
///
/// A menu is a native pop-up button, and building one for every card that scrolled into
/// view was a large part of what made scrolling skip. Nobody can use a control without
/// pointing at its card first, so that is when it becomes real; the keyboard has shortcuts
/// for all of them. With VoiceOver on, every control is always there.
struct LiveControls {
    let isHovering: Bool
    let isVoiceOverOn: Bool

    var areLive: Bool { isHovering || isVoiceOverOn }
}

struct MaximiseCardButton: View {
    let action: () -> Void
    var isFocused = false
    /// `false` draws the control without making it one; see ``LiveControls``.
    var isLive = true
    var body: some View {
        if isLive {
            Button(action: action) { MaximiseCardLabel(isProminent: isFocused) }
                .buttonStyle(KopiPressStyle())
                .accessibilityLabel("Maximise card")
                .kopiTooltip("Maximise card")
        } else {
            MaximiseCardLabel(isProminent: isFocused).accessibilityHidden(true)
        }
    }
}

private struct MaximiseCardLabel: View {
    let isProminent: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(isProminent ? KopiTheme.accent : .primary)
            .frame(width: 22, height: 22)
            .background {
                Circle()
                    .fill(KopiTheme.chipSurface)
                    .overlay {
                        Circle().strokeBorder(KopiTheme.border(contrast: contrast).opacity(0.7), lineWidth: 0.5)
                    }
            }
            .opacity(isProminent ? 1 : (contrast == .increased ? 0.85 : 0.6))
    }
}

/// The same discoverable action affordance on every kind of card.
struct CardActionsMenu<Actions: View>: View {
    var title = "Card actions"
    /// `false` draws the control without making it one; see ``LiveControls``.
    var isLive = true
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        if isLive {
            Menu(content: actions) { label }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(title)
                .kopiTooltip(title)
        } else {
            label.accessibilityHidden(true)
        }
    }

    /// Plain, because that is all a native menu shows of its label. Anything more would
    /// disappear the moment the picture turns into the menu.
    private var label: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
    }
}

/// One of the actions a card offers while the pointer is on it.
struct CardQuickAction: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(KopiPressStyle())
        .accessibilityLabel(title)
        .kopiTooltip(title)
    }
}

/// The kind of a card, as a small mark in its corner.
struct CardMark: View {
    let symbol: String
    let title: String
    /// Pictures reach the corner, so the mark brings its own ground there.
    let isOverPicture: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(isOverPicture ? Color.primary : KopiTheme.secondaryText)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background {
            if isOverPicture { Capsule().fill(KopiTheme.chipSurface) }
        }
        .fixedSize()
    }
}

/// Every focused card uses the macOS close affordance in the same top-left position.
struct PreviewCloseBar: View {
    /// What there is to know about the content, at the other end of the bar.
    var facts: String?
    let close: () -> Void
    var body: some View {
        HStack {
            Button(action: close) {
                ZStack {
                    Circle().fill(Color(red: 1, green: 0.37, blue: 0.34))
                        .overlay {
                            Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5)
                        }
                    Image(systemName: "xmark")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(.black.opacity(0.7))
                }.frame(width: 12, height: 12)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KopiPressStyle())
            .accessibilityLabel("Close preview")
            .kopiTooltip("Close preview (Esc)")
            Spacer(minLength: 8)
            if let facts {
                Text(facts)
                    .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(KopiTheme.secondaryText)
                    .lineLimit(1).truncationMode(.tail)
                    .transition(.opacity)
            }
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.12), value: facts)
    }
}
