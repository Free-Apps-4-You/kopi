import Combine
import Foundation

/// Appearance setting of the Settings window.
public enum AppearancePreference: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// Duration shared by the panel reveal and Settings window entrance.
public enum AnimationSpeed: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case fast, normal, relaxed
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
    public var openingDuration: TimeInterval {
        switch self { case .fast: 0.18; case .normal: 0.28; case .relaxed: 0.42 }
    }
    public var closingDuration: TimeInterval { openingDuration * 0.55 }
}

/// Hover-to-reveal behaviour inside the physical camera housing on supported displays.
public struct HoverReveal: Sendable, Hashable, Codable {
    /// Delays the UI offers, in seconds.
    public static let delayRange: ClosedRange<TimeInterval> = 0.1 ... 1.5
    public static let `default` = HoverReveal()

    public var isEnabled: Bool
    public var delay: TimeInterval

    public init(isEnabled: Bool = true, delay: TimeInterval = 0.35) {
        self.isEnabled = isEnabled
        self.delay = min(max(delay, HoverReveal.delayRange.lowerBound), HoverReveal.delayRange.upperBound)
    }

    /// How long the pointer has to rest in the trigger area.
    public var dwell: Duration { .seconds(delay) }
}

/// Size of the radial wheel.
public enum RadialSize: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case small, regular, large
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
    public var scale: Double {
        switch self { case .small: 0.84; case .regular: 1; case .large: 1.18 }
    }
}

/// How the radial wheel looks and reacts.
public struct RadialOptions: Sendable, Hashable, Codable {
    public static let segmentCounts = [4, 6, 8]
    /// Distances in points on a wheel of regular size.
    public static let activationRange: ClosedRange<Double> = 4 ... 40
    public static let cancelRange: ClosedRange<Double> = RadialGeometry.cancelRadius ... 100
    public static let `default` = RadialOptions()

    public var size: RadialSize
    public var segmentCount: Int
    /// How far the pointer has to move before it selects anything.
    public var activationDistance: Double
    /// Letting go this close to the center cancels.
    public var cancelRadius: Double

    public init(size: RadialSize = .regular, segmentCount: Int = 8, activationDistance: Double = 12, cancelRadius: Double = RadialGeometry.cancelRadius) {
        self.size = size
        self.segmentCount = Self.segmentCounts.min { abs($0 - segmentCount) < abs($1 - segmentCount) } ?? 8
        self.activationDistance = min(max(activationDistance, Self.activationRange.lowerBound), Self.activationRange.upperBound)
        self.cancelRadius = min(max(cancelRadius, Self.cancelRange.lowerBound), Self.cancelRange.upperBound)
    }
}

/// Everything the Settings window persists in `UserDefaults`.
///
/// History retention is deliberately absent: it belongs to ``HistoryStore``, which
/// applies it to stored cards, and is read back from the store instead of being
/// duplicated here.
public struct KopiSettings: Sendable, Hashable, Codable {
    public var radialTrigger: RadialTrigger
    public var radialEnabled: Bool
    public var hotkey: HotkeyDefinition
    public var isHotkeyEnabled: Bool
    public var hoverReveal: HoverReveal
    /// Whether a click outside the panel dismisses it.
    public var dismissesOnOutsideClick: Bool
    public var launchAtLogin: Bool
    public var appearance: AppearancePreference
    public var animationSpeed: AnimationSpeed
    public var usesCompactCards: Bool
    /// Tilting cards, turning tabs and the swing of the panel. Reduce Motion in macOS
    /// switches all of it off whatever this says.
    public var usesDepthEffects: Bool
    /// The introduction was shown. Settings written before there was one belong to somebody
    /// who knows Kopi already.
    public var hasSeenWelcome: Bool
    public var isCapturePaused: Bool
    /// When a pause ends by itself; `nil` while it lasts until the user resumes.
    public var capturePausedUntil: Date?
    /// Opt in to importing content copied before the app was launched.
    public var capturesClipboardOnLaunch: Bool
    /// Leaves out copies marked as passwords or as temporary content.
    public var skipsConfidentialCopies: Bool
    /// Bundle identifiers excluded from capture.
    public var excludedApplications: [String]
    /// Leaves out copies with the number of a payment card.
    public var skipsCardNumbers: Bool
    /// Words, or expressions between slashes, that keep a copy from being saved.
    public var ignoredTexts: [String]
    /// Apple Notes folders included in the Notes tab.
    public var notesFolderIDs: [String]
    /// Distinguishes first-run defaults from deliberately excluding every folder.
    public var notesFoldersConfigured: Bool
    /// Choosing a card also pastes it into the application in front. Needs the user's
    /// permission in macOS, so it is never on by itself.
    public var pastesDirectly: Bool
    /// Pastes the next card of the paste queue.
    public var pasteQueueHotkey: HotkeyDefinition
    /// Takes the formatting off the clipboard and pastes it. Switched on by the user: it takes a
    /// shortcut away from every other application.
    public var isPlainPasteEnabled: Bool
    public var plainPasteHotkey: HotkeyDefinition
    public var radialOptions: RadialOptions
    /// Reads the text in copied images on this Mac, so they can be searched.
    public var searchesImageText: Bool
    public var storageLimit: StorageLimit
    public var deletedCardRetention: DeletedCardRetention

    /// ⌃⌥V, next to the shortcut that opens Kopi.
    public static let defaultPasteQueueHotkey = HotkeyDefinition(keyCode: 9, modifiers: [.control, .option], keyLabel: "V")
    /// ⌃⌥⌘V, beside the other two.
    public static let defaultPlainPasteHotkey = HotkeyDefinition(keyCode: 9, modifiers: [.control, .option, .command], keyLabel: "V")

    public init(
        radialEnabled: Bool = true,
        radialTrigger: RadialTrigger = .optionSpace,
        hotkey: HotkeyDefinition = .default,
        isHotkeyEnabled: Bool = true,
        hoverReveal: HoverReveal = .default,
        dismissesOnOutsideClick: Bool = true,
        launchAtLogin: Bool = false,
        appearance: AppearancePreference = .system,
        animationSpeed: AnimationSpeed = .normal,
        usesCompactCards: Bool = false,
        usesDepthEffects: Bool = true,
        hasSeenWelcome: Bool = false,
        isCapturePaused: Bool = false,
        capturePausedUntil: Date? = nil,
        capturesClipboardOnLaunch: Bool = false,
        skipsConfidentialCopies: Bool = true,
        excludedApplications: [String] = [],
        skipsCardNumbers: Bool = false,
        ignoredTexts: [String] = [],
        notesFolderIDs: [String] = [],
        notesFoldersConfigured: Bool = false,
        pastesDirectly: Bool = false,
        pasteQueueHotkey: HotkeyDefinition = KopiSettings.defaultPasteQueueHotkey,
        isPlainPasteEnabled: Bool = false,
        plainPasteHotkey: HotkeyDefinition = KopiSettings.defaultPlainPasteHotkey,
        radialOptions: RadialOptions = .default,
        searchesImageText: Bool = true,
        storageLimit: StorageLimit = .unlimited,
        deletedCardRetention: DeletedCardRetention = .oneDay
    ) {
        self.radialTrigger = radialTrigger
        self.radialEnabled = radialEnabled
        self.hotkey = hotkey
        self.isHotkeyEnabled = isHotkeyEnabled
        self.hoverReveal = hoverReveal
        self.dismissesOnOutsideClick = dismissesOnOutsideClick
        self.launchAtLogin = launchAtLogin
        self.appearance = appearance
        self.animationSpeed = animationSpeed
        self.usesCompactCards = usesCompactCards
        self.usesDepthEffects = usesDepthEffects
        self.hasSeenWelcome = hasSeenWelcome
        self.isCapturePaused = isCapturePaused
        self.capturePausedUntil = capturePausedUntil
        self.capturesClipboardOnLaunch = capturesClipboardOnLaunch
        self.skipsConfidentialCopies = skipsConfidentialCopies
        self.excludedApplications = excludedApplications
        self.skipsCardNumbers = skipsCardNumbers
        self.ignoredTexts = ignoredTexts
        self.notesFolderIDs = notesFolderIDs
        self.notesFoldersConfigured = notesFoldersConfigured || !notesFolderIDs.isEmpty
        self.pastesDirectly = pastesDirectly
        self.pasteQueueHotkey = pasteQueueHotkey
        self.isPlainPasteEnabled = isPlainPasteEnabled
        self.plainPasteHotkey = plainPasteHotkey
        self.radialOptions = radialOptions
        self.searchesImageText = searchesImageText
        self.storageLimit = storageLimit
        self.deletedCardRetention = deletedCardRetention
    }

    /// Decoded field by field so a stored value written by an earlier build keeps
    /// working after a new setting is added — or an old one is removed. A single value
    /// this build cannot read falls back to its default; it never takes the others, such
    /// as the excluded applications, with it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<Value: Decodable>(_ key: CodingKeys, default fallback: Value) -> Value {
            (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
        }
        let defaults = KopiSettings()
        radialTrigger = value(.radialTrigger, default: defaults.radialTrigger)
        radialEnabled = value(.radialEnabled, default: defaults.radialEnabled)
        hotkey = value(.hotkey, default: defaults.hotkey)
        isHotkeyEnabled = value(.isHotkeyEnabled, default: defaults.isHotkeyEnabled)
        hoverReveal = value(.hoverReveal, default: defaults.hoverReveal)
        dismissesOnOutsideClick = value(.dismissesOnOutsideClick, default: defaults.dismissesOnOutsideClick)
        launchAtLogin = value(.launchAtLogin, default: defaults.launchAtLogin)
        appearance = value(.appearance, default: defaults.appearance)
        animationSpeed = value(.animationSpeed, default: defaults.animationSpeed)
        usesCompactCards = value(.usesCompactCards, default: defaults.usesCompactCards)
        usesDepthEffects = value(.usesDepthEffects, default: defaults.usesDepthEffects)
        hasSeenWelcome = value(.hasSeenWelcome, default: true)
        isCapturePaused = value(.isCapturePaused, default: defaults.isCapturePaused)
        capturePausedUntil = value(.capturePausedUntil, default: Date?.none)
        capturesClipboardOnLaunch = value(.capturesClipboardOnLaunch, default: defaults.capturesClipboardOnLaunch)
        skipsConfidentialCopies = value(.skipsConfidentialCopies, default: defaults.skipsConfidentialCopies)
        excludedApplications = value(.excludedApplications, default: [])
        skipsCardNumbers = value(.skipsCardNumbers, default: defaults.skipsCardNumbers)
        ignoredTexts = value(.ignoredTexts, default: [])
        notesFolderIDs = value(.notesFolderIDs, default: [])
        notesFoldersConfigured = value(.notesFoldersConfigured, default: !notesFolderIDs.isEmpty)
        pastesDirectly = value(.pastesDirectly, default: defaults.pastesDirectly)
        pasteQueueHotkey = value(.pasteQueueHotkey, default: defaults.pasteQueueHotkey)
        isPlainPasteEnabled = value(.isPlainPasteEnabled, default: defaults.isPlainPasteEnabled)
        plainPasteHotkey = value(.plainPasteHotkey, default: defaults.plainPasteHotkey)
        radialOptions = value(.radialOptions, default: defaults.radialOptions)
        searchesImageText = value(.searchesImageText, default: defaults.searchesImageText)
        storageLimit = value(.storageLimit, default: defaults.storageLimit)
        deletedCardRetention = value(.deletedCardRetention, default: defaults.deletedCardRetention)
    }

    /// Pauses saving copies, for a while or until it is resumed.
    public mutating func pauseCapture(for duration: TimeInterval? = nil, now: Date = Date()) {
        isCapturePaused = true
        capturePausedUntil = duration.map(now.addingTimeInterval)
    }

    public mutating func resumeCapture() {
        isCapturePaused = false
        capturePausedUntil = nil
    }

    /// Whether a pause was only meant to last until a moment that is over.
    public func pauseIsOver(at now: Date = Date()) -> Bool {
        guard isCapturePaused, let capturePausedUntil else { return false }
        return capturePausedUntil <= now
    }

    /// The shortcut to register, or `nil` when the user turned the hotkey off.
    public var activeHotkey: HotkeyDefinition? {
        isHotkeyEnabled && hotkey.isValid ? hotkey : nil
    }

    /// The shortcut that pastes without formatting, or `nil` while it is switched off.
    public var activePlainPasteHotkey: HotkeyDefinition? {
        isPlainPasteEnabled && plainPasteHotkey.isValid ? plainPasteHotkey : nil
    }

    /// What copies must not contain, in the form ``ClipboardService`` takes.
    public var captureRules: CaptureRules { CaptureRules(skipsCardNumbers: skipsCardNumbers, ignoredTexts: ignoredTexts) }

    /// Applications excluded from capture, in the form ``ClipboardService`` takes.
    public var exclusion: ExcludedApplications {
        ExcludedApplications(bundleIdentifiers: Set(excludedApplications))
    }
}

/// `UserDefaults`-backed settings, observed by the Settings window and by the
/// controllers that act on them.
///
/// Writes are made on every change, so nothing else has to remember to save.
@MainActor
public final class KopiSettingsStore: ObservableObject {
    /// Defaults suite. An explicit suite is used rather than `.standard` because the
    /// command line build runs without an application bundle and therefore has no
    /// bundle identifier to key preferences by.
    public static let suiteName = "com.kopi.Kopi"
    public static let storageKey = "kopi.settings"

    @Published public private(set) var settings: KopiSettings

    private let defaults: UserDefaults

    /// Tests can inject an isolated preferences suite.
    public init(defaults: UserDefaults? = nil) {
        let resolved = defaults ?? UserDefaults(suiteName: Self.suiteName) ?? .standard
        self.defaults = resolved
        self.settings = Self.load(from: resolved)
    }

    /// Applies a change and persists the result.
    public func update(_ change: (inout KopiSettings) -> Void) {
        var updated = settings
        change(&updated)
        replace(with: updated)
    }

    public func replace(with updated: KopiSettings) {
        guard updated != settings || defaults.data(forKey: Self.storageKey) == nil else { return }
        settings = updated
        guard let data = try? JSONEncoder().encode(updated) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    public func reset() {
        defaults.removeObject(forKey: Self.storageKey)
        settings = KopiSettings()
    }

    private static func load(from defaults: UserDefaults) -> KopiSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(KopiSettings.self, from: data)
        else {
            return KopiSettings()
        }
        return decoded
    }
}
