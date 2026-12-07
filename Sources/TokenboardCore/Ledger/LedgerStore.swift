import Foundation

public struct DailyUsageRow: Equatable, Sendable {
    public let localDay: LocalDay
    public let provider: Provider
    public let observedModelID: String
    public let metric: UsageMetric
    public let aggregation: MetricAggregation
    public let quantity: Int64

    public init(
        localDay: LocalDay,
        provider: Provider,
        observedModelID: String,
        metric: UsageMetric,
        aggregation: MetricAggregation,
        quantity: Int64
    ) {
        self.localDay = localDay
        self.provider = provider
        self.observedModelID = observedModelID
        self.metric = metric
        self.aggregation = aggregation
        self.quantity = quantity
    }
}

public struct HourlyUsageRow: Equatable, Sendable {
    public let hourStart: Date
    public let localDay: LocalDay
    public let provider: Provider
    public let observedModelID: String
    public let metric: UsageMetric
    public let aggregation: MetricAggregation
    public let quantity: Int64

    public init(
        hourStart: Date,
        localDay: LocalDay,
        provider: Provider,
        observedModelID: String,
        metric: UsageMetric,
        aggregation: MetricAggregation,
        quantity: Int64
    ) {
        self.hourStart = hourStart
        self.localDay = localDay
        self.provider = provider
        self.observedModelID = observedModelID
        self.metric = metric
        self.aggregation = aggregation
        self.quantity = quantity
    }
}

public struct ActivitySliceRow: Equatable, Sendable {
    public let sliceStart: Date
    public let localDay: LocalDay
    public let provider: Provider

    public init(
        sliceStart: Date,
        localDay: LocalDay,
        provider: Provider
    ) {
        self.sliceStart = sliceStart
        self.localDay = localDay
        self.provider = provider
    }
}

public struct ActivityObservation: Equatable, Sendable {
    public let timestamp: Date
    public let provider: Provider

    public init(timestamp: Date, provider: Provider) {
        self.timestamp = timestamp
        self.provider = provider
    }
}

public struct SkippedRecord: Equatable, Sendable {
    public let sourceFingerprint: String
    public let byteOffset: Int64
    public let recordHash: String
    public let parserVersion: Int
    public let reason: String

    public init(
        sourceFingerprint: String,
        byteOffset: Int64,
        recordHash: String,
        parserVersion: Int,
        reason: String
    ) {
        self.sourceFingerprint = sourceFingerprint
        self.byteOffset = byteOffset
        self.recordHash = recordHash
        self.parserVersion = parserVersion
        self.reason = reason
    }
}

/// How much of a source was imported before its agent activity was counted, as byte offsets from its start.
///
/// The two counter families started at different times: usage-derived counters (requests, context, activity
/// tokens) are missing below `usageEnd`, adapter counters (tasks, tool calls, changed lines) below `adapterEnd`.
/// A backfill reads up to `end` once and adds each family only for its own prefix.
public struct AgentActivityBackfillPrefix: Equatable, Sendable {
    public let usageEnd: Int64
    public let adapterEnd: Int64

    public static let counted = AgentActivityBackfillPrefix(usageEnd: 0, adapterEnd: 0)

    public init(usageEnd: Int64, adapterEnd: Int64) {
        self.usageEnd = usageEnd
        self.adapterEnd = adapterEnd
    }

    public var end: Int64 { max(usageEnd, adapterEnd) }
    public var isCounted: Bool { end == 0 }
}

public protocol LedgerStore: Sendable {
    func migrate() async throws
    /// Atomically stores usage, the agent activity observed on the same lines, skipped records, and the
    /// checkpoint that follows them. Everything is keyed by instant; no zone is involved in writing.
    func commit(
        _ usage: [NormalizedUsage],
        agentActivity: [AgentActivityObservation],
        skipped: [SkippedRecord],
        checkpoint: SourceCheckpoint
    ) async throws
    /// The prefix of a source whose agent activity has not been counted yet, or `nil` when the source has no
    /// checkpoint.
    func agentActivityBackfillPrefix(for fingerprint: String) async throws -> AgentActivityBackfillPrefix?
    /// Stores backfilled agent activity and marks the source fully counted, only if its uncounted prefix is still
    /// `expected`. Either both happen or neither does.
    func commitAgentActivityBackfill(
        _ rows: [AgentActivityBucketRow],
        fingerprint: String,
        expected: AgentActivityBackfillPrefix
    ) async throws
    func backfillActivitySlices(_ observations: [ActivityObservation]) async throws
    /// `commit`, plus the billed responses counted for the first time on these lines. A response recorded by
    /// another commit since the caller read its owner fails the whole commit with
    /// `LedgerError.staleBilledResponseClaim`.
    func commit(
        _ usage: [NormalizedUsage],
        agentActivity: [AgentActivityObservation],
        billedResponses: [BilledResponseClaim],
        skipped: [SkippedRecord],
        checkpoint: SourceCheckpoint
    ) async throws
    /// Who counted each of these responses, for those already counted.
    func billedResponseOwners(_ ids: Set<BilledResponseID>) async throws -> [BilledResponseID: BilledResponseOwner]
    /// The end of the prefix a source imported before billed responses were recorded (`0` once corrected), or
    /// `nil` when the source has no checkpoint.
    func billedResponsesRecordedFrom(for fingerprint: String) async throws -> Int64?
    /// Subtracts the copies a source's old import counted and marks it corrected, only while its prefix is still
    /// `expectedPrefixEnd`. Either all of it happens or none of it does.
    func commitBilledResponseCorrection(
        _ correction: BilledResponseCorrection,
        fingerprint: String,
        expectedPrefixEnd: Int64
    ) async throws
    /// Reads cut days and hours in `calendar`, the zone the user is viewing from, whatever zone the usage was
    /// recorded in. Every returned `LocalDay` is in that calendar's zone.
    func usageRows(in interval: DateInterval?, calendar: Calendar) async throws -> [DailyUsageRow]
    func hourlyUsageRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) async throws -> [HourlyUsageRow]
    func hourlyUsageCoverageStart() async throws -> Date?
    func activitySliceRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) async throws -> [ActivitySliceRow]
    func activitySliceCoverageStart() async throws -> Date?
    func agentActivityRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) async throws -> [AgentActivityRow]
    /// One counter per UTC quarter hour and provider inside `interval`, summed over models. Only summed counters
    /// are allowed.
    func agentActivityQuarterHours(
        _ counter: AgentActivityCounter,
        in interval: DateInterval
    ) async throws -> [AgentActivityQuarterHour]
    /// The start of the first quarter hour in which `counter` was counted above zero, or `nil` when it never was.
    func agentActivityCoverageStart(_ counter: AgentActivityCounter) async throws -> Date?
    /// From when the `tasks` counter counts only prompts a person typed; `nil` when no task was ever counted.
    func humanPromptCoverageStart() async throws -> Date?
    func checkpoint(for fingerprint: String) async throws -> SourceCheckpoint?
    /// Re-keys the checkpoint stored under `legacyFingerprint`, and everything stored by that source, to
    /// `fingerprint`, only while it still equals `expected` and `fingerprint` has none. Returns whether it moved.
    func adoptCheckpoint(
        from legacyFingerprint: String,
        to fingerprint: String,
        expecting expected: SourceCheckpoint
    ) async throws -> Bool
    func sourceFingerprint(provider: Provider, stableID: String) async throws -> String
    func recordIdentityHash(_ value: String) async throws -> String
    func pricingSnapshot() async throws -> PricingSnapshot
    func latestAppliedPricingCatalogJSON() async throws -> Data?
    func applyPricingCatalog(
        _ catalog: ValidatedPricingCatalog,
        canonicalJSON: Data,
        origin: String,
        validationSummary: String
    ) async throws
}

public extension LedgerStore {
    /// Stores that do not record billed responses count every line, as before.
    func commit(
        _ usage: [NormalizedUsage],
        agentActivity: [AgentActivityObservation],
        billedResponses: [BilledResponseClaim],
        skipped: [SkippedRecord],
        checkpoint: SourceCheckpoint
    ) async throws {
        try await commit(usage, agentActivity: agentActivity, skipped: skipped, checkpoint: checkpoint)
    }

    func billedResponseOwners(_ ids: Set<BilledResponseID>) async throws -> [BilledResponseID: BilledResponseOwner] {
        [:]
    }

    func billedResponsesRecordedFrom(for fingerprint: String) async throws -> Int64? { 0 }

    func commitBilledResponseCorrection(
        _ correction: BilledResponseCorrection,
        fingerprint: String,
        expectedPrefixEnd: Int64
    ) async throws {}

    func commit(
        _ usage: [NormalizedUsage],
        skipped: [SkippedRecord],
        checkpoint: SourceCheckpoint
    ) async throws {
        try await commit(usage, agentActivity: [], skipped: skipped, checkpoint: checkpoint)
    }

    func agentActivityRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) async throws -> [AgentActivityRow] {
        []
    }

    /// Stores that do not keep quarter-hour activity grade nothing: density stays unknown.
    func agentActivityQuarterHours(
        _ counter: AgentActivityCounter,
        in interval: DateInterval
    ) async throws -> [AgentActivityQuarterHour] {
        []
    }

    func agentActivityCoverageStart(_ counter: AgentActivityCounter) async throws -> Date? { nil }

    func humanPromptCoverageStart() async throws -> Date? {
        try await agentActivityCoverageStart(.tasks)
    }

    /// Stores without legacy source keys have nothing to adopt.
    func adoptCheckpoint(
        from legacyFingerprint: String,
        to fingerprint: String,
        expecting expected: SourceCheckpoint
    ) async throws -> Bool {
        false
    }

    func hourlyUsageRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) async throws -> [HourlyUsageRow] {
        []
    }

    func hourlyUsageCoverageStart() async throws -> Date? {
        try await hourlyUsageRows(in: nil, calendar: Calendar(identifier: .gregorian)).map(\.hourStart).min()
    }

    func activitySliceRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) async throws -> [ActivitySliceRow] {
        []
    }

    func activitySliceCoverageStart() async throws -> Date? {
        try await activitySliceRows(in: nil, calendar: Calendar(identifier: .gregorian)).map(\.sliceStart).min()
    }
}
