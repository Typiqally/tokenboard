import Foundation

/// How much agent work a stretch of focus held, graded per UTC quarter hour from the tool calls in it.
///
/// Focus blocks only record *that* something happened in a five-minute slice. An agent that keeps trickling along
/// in the background (one tool call every few minutes, overnight) bridges into hours of focus that are not the
/// same as an hour of dense work. The grade keeps that time visible but counts it for less.
public enum WorkDensityTier: Int, CaseIterable, Comparable, Codable, Sendable {
    case light
    case steady
    case dense

    public static func < (lhs: WorkDensityTier, rhs: WorkDensityTier) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The single source of truth for grading density. Tool calls are the signal because they are the only counter
/// stored at real quarter-hour grain for history imported before requests were recorded per response, and they
/// mean the same across models. A quarter hour of pure conversation (requests without tools) grades light; that
/// is a known limit.
public struct WorkDensityPolicy: Equatable, Sendable {
    /// Tool calls in one quarter hour from which it counts as steady work.
    public let steadyToolCalls: Int64
    /// Tool calls in one quarter hour from which it counts as dense work.
    public let denseToolCalls: Int64
    /// Share of a minute each tier counts for, in percent.
    public let lightPercent: Int
    public let steadyPercent: Int
    public let densePercent: Int

    public static let standard = WorkDensityPolicy(
        steadyToolCalls: 10,
        denseToolCalls: 40,
        lightPercent: 25,
        steadyPercent: 60,
        densePercent: 100
    )

    public init(
        steadyToolCalls: Int64,
        denseToolCalls: Int64,
        lightPercent: Int,
        steadyPercent: Int,
        densePercent: Int
    ) {
        precondition(0 < steadyToolCalls && steadyToolCalls < denseToolCalls, "density thresholds must ascend")
        precondition(
            0 <= lightPercent && lightPercent <= steadyPercent && steadyPercent <= densePercent && densePercent <= 100,
            "density weights must ascend within 0...100"
        )
        self.steadyToolCalls = steadyToolCalls
        self.denseToolCalls = denseToolCalls
        self.lightPercent = lightPercent
        self.steadyPercent = steadyPercent
        self.densePercent = densePercent
    }

    public func tier(toolCalls: Int64) -> WorkDensityTier {
        if toolCalls >= denseToolCalls { return .dense }
        if toolCalls >= steadyToolCalls { return .steady }
        return .light
    }

    /// `nil` is ungraded time, before tool calls were counted, which counts in full.
    public func percent(for tier: WorkDensityTier?) -> Int {
        switch tier {
        case .light: lightPercent
        case .steady: steadyPercent
        case .dense: densePercent
        case nil: 100
        }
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

/// The tool calls of each quarter hour, ready to grade the five-minute steps of focus blocks.
public struct WorkDensityProfile: Equatable, Sendable {
    /// No density known: every step is ungraded and counts in full, as focus did before density existed.
    public static let ungraded = WorkDensityProfile(
        coverageStart: nil,
        quarterHours: [],
        provider: nil,
        now: .distantFuture
    )

    public let policy: WorkDensityPolicy
    /// Start of the first quarter hour with counted tool calls. Earlier steps are ungraded, never light: history
    /// imported before activity counting has slices but no tool calls.
    private let coverageStart: Int64?
    private let toolCalls: [Int64: Int64]
    private let now: Date

    /// - Parameters:
    ///   - coverageStart: when tool calls were first counted, from the ledger; `nil` when they never were.
    ///   - quarterHours: tool-call buckets covering at least the graded interval.
    ///   - provider: grade only this provider's tool calls, matching a provider-filtered snapshot.
    ///   - now: the quarter hour still in progress is extrapolated from its elapsed part, so the live day does
    ///     not grade the current quarter as light just because it has barely started.
    public init(
        coverageStart: Date?,
        quarterHours: [AgentActivityQuarterHour],
        provider: Provider?,
        now: Date,
        policy: WorkDensityPolicy = .standard
    ) {
        var toolCalls: [Int64: Int64] = [:]
        for row in quarterHours where provider == nil || row.provider == provider {
            let (sum, overflow) = toolCalls[row.bucketStart, default: 0].addingReportingOverflow(row.quantity)
            toolCalls[row.bucketStart] = overflow ? .max : sum
        }
        self.policy = policy
        self.coverageStart = coverageStart.map(UsageBucket.start(of:))
        self.toolCalls = toolCalls
        self.now = now
    }

    public var isGraded: Bool { coverageStart != nil }

    /// The tier of the quarter hour holding `date`, or `nil` when density is unknown there.
    public func tier(at date: Date) -> WorkDensityTier? {
        guard let coverageStart else { return nil }
        let bucket = UsageBucket.start(of: date)
        guard bucket >= coverageStart else { return nil }
        let count = toolCalls[bucket] ?? 0
        return policy.tier(toolCalls: projected(count, bucket: bucket))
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

/// Focus minutes by density tier. Every minute is in exactly one tier, so they add up to the focus total.
public struct WorkDensityMinutes: Equatable, Sendable {
    public var light: Int
    public var steady: Int
    public var dense: Int
    /// Minutes before tool calls were counted.
    public var ungraded: Int

    public static let zero = WorkDensityMinutes(light: 0, steady: 0, dense: 0, ungraded: 0)

    public init(light: Int, steady: Int, dense: Int, ungraded: Int) {
        self.light = light
        self.steady = steady
        self.dense = dense
        self.ungraded = ungraded
    }

    public var totalMinutes: Int { light + steady + dense + ungraded }

    /// Focus weighted by tier, rounded half up to whole minutes.
    public func gradedMinutes(policy: WorkDensityPolicy = .standard) -> Int {
        (weightedHundredths(policy: policy) + 50) / 100
    }

    /// Minutes times tier percent, so sums stay exact until the final rounding.
    public func weightedHundredths(policy: WorkDensityPolicy = .standard) -> Int {
        light * policy.lightPercent
            + steady * policy.steadyPercent
            + dense * policy.densePercent
            + ungraded * policy.percent(for: nil)
    }

    public mutating func add(minutes: Int, tier: WorkDensityTier?) {
        switch tier {
        case .light: light += minutes
        case .steady: steady += minutes
        case .dense: dense += minutes
        case nil: ungraded += minutes
        }
    }

    public static func + (lhs: WorkDensityMinutes, rhs: WorkDensityMinutes) -> WorkDensityMinutes {
        WorkDensityMinutes(
            light: lhs.light + rhs.light,
            steady: lhs.steady + rhs.steady,
            dense: lhs.dense + rhs.dense,
            ungraded: lhs.ungraded + rhs.ungraded
        )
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
