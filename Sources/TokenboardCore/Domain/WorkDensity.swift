import Foundation

/// How much agent work a stretch of focus held, graded per UTC quarter hour from its tool calls compared with the
/// user's own typical pace (`WorkDensityBaseline`).
///
/// Focus blocks only record *that* something happened in a five-minute slice. An agent that keeps trickling along
/// in the background (one tool call every few minutes, overnight) bridges into hours of focus that are not the
/// same as an hour of dense work. The grade keeps that time visible but counts it for less.
public enum WorkDensityTier: Int, CaseIterable, Comparable, Sendable {
    case trickle
    case light
    case steady
    case dense
    /// Well past the user's typical pace. Counts the same as dense; only how it is drawn tells it apart.
    case peak

    public static func < (lhs: WorkDensityTier, rhs: WorkDensityTier) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The single source of truth for grading density. Tool calls are the signal because they are the only counter
/// stored at real quarter-hour grain for history imported before requests were recorded per response, and they
/// mean the same across models. A quarter hour of pure conversation (requests without tools) grades trickle; that
/// is a known limit.
public struct WorkDensityPolicy: Equatable, Sendable {
    /// Local days before a day whose tool calls set its baseline.
    public let baselineDayCount: Int
    /// Days with tool calls the lookback needs before the baseline becomes personal; until then it is
    /// `defaultBaseline`.
    public let minimumBaselineDayCount: Int
    /// Tool calls per quarter hour assumed while there is too little history.
    public let defaultBaseline: Int64
    /// The lowest personal baseline, so a history of only light work still spreads over the levels.
    public let minimumBaseline: Int64
    /// Quarter hours under this share of the call-weighted median, in percent, are background trickle and left
    /// out of the median.
    public let baselineCutoffPercent: Int
    /// Where light, steady, dense and peak start, in percent of the baseline; below the first is trickle.
    public let thresholdPercents: [Int]
    /// Share of a minute each tier counts for, in percent, trickle through peak.
    public let weightPercents: [Int]

    public static let standard = WorkDensityPolicy(
        baselineDayCount: 28,
        minimumBaselineDayCount: 7,
        defaultBaseline: 30,
        minimumBaseline: 10,
        baselineCutoffPercent: 20,
        thresholdPercents: [10, 40, 80, 150],
        weightPercents: [10, 35, 65, 100, 100]
    )

    public init(
        baselineDayCount: Int,
        minimumBaselineDayCount: Int,
        defaultBaseline: Int64,
        minimumBaseline: Int64,
        baselineCutoffPercent: Int,
        thresholdPercents: [Int],
        weightPercents: [Int]
    ) {
        precondition(
            0 < minimumBaselineDayCount && minimumBaselineDayCount <= baselineDayCount,
            "baseline days must be positive and cover the minimum"
        )
        precondition(0 < minimumBaseline && minimumBaseline <= defaultBaseline, "baselines must be positive")
        precondition(0 <= baselineCutoffPercent && baselineCutoffPercent <= 100, "the cutoff is a share of the median")
        precondition(
            thresholdPercents.count == WorkDensityTier.allCases.count - 1
                && thresholdPercents.first.map { $0 > 0 } == true
                && zip(thresholdPercents, thresholdPercents.dropFirst()).allSatisfy { $0 < $1 },
            "density thresholds must be positive and ascend"
        )
        precondition(
            weightPercents.count == WorkDensityTier.allCases.count
                && weightPercents.allSatisfy { 0 <= $0 && $0 <= 100 }
                && zip(weightPercents, weightPercents.dropFirst()).allSatisfy { $0 <= $1 },
            "density weights must ascend within 0...100"
        )
        self.baselineDayCount = baselineDayCount
        self.minimumBaselineDayCount = minimumBaselineDayCount
        self.defaultBaseline = defaultBaseline
        self.minimumBaseline = minimumBaseline
        self.baselineCutoffPercent = baselineCutoffPercent
        self.thresholdPercents = thresholdPercents
        self.weightPercents = weightPercents
    }

    /// The tier of a quarter hour with `toolCalls` against `baseline` tool calls per quarter hour, compared in
    /// integers (calls × 100 against baseline × percent) so the edges are exact.
    public func tier(toolCalls: Int64, baseline: Int64) -> WorkDensityTier {
        let scaled = Self.saturatingProduct(max(toolCalls, 0), 100)
        var tier = WorkDensityTier.trickle
        for (index, percent) in thresholdPercents.enumerated()
        where scaled >= Self.saturatingProduct(baseline, Int64(percent)) {
            tier = WorkDensityTier(rawValue: index + 1) ?? .peak
        }
        return tier
    }

    /// `nil` is ungraded time, before tool calls were counted, which counts in full.
    public func percent(for tier: WorkDensityTier?) -> Int {
        tier.map { weightPercents[$0.rawValue] } ?? 100
    }

    private static func saturatingProduct(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (product, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? .max : product
    }
}

/// The typical pace a local day is graded against.
///
/// It is the median tool calls of the working quarter hours in the `baselineDayCount` local days before the day.
/// Working quarter hours are those with at least `baselineCutoffPercent` of the call-weighted median, the count at
/// which half of all calls are reached: a long tail of quiet overnight quarter hours barely moves that weighted
/// median, so it finds and drops the trickle without dragging the baseline down, while the plain median of what
/// is left stays at the user's ordinary pace (the weighted median itself sits well above it when counts are
/// skewed, as they usually are). Each day's baseline comes only from the days before it, so a day keeps its grade
/// as history grows.
public struct WorkDensityBaseline: Equatable, Sendable {
    /// Tool calls per quarter hour.
    public let toolCalls: Int64
    /// Days with tool calls in the lookback.
    public let activeDayCount: Int
    /// `false` while the lookback holds fewer than `minimumBaselineDayCount` active days and the policy's default
    /// stands in.
    public let isPersonal: Bool

    public init(toolCalls: Int64, activeDayCount: Int, isPersonal: Bool) {
        self.toolCalls = toolCalls
        self.activeDayCount = activeDayCount
        self.isPersonal = isPersonal
    }

    /// The baseline from the tool-call counts of the lookback's quarter hours with calls.
    static func make(counts: [Int64], activeDayCount: Int, policy: WorkDensityPolicy) -> WorkDensityBaseline {
        guard activeDayCount >= policy.minimumBaselineDayCount, !counts.isEmpty else {
            return WorkDensityBaseline(toolCalls: policy.defaultBaseline, activeDayCount: activeDayCount, isPersonal: false)
        }
        let sorted = counts.sorted()
        let cutoff = saturatingProduct(callWeightedMedian(sorted), Int64(policy.baselineCutoffPercent))
        // The weighted median itself passes the cutoff, so at least one quarter hour is left.
        let working = sorted.filter { saturatingProduct($0, 100) >= cutoff }
        let median = working[(working.count - 1) / 2]
        return WorkDensityBaseline(
            toolCalls: max(median, policy.minimumBaseline),
            activeDayCount: activeDayCount,
            isPersonal: true
        )
    }

    /// The first count, in ascending order, at which half of all calls have been reached.
    private static func callWeightedMedian(_ sorted: [Int64]) -> Int64 {
        let total = sorted.reduce(Int64.zero) { saturatingSum($0, $1) }
        let half = total / 2 + total % 2
        var cumulative: Int64 = 0
        for count in sorted {
            cumulative = saturatingSum(cumulative, count)
            if cumulative >= half { return count }
        }
        return sorted[sorted.count - 1]
    }

    private static func saturatingSum(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }

    private static func saturatingProduct(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (product, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? .max : product
    }
}

/// Tool calls in one UTC quarter hour for one provider, summed over models, as the ledger stores them.
public struct AgentActivityQuarterHour: Equatable, Sendable {
    /// Unix seconds, a multiple of `UsageBucket.seconds`.
    public let bucketStart: Int64
    public let provider: Provider
    public let quantity: Int64

    public init(bucketStart: Int64, provider: Provider, quantity: Int64) {
        self.bucketStart = bucketStart
        self.provider = provider
        self.quantity = quantity
    }
}

/// The tool calls of each quarter hour with each local day's baseline, ready to grade the five-minute steps of
/// focus blocks.
public struct WorkDensityProfile: Equatable, Sendable {
    /// No density known: every step is ungraded and counts in full, as focus did before density existed.
    public static let ungraded = WorkDensityProfile(
        coverageStart: nil,
        quarterHours: [],
        provider: nil,
        now: .distantFuture,
        calendar: Calendar(identifier: .gregorian)
    )

    public let policy: WorkDensityPolicy
    /// Start of the first quarter hour with counted tool calls. Earlier steps are ungraded, never trickle: history
    /// imported before activity counting has slices but no tool calls.
    private let coverageStart: Int64?
    private let toolCalls: [Int64: Int64]
    /// Local day start (Unix seconds) of each quarter hour with tool calls.
    private let dayStartByBucket: [Int64: Int64]
    /// Baselines of the local days that hold tool calls; a step on any other day has none and grades trickle.
    private let baselineByDay: [Int64: WorkDensityBaseline]
    /// Tool-call counts of each local day's quarter hours with calls, by local day start, for baselines.
    private let countsByDay: [Int64: [Int64]]
    private let sortedDays: [Int64]
    private let calendar: Calendar
    private let now: Date

    /// - Parameters:
    ///   - coverageStart: when tool calls were first counted, from the ledger; `nil` when they never were.
    ///   - quarterHours: tool-call buckets covering the graded interval and the `baselineDayCount` local days
    ///     before it (`lookbackStart(for:calendar:)`), so the first graded day has its full baseline.
    ///   - provider: grade only this provider's tool calls, against a baseline of only its calls, matching a
    ///     provider-filtered snapshot.
    ///   - now: the quarter hour still in progress is extrapolated from its elapsed part, so the live day does
    ///     not grade the current quarter as trickle just because it has barely started.
    ///   - calendar: local days for baselines.
    public init(
        coverageStart: Date?,
        quarterHours: [AgentActivityQuarterHour],
        provider: Provider?,
        now: Date,
        calendar: Calendar,
        policy: WorkDensityPolicy = .standard
    ) {
        let coverage = coverageStart.map(UsageBucket.start(of:))
        var toolCalls: [Int64: Int64] = [:]
        for row in quarterHours
        where (provider == nil || row.provider == provider) && coverage.map({ row.bucketStart >= $0 }) == true {
            let (sum, overflow) = toolCalls[row.bucketStart, default: 0].addingReportingOverflow(row.quantity)
            toolCalls[row.bucketStart] = overflow ? .max : sum
        }
        var dayStartByBucket: [Int64: Int64] = [:]
        var countsByDay: [Int64: [Int64]] = [:]
        for (bucket, count) in toolCalls where count > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(bucket))
            let dayStart = Int64(calendar.startOfDay(for: date).timeIntervalSince1970)
            dayStartByBucket[bucket] = dayStart
            countsByDay[dayStart, default: []].append(count)
        }
        self.policy = policy
        self.coverageStart = coverage
        self.toolCalls = toolCalls
        self.dayStartByBucket = dayStartByBucket
        self.countsByDay = countsByDay
        self.calendar = calendar
        self.now = now
        let sortedDays = countsByDay.keys.sorted()
        self.sortedDays = sortedDays
        var baselineByDay: [Int64: WorkDensityBaseline] = [:]
        for day in sortedDays {
            baselineByDay[day] = Self.baseline(
                dayStart: day,
                sortedDays: sortedDays,
                countsByDay: countsByDay,
                calendar: calendar,
                policy: policy
            )
        }
        self.baselineByDay = baselineByDay
    }

    public var isGraded: Bool { coverageStart != nil }

    /// Where tool calls must be read from to grade days from `start` on: the start of the local day
    /// `baselineDayCount` days before the day holding `start`.
    public static func lookbackStart(
        for start: Date,
        calendar: Calendar,
        policy: WorkDensityPolicy = .standard
    ) throws -> Date {
        guard let lookback = calendar.date(byAdding: .day, value: -policy.baselineDayCount, to: calendar.startOfDay(for: start)) else {
            throw UsageHistoryError.calendarArithmeticFailure
        }
        return lookback
    }

    /// The tier of the quarter hour holding `date`, or `nil` when density is unknown there.
    public func tier(at date: Date) -> WorkDensityTier? {
        guard let coverageStart else { return nil }
        let bucket = UsageBucket.start(of: date)
        guard bucket >= coverageStart else { return nil }
        let count = projected(toolCalls[bucket] ?? 0, bucket: bucket)
        // No calls in this quarter hour: trickle against any baseline, so a day without calls needs none.
        guard count > 0, let day = dayStartByBucket[bucket], let baseline = baselineByDay[day] else { return .trickle }
        return policy.tier(toolCalls: count, baseline: baseline.toolCalls)
    }

    /// The baseline of the local day starting at `dayStart`; `nil` when density is not graded.
    public func baseline(forDayStartingAt dayStart: Date) -> WorkDensityBaseline? {
        guard isGraded else { return nil }
        let day = Int64(dayStart.timeIntervalSince1970.rounded(.down))
        if let known = baselineByDay[day] { return known }
        return Self.baseline(
            dayStart: day,
            sortedDays: sortedDays,
            countsByDay: countsByDay,
            calendar: calendar,
            policy: policy
        )
    }

    private static func baseline(
        dayStart: Int64,
        sortedDays: [Int64],
        countsByDay: [Int64: [Int64]],
        calendar: Calendar,
        policy: WorkDensityPolicy
    ) -> WorkDensityBaseline {
        let date = Date(timeIntervalSince1970: TimeInterval(dayStart))
        let windowStart = calendar.date(byAdding: .day, value: -policy.baselineDayCount, to: date)
            .map { Int64($0.timeIntervalSince1970) } ?? dayStart
        var counts: [Int64] = []
        var activeDays = 0
        var index = sortedDays.partitioningIndex { $0 >= windowStart }
        while index < sortedDays.count, sortedDays[index] < dayStart {
            let dayCounts = countsByDay[sortedDays[index], default: []]
            counts.append(contentsOf: dayCounts)
            activeDays += 1
            index += 1
        }
        return WorkDensityBaseline.make(counts: counts, activeDayCount: activeDays, policy: policy)
    }

    /// Scales the in-progress quarter hour up to a full one, from at least its first five minutes.
    private func projected(_ count: Int64, bucket: Int64) -> Int64 {
        let elapsed = now.timeIntervalSince1970 - Double(bucket)
        guard elapsed >= 0, elapsed < Double(UsageBucket.seconds) else { return count }
        let observed = max(elapsed, Double(WorkPatternCalculator.activitySliceMinutes * 60))
        let scaled = Double(count) * Double(UsageBucket.seconds) / observed
        return scaled >= Double(Int64.max) ? .max : Int64(scaled.rounded(.down))
    }
}

/// Focus minutes by density tier. Every minute is in exactly one tier or ungraded, so they add up to the focus
/// total.
public struct WorkDensityMinutes: Equatable, Sendable {
    private var byTier: [Int]
    /// Minutes before tool calls were counted.
    public var ungraded: Int

    public static let zero = WorkDensityMinutes(ungraded: 0)

    /// - Parameter minutes: minutes per tier; tiers left out have none.
    public init(_ minutes: [WorkDensityTier: Int] = [:], ungraded: Int) {
        byTier = WorkDensityTier.allCases.map { minutes[$0] ?? 0 }
        self.ungraded = ungraded
    }

    public subscript(tier: WorkDensityTier) -> Int {
        get { byTier[tier.rawValue] }
        set { byTier[tier.rawValue] = newValue }
    }

    /// Minutes at dense or above: the time the user worked at or past their typical pace.
    public var denseOrAbove: Int { self[.dense] + self[.peak] }

    public var totalMinutes: Int { byTier.reduce(ungraded, +) }

    /// Focus weighted by tier, rounded half up to whole minutes.
    public func gradedMinutes(policy: WorkDensityPolicy = .standard) -> Int {
        (weightedHundredths(policy: policy) + 50) / 100
    }

    /// Minutes times tier percent, so sums stay exact until the final rounding.
    public func weightedHundredths(policy: WorkDensityPolicy = .standard) -> Int {
        WorkDensityTier.allCases.reduce(ungraded * policy.percent(for: nil)) {
            $0 + self[$1] * policy.percent(for: $1)
        }
    }

    public mutating func add(minutes: Int, tier: WorkDensityTier?) {
        if let tier {
            self[tier] += minutes
        } else {
            ungraded += minutes
        }
    }

    public static func + (lhs: WorkDensityMinutes, rhs: WorkDensityMinutes) -> WorkDensityMinutes {
        var sum = lhs
        for tier in WorkDensityTier.allCases { sum[tier] += rhs[tier] }
        sum.ungraded += rhs.ungraded
        return sum
    }
}

/// A run of consecutive five-minute steps of one focus block with the same tier.
public struct WorkDensitySegment: Equatable, Sendable {
    public let start: Date
    public let end: Date
    /// `nil` when density is unknown for this stretch.
    public let tier: WorkDensityTier?

    public init(start: Date, end: Date, tier: WorkDensityTier?) {
        self.start = start
        self.end = end
        self.tier = tier
    }

    public var minuteCount: Int { Int(end.timeIntervalSince(start) / 60) }
}

private extension Array where Element == Int64 {
    /// The first index whose element satisfies `predicate`, for a predicate that is false then true over the
    /// sorted array.
    func partitioningIndex(where predicate: (Int64) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if predicate(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
