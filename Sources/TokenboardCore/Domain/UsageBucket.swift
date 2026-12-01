import Foundation

/// Usage is stored in UTC-aligned quarter-hour buckets. Every current UTC offset is a multiple of 15 minutes, so
/// the local days and hours of any zone are exact unions of buckets, and a day is cut only when it is viewed.
public enum UsageBucket {
    public static let seconds: Int64 = 900

    /// The start of the bucket holding `date`, as Unix seconds.
    public static func start(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 / Double(seconds)).rounded(.down)) * seconds
    }
}

/// The instants a usage record may plausibly carry. Neither supported agent wrote logs before 2020, and a
/// record from beyond tomorrow comes from a broken clock or a corrupt line. Records outside are skipped at
/// ingestion, and reads ignore anything outside that an older version stored.
public enum UsageTimestampPolicy {
    /// 2020-01-01T00:00:00Z.
    public static let earliest = Date(timeIntervalSince1970: 1_577_836_800)
    /// How far past the current time a record may be, for clock skew between machines and zones.
    public static let futureTolerance: TimeInterval = 86_400

    public static func accepts(_ timestamp: Date, now: Date) -> Bool {
        timestamp >= earliest && timestamp <= now.addingTimeInterval(futureTolerance)
    }

    /// The instants an All Time read may span.
    static func readableRange(now: Date) -> DateInterval {
        DateInterval(start: earliest, end: max(earliest, now.addingTimeInterval(futureTolerance + 1)))
    }
}

/// A local day or hour of the viewing calendar, as the half-open instant range it covers.
struct LocalPeriod: Equatable, Sendable {
    let start: Date
    let end: Date

    enum Unit {
        case day
        case hour

        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .hour: .hour
            }
        }
    }

    /// Consecutive, non-overlapping periods of `calendar` that cover `interval`.
    ///
    /// Each period runs from where the previous one ended to the end of the calendar unit holding that instant.
    /// So a repeated wall-clock hour (a fall-back, including Lord Howe's 30-minute one) becomes its own shorter
    /// or repeated period, a skipped hour or midnight is simply absent, and no instant is counted twice or lost.
    static func periods(_ unit: Unit, covering interval: DateInterval, calendar: Calendar) -> [LocalPeriod] {
        guard interval.duration > 0 else { return [] }
        var cursor = calendar.dateInterval(of: unit.component, for: interval.start)?.start ?? interval.start
        var result: [LocalPeriod] = []
        while cursor < interval.end {
            let unitEnd = calendar.dateInterval(of: unit.component, for: cursor)?.end
            // A calendar that cannot answer, or answers with a unit not ending after the cursor, still moves on by
            // one bucket rather than failing a read or looping.
            let end = unitEnd.flatMap { $0 > cursor ? $0 : nil }
                ?? cursor.addingTimeInterval(TimeInterval(UsageBucket.seconds))
            result.append(LocalPeriod(start: cursor, end: end))
            cursor = end
        }
        return result
    }
}
