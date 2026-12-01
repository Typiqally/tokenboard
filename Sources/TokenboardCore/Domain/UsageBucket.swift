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

    /// The consecutive periods of `calendar` that intersect `interval`. Days of 23 or 25 hours and days whose
    /// midnight is skipped follow the calendar's own rules.
    static func periods(_ unit: Unit, covering interval: DateInterval, calendar: Calendar) throws -> [LocalPeriod] {
        guard interval.duration > 0 else { return [] }
        guard var period = calendar.dateInterval(of: unit.component, for: interval.start) else {
            throw LedgerError.corruptData("could not calculate a local period")
        }
        var result: [LocalPeriod] = []
        while period.start < interval.end {
            result.append(LocalPeriod(start: period.start, end: period.end))
            guard let next = calendar.dateInterval(of: unit.component, for: period.end),
                  next.start >= period.end, next.end > next.start else {
                throw LedgerError.corruptData("could not calculate a local period")
            }
            period = next
        }
        return result
    }
}
