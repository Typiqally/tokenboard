import Foundation

enum SourceScanFileOperation: Equatable {
    case didOpenSource
}

public actor IncrementalScanner {
    private static let maximumBatchLines = 500

    private let ledger: any LedgerStore
    private let reader: JSONLReader
    private let sourceProbe: SourceProbe
    private let sourceOperation: @Sendable (SourceScanFileOperation) throws -> Void
    /// Bounds accepted record timestamps; see `UsageTimestampPolicy`.
    private let now: @Sendable () -> Date

    public init(
        ledger: any LedgerStore,
        reader: JSONLReader = JSONLReader(),
        sourceProbe: SourceProbe = SourceProbe(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ledger = ledger
        self.reader = reader
        self.sourceProbe = sourceProbe
        self.now = now
        sourceOperation = { _ in }
    }

    init(
        ledger: any LedgerStore,
        reader: JSONLReader = JSONLReader(),
        sourceProbe: SourceProbe = SourceProbe(),
        sourceOperation: @escaping @Sendable (SourceScanFileOperation) throws -> Void
    ) {
        self.ledger = ledger
        self.reader = reader
        self.sourceProbe = sourceProbe
        self.sourceOperation = sourceOperation
        now = { Date() }
    }

    public func scan(file: URL, provider: Provider) async throws -> ScanOutcome {
        let source: RetainedSourceFile
        do {
            source = try RetainedSourceFile(url: file)
        } catch RetainedSourceFileError.unsafeSource {
            return attention(.unsafeSource, offset: 0)
        }
        try sourceOperation(.didOpenSource)
        try Task.checkCancellation()
        let stableSourceID: String
        do {
            stableSourceID = try sourceProbe.stableID(in: source, provider: provider)
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }

        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: stableSourceID)
        let storedCheckpoint = try await ledger.checkpoint(for: fingerprint)
        let metadata = FileMetadata(size: source.size, modificationTime: source.modificationTime)
        var checkpoint = storedCheckpoint
            ?? emptyCheckpoint(fingerprint: fingerprint, provider: provider, metadata: metadata)
        if let reason = try await preflightAttention(for: checkpoint, in: source, size: metadata.size) {
            return attention(reason, offset: checkpoint.byteOffset)
        }

        let scanNow = now()
        var adapter = ScannerAdapter(
            provider: provider,
            stableSourceID: stableSourceID,
            currentModel: checkpoint.adapterState["current_model"]
        )
        var deduplicator = UsageDeduplicator(
            lastUsageIdentity: checkpoint.lastUsageIdentityHash,
            cumulativeMetrics: checkpoint.cumulativeMetrics
        )
        var usageCount = 0
        var skippedCount = 0
        var reachedEndOfFile = false

        while !reachedEndOfFile {
            try Task.checkCancellation()
            let result = try reader.batch(
                from: source,
                startingAt: checkpoint.byteOffset,
                maxLines: Self.maximumBatchLines
            )
            reachedEndOfFile = result.reachedEndOfFile
            guard !result.lines.isEmpty else {
                if result.oversizedRecordOffset != nil {
                    return ScanOutcome(
                        committedUsageRecords: usageCount,
                        skippedRecords: skippedCount,
                        finalOffset: checkpoint.byteOffset,
                        attention: .oversizedRecord
                    )
                }
                break
            }

            var usageBatch: [NormalizedUsage] = []
            var agentActivityBatch: [AgentActivityObservation] = []
            var skippedBatch: [SkippedRecord] = []
            usageBatch.reserveCapacity(result.lines.count)
            skippedBatch.reserveCapacity(result.lines.count)

            for line in result.lines {
                try Task.checkCancellation()
                let lineHash = try await hash(line.data)
                let adapterResult: AdapterResult = line.data.isEmpty
                    ? .ignored
                    : adapter.consume(line: line.data, now: scanNow)
                let contribution = try await contribution(
                    of: adapterResult,
                    deduplicator: &deduplicator,
                    sourceFingerprint: fingerprint
                )
                if let usage = contribution.usage {
                    usageBatch.append(usage)
                }
                if let observation = contribution.agentActivity {
                    agentActivityBatch.append(observation)
                }
                switch adapterResult {
                case let .skipped(diagnostic):
                    skippedBatch.append(SkippedRecord(
                        sourceFingerprint: fingerprint,
                        byteOffset: line.startOffset,
                        recordHash: lineHash,
                        parserVersion: adapter.parserVersion,
                        reason: diagnostic.kind.rawValue
                    ))
                case .usage, .activity, .ignored:
                    break
                }

                checkpoint.byteOffset = line.endOffset
                checkpoint.lastCommittedLineHash = lineHash
            }

            checkpoint.lastUsageIdentityHash = deduplicator.lastUsageIdentity
            checkpoint.cumulativeMetrics = deduplicator.cumulativeMetrics
            checkpoint.parserVersion = adapter.parserVersion
            checkpoint.fileSize = metadata.size
            checkpoint.modificationTime = metadata.modificationTime
            checkpoint.adapterState = try await storageSafeAdapterState(adapter.checkpointState)
            try await ledger.commit(
                usageBatch,
                agentActivity: agentActivityBatch,
                skipped: skippedBatch,
                checkpoint: checkpoint
            )
            try Task.checkCancellation()
            usageCount += usageBatch.count
            skippedCount += skippedBatch.count
            if result.oversizedRecordOffset != nil {
                return ScanOutcome(
                    committedUsageRecords: usageCount,
                    skippedRecords: skippedCount,
                    finalOffset: checkpoint.byteOffset,
                    attention: .oversizedRecord
                )
            }
        }

        return ScanOutcome(
            committedUsageRecords: usageCount,
            skippedRecords: skippedCount,
            finalOffset: checkpoint.byteOffset,
            attention: nil
        )
    }

    public func backfillActivityHistory(
        file: URL,
        provider: Provider
    ) async throws -> ScanOutcome {
        let source: RetainedSourceFile
        do {
            source = try RetainedSourceFile(url: file)
        } catch RetainedSourceFileError.unsafeSource {
            return attention(.unsafeSource, offset: 0)
        }
        try sourceOperation(.didOpenSource)
        try Task.checkCancellation()
        let stableSourceID: String
        do {
            stableSourceID = try sourceProbe.stableID(in: source, provider: provider)
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }

        let scanNow = now()
        var adapter = ScannerAdapter(
            provider: provider,
            stableSourceID: stableSourceID,
            currentModel: nil
        )
        var deduplicator = UsageDeduplicator()
        var offset: Int64 = 0
        var activityCount = 0
        var skippedCount = 0
        var reachedEndOfFile = false

        while !reachedEndOfFile {
            try Task.checkCancellation()
            let result = try reader.batch(
                from: source,
                startingAt: offset,
                maxLines: Self.maximumBatchLines
            )
            reachedEndOfFile = result.reachedEndOfFile
            guard !result.lines.isEmpty else {
                if result.oversizedRecordOffset != nil {
                    return ScanOutcome(
                        committedUsageRecords: activityCount,
                        skippedRecords: skippedCount,
                        finalOffset: offset,
                        attention: .oversizedRecord
                    )
                }
                break
            }

            var observations: [ActivityObservation] = []
            observations.reserveCapacity(result.lines.count)
            for line in result.lines {
                try Task.checkCancellation()
                let adapterResult: AdapterResult = line.data.isEmpty
                    ? .ignored
                    : adapter.consume(line: line.data, now: scanNow)
                switch adapterResult {
                case let .usage(parsed):
                    if deduplicator.admit(
                        identity: parsed.usage.stableUsageID,
                        cumulativeMetrics: parsed.cumulativeMetrics
                    ), parsed.usage.metrics.contains(where: { metric, quantity in
                        metric.aggregation == .additive && quantity > 0
                    }) {
                        observations.append(ActivityObservation(
                            timestamp: parsed.usage.timestamp,
                            provider: parsed.usage.provider
                        ))
                    }
                case .skipped:
                    skippedCount += 1
                case .activity, .ignored:
                    break
                }
                offset = line.endOffset
            }

            try await ledger.backfillActivitySlices(observations)
            try Task.checkCancellation()
            activityCount += observations.count
            if result.oversizedRecordOffset != nil {
                return ScanOutcome(
                    committedUsageRecords: activityCount,
                    skippedRecords: skippedCount,
                    finalOffset: offset,
                    attention: .oversizedRecord
                )
            }
        }

        return ScanOutcome(
            committedUsageRecords: activityCount,
            skippedRecords: skippedCount,
            finalOffset: offset,
            attention: nil
        )
    }

    /// Counts agent activity in the part of a source that was imported before activity counting existed.
    ///
    /// The prefix is re-read from its first byte with a fresh adapter and deduplicator, which reproduces the
    /// original import, and is committed in one compare-and-swap. A crash, cancellation, or repeat therefore
    /// never counts it twice, and a source whose bytes changed is left for attention instead of guessed at.
    public func backfillAgentActivity(
        file: URL,
        provider: Provider
    ) async throws -> ScanOutcome {
        let source: RetainedSourceFile
        do {
            source = try RetainedSourceFile(url: file)
        } catch RetainedSourceFileError.unsafeSource {
            return attention(.unsafeSource, offset: 0)
        }
        try sourceOperation(.didOpenSource)
        try Task.checkCancellation()
        let stableSourceID: String
        do {
            stableSourceID = try sourceProbe.stableID(in: source, provider: provider)
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }

        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: stableSourceID)
        guard let countedFrom = try await ledger.agentActivityBackfillOffset(for: fingerprint),
              countedFrom > 0,
              let checkpoint = try await ledger.checkpoint(for: fingerprint) else {
            return ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0)
        }
        if let reason = try await preflightAttention(for: checkpoint, in: source, size: source.size) {
            return attention(reason, offset: countedFrom)
        }
        guard countedFrom <= checkpoint.byteOffset else {
            return attention(.replaced, offset: countedFrom)
        }

        let scanNow = now()
        var adapter = ScannerAdapter(provider: provider, stableSourceID: stableSourceID, currentModel: nil)
        var deduplicator = UsageDeduplicator()
        var aggregator = AgentActivityAggregator()
        var requestCount = 0
        var offset: Int64 = 0
        while offset < countedFrom {
            try Task.checkCancellation()
            let result = try reader.batch(
                from: source,
                startingAt: offset,
                maxLines: Self.maximumBatchLines
            )
            for line in result.lines where offset < countedFrom {
                try Task.checkCancellation()
                guard line.endOffset <= countedFrom else {
                    return attention(.replaced, offset: offset)
                }
                let adapterResult: AdapterResult = line.data.isEmpty
                    ? .ignored
                    : adapter.consume(line: line.data, now: scanNow)
                let contribution = try await contribution(
                    of: adapterResult,
                    deduplicator: &deduplicator,
                    sourceFingerprint: fingerprint
                )
                if let usage = contribution.usage {
                    try aggregator.add(usage)
                    requestCount += 1
                }
                if let observation = contribution.agentActivity {
                    try aggregator.add(observation)
                }
                offset = line.endOffset
            }
            guard offset < countedFrom else { break }
            if result.oversizedRecordOffset != nil {
                return attention(.oversizedRecord, offset: offset)
            }
            if result.lines.isEmpty || result.reachedEndOfFile {
                return attention(.replaced, offset: offset)
            }
        }

        try await ledger.commitAgentActivityBackfill(
            aggregator.rows,
            fingerprint: fingerprint,
            expectedOffset: countedFrom
        )
        return ScanOutcome(committedUsageRecords: requestCount, skippedRecords: 0, finalOffset: countedFrom)
    }

    private func emptyCheckpoint(
        fingerprint: String,
        provider: Provider,
        metadata: FileMetadata
    ) -> SourceCheckpoint {
        SourceCheckpoint(
            fingerprint: fingerprint,
            provider: provider,
            parserVersion: ScannerAdapter.parserVersion(for: provider),
            byteOffset: 0,
            fileSize: metadata.size,
            modificationTime: metadata.modificationTime,
            lastUsageIdentityHash: nil,
            cumulativeMetrics: [:]
        )
    }

    /// Confirms the source still contains the bytes a checkpoint was taken from before reading past it.
    private func preflightAttention(
        for checkpoint: SourceCheckpoint,
        in source: RetainedSourceFile,
        size: Int64
    ) async throws -> ScanOutcome.Attention? {
        guard size >= checkpoint.byteOffset else { return .truncated }
        guard checkpoint.byteOffset > 0 else { return nil }
        guard let previousLine = try reader.lineEnding(at: checkpoint.byteOffset, in: source),
              let expectedHash = checkpoint.lastCommittedLineHash else {
            return .replaced
        }
        return try await hash(previousLine) == expectedHash ? nil : .replaced
    }

    private func attention(_ reason: ScanOutcome.Attention, offset: Int64) -> ScanOutcome {
        ScanOutcome(
            committedUsageRecords: 0,
            skippedRecords: 0,
            finalOffset: offset,
            attention: reason
        )
    }

    private func hash(_ data: Data) async throws -> String {
        try await ledger.recordIdentityHash(data.base64EncodedString())
    }

    private func storageSafeUsage(
        _ usage: NormalizedUsage,
        sourceFingerprint: String,
        usageIdentityHash: String?
    ) async throws -> NormalizedUsage {
        let modelID = try await storageSafeModelID(usage.observedModelID)
        return try NormalizedUsage(
            provider: usage.provider,
            observedModelID: modelID,
            timestamp: usage.timestamp,
            metrics: usage.metrics,
            stableSourceID: sourceFingerprint,
            stableUsageID: usageIdentityHash
        )
    }

    /// What one adapter result adds to storage once repeated usage is dropped and identifiers are made safe.
    private func contribution(
        of result: AdapterResult,
        deduplicator: inout UsageDeduplicator,
        sourceFingerprint: String
    ) async throws -> LineContribution {
        switch result {
        case let .usage(parsed):
            let usageIdentityHash: String?
            if let stableUsageID = parsed.usage.stableUsageID {
                usageIdentityHash = try await ledger.recordIdentityHash(stableUsageID)
            } else {
                usageIdentityHash = nil
            }
            var contribution = LineContribution()
            if deduplicator.admit(identity: usageIdentityHash, cumulativeMetrics: parsed.cumulativeMetrics) {
                contribution.usage = try await storageSafeUsage(
                    parsed.usage,
                    sourceFingerprint: sourceFingerprint,
                    usageIdentityHash: usageIdentityHash
                )
            }
            if !parsed.activity.isZero {
                contribution.agentActivity = try await storageSafeAgentActivity(AgentActivityObservation(
                    provider: parsed.usage.provider,
                    observedModelID: parsed.usage.observedModelID,
                    timestamp: parsed.usage.timestamp,
                    delta: parsed.activity
                ))
            }
            return contribution
        case let .activity(observation):
            guard !observation.delta.isZero else { return LineContribution() }
            return LineContribution(agentActivity: try await storageSafeAgentActivity(observation))
        case .ignored, .skipped:
            return LineContribution()
        }
    }

    private func storageSafeAgentActivity(
        _ observation: AgentActivityObservation
    ) async throws -> AgentActivityObservation {
        AgentActivityObservation(
            provider: observation.provider,
            observedModelID: try await storageSafeModelID(observation.observedModelID),
            timestamp: observation.timestamp,
            delta: observation.delta
        )
    }

    private func storageSafeAdapterState(_ state: [String: String]) async throws -> [String: String] {
        guard let currentModel = state["current_model"] else { return [:] }
        return ["current_model": try await storageSafeModelID(currentModel)]
    }

    private func storageSafeModelID(_ rawModelID: String) async throws -> String {
        guard !ModelIdentifierPolicy.isContentSafe(rawModelID) else { return rawModelID }
        return "unknown-\(try await ledger.recordIdentityHash(rawModelID))"
    }

}

private struct FileMetadata {
    let size: Int64
    let modificationTime: Date?
}

private struct LineContribution {
    var usage: NormalizedUsage?
    var agentActivity: AgentActivityObservation?
}

/// Drops a usage record that repeats the previous one: Claude Code writes one line per content block with the
/// same message usage, and Codex can repeat an unchanged cumulative snapshot.
struct UsageDeduplicator {
    private(set) var lastUsageIdentity: String?
    private(set) var cumulativeMetrics: [UsageMetric: Int64]

    init(lastUsageIdentity: String? = nil, cumulativeMetrics: [UsageMetric: Int64] = [:]) {
        self.lastUsageIdentity = lastUsageIdentity
        self.cumulativeMetrics = cumulativeMetrics
    }

    /// Returns whether the record is new, and remembers it either way.
    mutating func admit(identity: String?, cumulativeMetrics snapshot: [UsageMetric: Int64]) -> Bool {
        let repeatsSnapshot = !snapshot.isEmpty && snapshot == cumulativeMetrics
        let repeatsIdentity = identity != nil && identity == lastUsageIdentity
        if !snapshot.isEmpty {
            cumulativeMetrics = snapshot
        }
        if let identity {
            lastUsageIdentity = identity
        }
        return !repeatsSnapshot && !repeatsIdentity
    }
}

private enum ScannerAdapter {
    case claude(ClaudeCodeAdapter)
    case codex(CodexAdapter)

    init(provider: Provider, stableSourceID: String, currentModel: String?) {
        switch provider {
        case .claudeCode:
            self = .claude(ClaudeCodeAdapter())
        case .codex:
            self = .codex(CodexAdapter(stableSourceID: stableSourceID, currentModel: currentModel))
        }
    }

    var parserVersion: Int {
        switch self {
        case .claude: ClaudeCodeAdapter.parserVersion
        case .codex: CodexAdapter.parserVersion
        }
    }

    var checkpointState: [String: String] {
        switch self {
        case let .claude(adapter): adapter.checkpointState
        case let .codex(adapter): adapter.checkpointState
        }
    }

    /// Parses one line, skipping records whose timestamp falls outside `UsageTimestampPolicy` at `now`. The
    /// adapter still consumes the line, so cumulative and model state stay in step with the log.
    mutating func consume(line: Data, now: Date) -> AdapterResult {
        let result: AdapterResult
        switch self {
        case var .claude(adapter):
            result = adapter.consume(line: line)
            self = .claude(adapter)
        case var .codex(adapter):
            result = adapter.consume(line: line)
            self = .codex(adapter)
        }
        let timestamp: Date? = switch result {
        case let .usage(parsed): parsed.usage.timestamp
        case let .activity(observation): observation.timestamp
        case .ignored, .skipped: nil
        }
        guard let timestamp, !UsageTimestampPolicy.accepts(timestamp, now: now) else { return result }
        return .skipped(AdapterDiagnostic(
            kind: .timestampOutOfRange,
            message: "record timestamp is outside the accepted range"
        ))
    }

    static func parserVersion(for provider: Provider) -> Int {
        switch provider {
        case .claudeCode: ClaudeCodeAdapter.parserVersion
        case .codex: CodexAdapter.parserVersion
        }
    }
}
