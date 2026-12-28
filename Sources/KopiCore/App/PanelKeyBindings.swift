import Foundation

/// What is on screen in the panel, which decides what a key press means.
public enum PanelPresentation: Sendable, Hashable {
    /// The tab content: grid of cards, search field, filters.
    case grid
    /// A larger preview of one card.
    case preview
    /// An open editor. Text input belongs to the editor, so only Escape is a command.
    case editor
}

/// A key press reduced to the facts the panel reacts to.
public struct PanelKeyEvent: Sendable, Hashable {
    /// Where the key is on the keyboard.
    public var keyCode: UInt16
    /// Characters the key produces together with ⌘, which is what a shortcut is named after.
    public var characters: String
    public var modifiers: HotkeyModifiers
    public var presentation: PanelPresentation
    /// A text field or text view has the keyboard focus.
    public var isTextEditing: Bool
    /// There is a selected card, or at least one visible card to fall back on.
    public var hasVisibleCard: Bool
    /// Cards currently on screen, which bounds the ⌘1–9 shortcuts.
    public var visibleCardCount: Int
    /// The collection shelf is the section on show.
    public var isCollectionShown: Bool
    /// A deletion can still be undone.
    public var canUndoDeletion: Bool
    /// Text is selected in what is being previewed, so ⌘C means that text.
    public var hasTextSelection: Bool
    /// Several cards are chosen.
    public var hasMarks: Bool

    public init(
        keyCode: UInt16,
        characters: String = "",
        modifiers: HotkeyModifiers = [],
        presentation: PanelPresentation = .grid,
        isTextEditing: Bool = false,
        hasVisibleCard: Bool = false,
        visibleCardCount: Int = 0,
        isCollectionShown: Bool = false,
        canUndoDeletion: Bool = false,
        hasTextSelection: Bool = false,
        hasMarks: Bool = false
    ) {
        self.keyCode = keyCode
        self.characters = characters
        self.modifiers = modifiers
        self.presentation = presentation
        self.isTextEditing = isTextEditing
        self.hasVisibleCard = hasVisibleCard
        self.visibleCardCount = visibleCardCount
        self.isCollectionShown = isCollectionShown
        self.canUndoDeletion = canUndoDeletion
        self.hasTextSelection = hasTextSelection
        self.hasMarks = hasMarks
    }
}

/// Where an arrow key, or Home, End, Page Up and Page Down, moves the selection in the grid.
public enum GridDirection: Sendable, Hashable, CaseIterable {
    case left, right, up, down
    case first, last, pageUp, pageDown

    /// Rows a page moves by, a little less than the panel shows.
    private static let pageRows = 2

    /// The position the selection moves to among `count` cards in rows of `columns`. The
    /// first press selects the first card; at an edge the selection stays where it is.
    public func destination(from index: Int?, count: Int, columns: Int) -> Int? {
        guard count > 0 else { return nil }
        if self == .last { return count - 1 }
        guard let index, (0..<count).contains(index) else { return 0 }
        let columns = max(1, columns)
        switch self {
        case .first: return 0
        case .last: return count - 1
        case .pageUp: return index >= columns * Self.pageRows ? index - columns * Self.pageRows : index % columns
        case .pageDown: return min(count - 1, index + columns * Self.pageRows)
        case .left: return max(0, index - 1)
        case .right: return min(count - 1, index + 1)
        case .up: return index >= columns ? index - columns : index
        case .down:
            if index + columns < count { return index + columns }
            // The last row may be shorter than the column the selection is in.
            return index / columns < (count - 1) / columns ? count - 1 : index
        }
    }
}

/// What a key press asks the panel to do.
public enum PanelKeyAction: Sendable, Hashable {
    case dismiss
    case closePreview
    case cancelEditor
    case copySelection
    /// Copies the text of the selected card without its formatting.
    case copySelectionAsPlainText
    case moveSelection(GridDirection)
    /// Moves the selection and chooses the cards on the way, to handle them together.
    case extendSelection(GridDirection)
    case selectAll
    /// Lets go of the chosen cards.
    case clearMarks
    /// Lines the selected cards up in the paste queue.
    case queueSelection
    case deleteSelection
    case undoDeletion
    /// Opens the selected link or file in its own application.
    case openSelection
    case togglePreview
    case editSelection
    case togglePin
    /// Cards are numbered from one, in grid order.
    case copyVisibleCard(Int)
    /// Adds the current clipboard to the collection shelf.
    case pasteIntoCollection
    /// Shows the tab this many places further on.
    case switchSection(Int)
    case focusSearch
    case none
}

/// Keyboard interaction of the panel: the arrow keys select, Return and ⌘C copy, ⇧⌘C
/// copies plain text, Space previews, ⌘E edits, ⌘P pins, ⌘O opens, ⌘L lines up for pasting,
/// ⌘⌫ deletes, ⌘Z undoes a deletion and, on the collection shelf, ⌘V collects a copy. ⇧ with
/// the arrow keys and ⌘A choose several cards, which the same keys then handle together. ⌃⇥ goes
/// through the tabs, and ⌘F to the search field.
///
/// Letters are looked up by what the key types, so ⌘Z is where the user's keyboard has its Z.
/// Kept apart from AppKit so every key the panel reacts to can be checked as data.
public enum PanelKeyBindings {
    public static let escapeKeyCode: UInt16 = 53
    public static let returnKeyCode: UInt16 = 36
    public static let keypadEnterKeyCode: UInt16 = 76
    public static let spaceKeyCode: UInt16 = 49
    public static let cKeyCode: UInt16 = 8
    public static let eKeyCode: UInt16 = 14
    public static let pKeyCode: UInt16 = 35
    public static let vKeyCode: UInt16 = 9
    public static let oKeyCode: UInt16 = 31
    public static let zKeyCode: UInt16 = 6
    public static let deleteKeyCode: UInt16 = 51
    public static let aKeyCode: UInt16 = 0
    public static let lKeyCode: UInt16 = 37
    public static let fKeyCode: UInt16 = 3
    public static let wKeyCode: UInt16 = 13
    public static let tabKeyCode: UInt16 = 48
    private static let arrows: [UInt16: GridDirection] = [123: .left, 124: .right, 125: .down, 126: .up]
    private static let pageKeys: [UInt16: GridDirection] = [115: .first, 119: .last, 116: .pageUp, 121: .pageDown]
    /// Virtual key codes of the top-row digits "1" … "9". They stay where they are: some layouts
    /// need ⇧ to type a digit with them.
    public static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    /// The keys of the letters on an American keyboard, which name the shortcuts here.
    private static let letterKeyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46
    ]
    private static let letterPositions = Set(letterKeyCodes.values)

    /// The key a shortcut is looked up by: for a letter, the one that types it on an American
    /// keyboard, wherever the user's own keyboard has it.
    public static func shortcutKeyCode(_ keyCode: UInt16, characters: String) -> UInt16 {
        guard let character = characters.lowercased().first else { return keyCode }
        if let letter = letterKeyCodes[character] { return letter }
        // Scripts without these letters, such as Cyrillic, keep the shortcuts at their usual place.
        // A key that types a sign instead has none of them.
        return letterPositions.contains(keyCode) && !character.isLetter ? .max : keyCode
    }

    /// ⌃⇥ and ⌃⇧⇥ go through the tabs, whichever of them is on show.
    public static func sectionStep(keyCode: UInt16, modifiers: HotkeyModifiers) -> Int? {
        guard keyCode == tabKeyCode else { return nil }
        return modifiers == [.control] ? 1 : (modifiers == [.control, .shift] ? -1 : nil)
    }

    public static func action(for event: PanelKeyEvent) -> PanelKeyAction {
        var event = event
        event.keyCode = shortcutKeyCode(event.keyCode, characters: event.modifiers.contains(.command) ? event.characters : "")
        if event.presentation == .editor {
            return event.keyCode == escapeKeyCode ? .cancelEditor : .none
        }
        if let step = sectionStep(keyCode: event.keyCode, modifiers: event.modifiers) { return .switchSection(step) }
        if event.presentation == .preview { return previewAction(for: event) }

        if event.modifiers.isEmpty, let direction = arrows[event.keyCode] {
            // While a search is being typed, left and right move through its text.
            let belongsToText = event.isTextEditing && (direction == .left || direction == .right)
            return event.hasVisibleCard && !belongsToText ? .moveSelection(direction) : .none
        }
        if event.modifiers.isEmpty, let direction = pageKeys[event.keyCode] {
            return event.hasVisibleCard ? .moveSelection(direction) : .none
        }
        if event.modifiers == [.command], let direction = arrows[event.keyCode], direction == .up || direction == .down {
            return event.hasVisibleCard ? .moveSelection(direction == .up ? .first : .last) : .none
        }
        if event.modifiers == [.shift], let direction = arrows[event.keyCode] {
            // ⇧ selects text in a search that is being typed.
            return event.hasVisibleCard && !event.isTextEditing ? .extendSelection(direction) : .none
        }
        if event.keyCode == escapeKeyCode {
            return event.hasMarks ? .clearMarks : .dismiss
        }
        if event.keyCode == returnKeyCode || event.keyCode == keypadEnterKeyCode {
            return event.hasVisibleCard ? .copySelection : .none
        }
        if event.modifiers == [.command] {
            switch event.keyCode {
            case cKeyCode: return event.hasVisibleCard ? .copySelection : .none
            case eKeyCode: return event.hasVisibleCard ? .editSelection : .none
            case pKeyCode: return event.hasVisibleCard ? .togglePin : .none
            case oKeyCode: return event.hasVisibleCard ? .openSelection : .none
            case lKeyCode: return event.hasVisibleCard ? .queueSelection : .none
            case fKeyCode: return .focusSearch
            case aKeyCode: return event.hasVisibleCard && !event.isTextEditing ? .selectAll : .none
            // Both keys edit the text of a search that is being typed.
            case deleteKeyCode: return event.hasVisibleCard && !event.isTextEditing ? .deleteSelection : .none
            case zKeyCode: return event.canUndoDeletion && !event.isTextEditing ? .undoDeletion : .none
            case vKeyCode: return event.isCollectionShown && !event.isTextEditing ? .pasteIntoCollection : .none
            default:
                if let index = digitKeyCodes.firstIndex(of: event.keyCode), index < event.visibleCardCount {
                    return .copyVisibleCard(index + 1)
                }
                return .none
            }
        }
        if event.modifiers == [.command, .shift], event.keyCode == cKeyCode {
            return event.hasVisibleCard ? .copySelectionAsPlainText : .none
        }
        if event.keyCode == spaceKeyCode {
            // A space belongs to whatever the user is typing.
            return event.isTextEditing || !event.hasVisibleCard ? .none : .togglePreview
        }
        return .none
    }

    /// The same keys as in the grid, all of them about the card being previewed. The search
    /// field behind the preview may still hold text, which none of them edits.
    private static func previewAction(for event: PanelKeyEvent) -> PanelKeyAction {
        if event.keyCode == escapeKeyCode { return .closePreview }
        if event.modifiers.isEmpty {
            switch event.keyCode {
            case spaceKeyCode: return .closePreview
            case returnKeyCode, keypadEnterKeyCode: return event.hasVisibleCard ? .copySelection : .none
            default:
                // Up and down stay with the preview, which may be scrolling.
                guard event.hasVisibleCard, let direction = arrows[event.keyCode], direction == .left || direction == .right else { return .none }
                return .moveSelection(direction)
            }
        }
        guard event.hasVisibleCard else { return .none }
        if event.modifiers == [.command, .shift], event.keyCode == cKeyCode { return .copySelectionAsPlainText }
        guard event.modifiers == [.command] else { return .none }
        switch event.keyCode {
        case cKeyCode: return event.hasTextSelection ? .none : .copySelection
        case eKeyCode: return .editSelection
        case pKeyCode: return .togglePin
        case oKeyCode: return .openSelection
        case lKeyCode: return .queueSelection
        case deleteKeyCode: return .deleteSelection
        default: return .none
        }
    }
}
