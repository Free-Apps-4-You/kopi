import Foundation

/// The most room the history may take. The oldest cards make way first. Pinned and collected ones
/// always stay and do not count.
public enum StorageLimit: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case unlimited, quarterGigabyte, halfGigabyte, oneGigabyte, fiveGigabytes

    public var id: String { rawValue }

    public var byteCount: Int? {
        switch self {
        case .unlimited: nil
        case .quarterGigabyte: 250_000_000
        case .halfGigabyte: 500_000_000
        case .oneGigabyte: 1_000_000_000
        case .fiveGigabytes: 5_000_000_000
        }
    }

    public var displayName: String {
        switch self {
        case .unlimited: "No limit"
        case .quarterGigabyte: "250 MB"
        case .halfGigabyte: "500 MB"
        case .oneGigabyte: "1 GB"
        case .fiveGigabytes: "5 GB"
        }
    }
}

/// How long a deleted card can be brought back.
public enum DeletedCardRetention: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// Only for the moment the footer offers to undo it.
    case none
    case oneDay, sevenDays, thirtyDays

    public var id: String { rawValue }

    public var lifetime: TimeInterval {
        switch self {
        case .none: 0
        case .oneDay: 24 * 60 * 60
        case .sevenDays: 7 * 24 * 60 * 60
        case .thirtyDays: 30 * 24 * 60 * 60
        }
    }

    public var displayName: String {
        switch self {
        case .none: "Don’t keep"
        case .oneDay: "1 day"
        case .sevenDays: "7 days"
        case .thirtyDays: "30 days"
        }
    }
}
