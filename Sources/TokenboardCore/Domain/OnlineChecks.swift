import Foundation

/// A released version, `0.11.0`. Tags carry a `v` in front.
public struct ReleaseVersion: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// `nil` for anything but three plain numbers: this text comes from the internet and ends up in an address.
    public init?(_ text: String) {
        let parts = (text.hasPrefix("v") ? text.dropFirst() : text[...])
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard (1...6).contains(part.utf8.count),
                  part.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        (major, minor, patch) = (numbers[0], numbers[1], numbers[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// ⚙︎ → Online Checks. Both are on once the user has seen the notice; before that nothing goes online.
public struct OnlineCheckSettings: Codable, Equatable, Sendable {
    public var updatesPrices: Bool
    public var checksForNewVersions: Bool

    public static let `default` = OnlineCheckSettings(updatesPrices: true, checksForNewVersions: true)
    public static let offline = OnlineCheckSettings(updatesPrices: false, checksForNewVersions: false)

    public init(updatesPrices: Bool, checksForNewVersions: Bool) {
        self.updatesPrices = updatesPrices
        self.checksForNewVersions = checksForNewVersions
    }

    public var isOffline: Bool { self == .offline }
}

/// What the online checks remember between launches, so relaunching does not ask GitHub again.
public struct OnlineCheckRecord: Codable, Equatable, Sendable {
    public static let interval: TimeInterval = 24 * 60 * 60
    public static let firstRetry: TimeInterval = 60 * 60

    public var lastAttempt: Date?
    public var lastSuccess: Date?
    /// Failed checks since the last one that worked.
    public var failures = 0
    public var latestRelease: ReleaseVersion?

    public init() {}

    /// Once a day; after a failure an hour later, then two, four and so on up to a day.
    public func nextDue(now: Date) -> Date {
        // An attempt ahead of the clock means the clock was set back; waiting for it could take years.
        guard let lastAttempt, lastAttempt <= now else { return now }
        guard failures > 0 else { return lastAttempt.addingTimeInterval(Self.interval) }
        let delay = Self.firstRetry * pow(2, Double(min(failures, 6) - 1))
        return lastAttempt.addingTimeInterval(min(delay, Self.interval))
    }
}
