import Foundation

/// History retention setting, as offered in Settings.
public enum HistoryRetention: String, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    /// Kept until Kopi quits or restarts.
    case currentSession
    case sevenDays
    case thirtyDays
    case ninetyDays
    /// Kept until the user deletes it.
    case forever

    public static let `default`: HistoryRetention = .sevenDays

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .currentSession: "Current session"
        case .sevenDays: "7 days"
        case .thirtyDays: "30 days"
        case .ninetyDays: "90 days"
        case .forever: "Forever"
        }
    }

    /// Time an unpinned item survives since its last external copy, or `nil` when
    /// retention is not bounded by the clock.
    public var timeToLive: TimeInterval? {
        switch self {
        case .currentSession, .forever: nil
        case .sevenDays: 7 * 24 * 60 * 60
        case .thirtyDays: 30 * 24 * 60 * 60
        case .ninetyDays: 90 * 24 * 60 * 60
        }
    }

    public var isSessionScoped: Bool {
        self == .currentSession
    }

    /// Items last copied before this instant are expired, or `nil` when no item expires
    /// by age.
    public func expirationCutoff(now: Date) -> Date? {
        guard let timeToLive else { return nil }
        return now.addingTimeInterval(-timeToLive)
    }
}
