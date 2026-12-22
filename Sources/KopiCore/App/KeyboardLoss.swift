import Foundation

/// What to do when the keyboard leaves Kopi's panel for another application.
///
/// The panel does not make Kopi the active application, so the one in front can take the
/// keyboard at any time, also without the user doing anything. Only the user moving on is a
/// reason to close.
public enum KeyboardLoss: Sendable, Equatable {
    /// The user clicked elsewhere or switched to another application.
    case close
    /// Something else has the keyboard for now, such as Spotlight or a system prompt, or the
    /// user wants the panel to stay. It can be clicked or asked for again.
    case stay
    /// The application in front took it by itself.
    case takeBack

    /// Times the keyboard is taken back during one opening. Two applications that both insist
    /// must not fight over it for ever.
    public static let maximumReturns = 3

    public static func response(
        userClicked: Bool,
        applicationChanged: Bool,
        anotherPanelOpened: Bool,
        returns: Int,
        closesOnOutsideClick: Bool
    ) -> KeyboardLoss {
        if userClicked || applicationChanged { return closesOnOutsideClick ? .close : .stay }
        if anotherPanelOpened { return .stay }
        return returns < maximumReturns ? .takeBack : .stay
    }
}
