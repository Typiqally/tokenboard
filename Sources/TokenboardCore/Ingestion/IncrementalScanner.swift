import Foundation
import os

enum SourceScanFileOperation: Equatable {
    case didOpenSource
}

public actor IncrementalScanner {
    private static let maximumBatchLines = 500

    private static let logger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "project-detail")

    let ledger: any LedgerStore
    private let reader: JSONLReader
    private let sourceProbe: SourceProbe
    private let sourceOperation: @Sendable (SourceScanFileOperation) throws -> Void
    /// Bounds accepted record timestamps; see `UsageTimestampPolicy`.
    let now: @Sendable () -> Date
    /// Where opt-in project detail goes; `nil` means it can never be collected.
    /// When each response store was last read in full by this process.
    var lastFullReads: [URL: Date] = [:]
    let projectDetail: (any ProjectDetailStore)?
    var projectDetailEnabled = false
    /// Bumped on every toggle so a replay started under an earlier setting stops at its next step.
    var projectDetailGeneration: UInt64 = 0
    private var projectDetailReplaysInFlight = 0
    private var projectDetailDrainWaiters: [CheckedContinuation<Void, Never>] = []
    /// Whether billed responses are recorded so a copy in another log counts once. Only tests turn it off, to
    /// import the way releases before it did.
    let recordsBilledResponses: Bool
    /// Where the working directories of newly imported lines go, to find the git repositories agents worked in;
    /// `nil` means repositories are never discovered.
    let repositoryDiscovery: (any RepositoryDiscovering)?

    public init(
        ledger: any LedgerStore,
        reader: JSONLReader = JSONLReader(),
        sourceProbe: SourceProbe = SourceProbe(),
        now: @escaping @Sendable () -> Date = { Date() },
        projectDetail: (any ProjectDetailStore)? = nil,
        repositoryDiscovery: (any RepositoryDiscovering)? = nil
    ) {
        self.init(
            ledger: ledger,
            reader: reader,
            sourceProbe: sourceProbe,
            now: now,
            projectDetail: projectDetail,
            recordsBilledResponses: true,
            repositoryDiscovery: repositoryDiscovery
        )
    }

    init(
        ledger: any LedgerStore,
        reader: JSONLReader = JSONLReader(),
        sourceProbe: SourceProbe = SourceProbe(),
        now: @escaping @Sendable () -> Date = { Date() },
        projectDetail: (any ProjectDetailStore)? = nil,
        recordsBilledResponses: Bool,
        repositoryDiscovery: (any RepositoryDiscovering)? = nil
    ) {
        self.ledger = ledger
        self.reader = reader
        self.sourceProbe = sourceProbe
        self.now = now
        self.projectDetail = projectDetail
        self.recordsBilledResponses = recordsBilledResponses
        self.repositoryDiscovery = repositoryDiscovery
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
        projectDetail = nil
        recordsBilledResponses = true
        repositoryDiscovery = nil
    }

    /// Turns opt-in project detail on or off. Turning it off returns only after every replay in flight has
    /// stopped, so the caller can delete detail without a late batch writing it back.
    public func setProjectDetailCollectionEnabled(_ enabled: Bool) async {
        projectDetailEnabled = enabled
        projectDetailGeneration &+= 1
        guard !enabled, projectDetailReplaysInFlight > 0 else { return }
        await withCheckedContinuation { projectDetailDrainWaiters.append($0) }
    }

    /// Imports new usage, then, when project detail is on, replays the part of the source that usage import has
    /// accepted into project detail. Detail never changes a usage total; a failed replay is retried on the next
    /// scan of the source.
    public func scan(file: URL, provider: Provider) async throws -> ScanOutcome {
        let outcome = try await scanUsage(file: file, provider: provider)
        guard projectDetailEnabled, outcome.attention == nil, let projectDetail else { return outcome }
        projectDetailReplaysInFlight += 1
        defer {
            projectDetailReplaysInFlight -= 1
            if projectDetailReplaysInFlight == 0 {
                let waiters = projectDetailDrainWaiters
                projectDetailDrainWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
        do {
            try await replayProjectDetail(file: file, provider: provider, store: projectDetail)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Project detail replay paused: \(String(describing: type(of: error)), privacy: .public)")
        }
        return outcome
    }

    private func scanUsage(file: URL, provider: Provider) async throws -> ScanOutcome {
        if let store = provider.responseStore { return try await scan(store, file: file, provider: provider) }
        let source: RetainedSourceFile
        do {
            source = try RetainedSourceFile(url: file)
        } catch RetainedSourceFileError.unsafeSource {
            return attention(.unsafeSource, offset: 0)
        }
        try sourceOperation(.didOpenSource)
        try Task.checkCancellation()
        let identity: SourceIdentity
        do {
            identity = try sourceProbe.identity(in: source, provider: provider)
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }
        let stableSourceID = identity.stableID

        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: stableSourceID)
        var storedCheckpoint = try await ledger.checkpoint(for: fingerprint)
        if storedCheckpoint == nil, let legacyStableID = identity.legacyStableID {
            storedCheckpoint = try await adoptLegacyCheckpoint(
                legacyStableID: legacyStableID,
                fingerprint: fingerprint,
                provider: provider,
                source: source
            )
        }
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
            state: checkpoint.adapterState,
            cumulativeMetrics: checkpoint.cumulativeMetrics,
            startedByAgent: identity.startedByAgent
        )
        var deduplicator = UsageDeduplicator(
            lastUsageIdentity: checkpoint.lastUsageIdentityHash,
            cumulativeMetrics: checkpoint.cumulativeMetrics
        )
        guard let responseSource = BilledResponseSource(fingerprint: fingerprint) else {
            throw LedgerValidationError.invalidCheckpointFingerprint
        }
        var followsCopiedResponse = checkpoint.adapterState[AdapterStateKey.followsCopiedResponse.rawValue]
            == AdapterStateKey.flagValue
        var usageCount = 0
        var skippedCount = 0
        var reachedEndOfFile = false
        var workingDirectories = WorkingDirectoryTracker()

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

            var contributions: [(lineOffset: Int64, contribution: LineContribution)] = []
            var skippedBatch: [SkippedRecord] = []
            contributions.reserveCapacity(result.lines.count)
            skippedBatch.reserveCapacity(result.lines.count)

            var candidates = Set<RepositoryCandidate>()
            for line in result.lines {
                try Task.checkCancellation()
                if repositoryDiscovery != nil,
                   let candidate = workingDirectories.candidate(onLine: line.data, provider: provider) {
                    candidates.insert(candidate)
                }
                let lineHash = try await hash(line.data)
                let adapterResult: AdapterResult = line.data.isEmpty
                    ? .ignored
                    : adapter.consume(line: line.data, now: scanNow)
                contributions += try await lineContributions(
                    of: adapterResult,
                    deduplicator: &deduplicator,
                    sourceFingerprint: fingerprint,
                    identifyingResponses: recordsBilledResponses
                ).map { (line.startOffset, $0) }
                switch adapterResult {
                case let .skipped(diagnostic):
                    skippedBatch.append(SkippedRecord(
                        sourceFingerprint: fingerprint,
                        byteOffset: line.startOffset,
                        recordHash: lineHash,
                        parserVersion: adapter.parserVersion,
                        reason: diagnostic.kind.rawValue
                    ))
                case .usage, .usagePerModel, .activity, .ignored:
                    break
                }

                checkpoint.byteOffset = line.endOffset
                checkpoint.lastCommittedLineHash = lineHash
            }

            let counted = try await countedOnce(
                contributions,
                source: responseSource,
                followsCopiedResponse: &followsCopiedResponse
            )
            let usageBatch = counted.usage
            checkpoint.lastUsageIdentityHash = deduplicator.lastUsageIdentity
            checkpoint.cumulativeMetrics = deduplicator.cumulativeMetrics
            checkpoint.parserVersion = adapter.parserVersion
            checkpoint.fileSize = metadata.size
            checkpoint.modificationTime = metadata.modificationTime
            checkpoint.adapterState = try await storageSafeAdapterState(adapter.checkpointState)
            if followsCopiedResponse {
                checkpoint.adapterState[AdapterStateKey.followsCopiedResponse.rawValue] = AdapterStateKey.flagValue
            }
            try await ledger.commit(
                usageBatch,
                agentActivity: counted.agentActivity,
                billedResponses: counted.claims,
                skipped: skippedBatch,
                checkpoint: checkpoint
            )
            if let repositoryDiscovery, !candidates.isEmpty {
                await repositoryDiscovery.note(candidates, seenAt: min(source.modificationTime, scanNow))
            }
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

    /// What newly scanned lines add once responses already counted are known, and the responses they count
    /// first. A line whose response this source already counted on that same line was committed before, so it
    /// adds nothing again.
    private func countedOnce(
        _ contributions: [(lineOffset: Int64, contribution: LineContribution)],
        source: BilledResponseSource,
        followsCopiedResponse: inout Bool
    ) async throws -> (usage: [NormalizedUsage], agentActivity: [AgentActivityObservation], claims: [BilledResponseClaim]) {
        var usage: [NormalizedUsage] = []
        var agentActivity: [AgentActivityObservation] = []
        var claims: [BilledResponseClaim] = []
        let owners = try await owners(of: contributions.compactMap(\.contribution.responseID))
        var filter = BilledResponseFilter(source: source, followsCopy: followsCopiedResponse, owners: owners)
        for (lineOffset, contribution) in contributions {
            var countsUsage = true
            var countsActivity = true
            if let id = contribution.responseID {
                switch filter.classify(id, lineOffset: lineOffset, usageAdmitted: contribution.usage != nil) {
                case .first:
                    if let admitted = contribution.usage {
                        claims.append(BilledResponseClaim(
                            id: id,
                            owner: BilledResponseOwner(source: source, lineOffset: lineOffset),
                            respondedAt: admitted.timestamp
                        ))
                    }
                case .ownRepeat:
                    countsUsage = false
                    countsActivity = contribution.repeatAddsActivity
                case .ownLine, .copy:
                    countsUsage = false
                    countsActivity = false
                }
            } else if !contribution.isResponse {
                countsActivity = !filter.followsCopy
            }
            if countsUsage, let admitted = contribution.usage { usage.append(admitted) }
            if countsActivity, let observation = contribution.agentActivity { agentActivity.append(observation) }
        }
        followsCopiedResponse = filter.followsCopy
        return (usage, agentActivity, claims)
    }

    /// Who counted these responses; a batch without any (every Codex batch) skips the ledger round trip.
    private func owners(of ids: [BilledResponseID]) async throws -> [BilledResponseID: BilledResponseOwner] {
        guard !ids.isEmpty else { return [:] }
        return try await ledger.billedResponseOwners(Set(ids))
    }

    /// Corrects the part of a source imported before billed responses were recorded, once: responses another
    /// source already counted, or this source counted on an earlier line, were counted again by that import and
    /// are subtracted; the responses it counted first are recorded so later copies count nothing.
    ///
    /// The prefix is re-read from its first byte with a fresh adapter and deduplicator, which reproduces the old
    /// import exactly, and the correction is committed in one compare-and-swap on the source's marker, so a crash,
    /// cancellation or repeat never subtracts twice. It waits for the agent-activity backfill, whose counters
    /// would otherwise not be there to subtract yet, and leaves a source whose bytes changed for attention.
    public func correctBilledResponses(
        file: URL,
        provider: Provider
    ) async throws -> ScanOutcome {
        let nothing = ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0)
        // A store's responses were recorded from the start.
        guard recordsBilledResponses, provider.responseStore == nil else { return nothing }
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
            stableSourceID = try sourceProbe.identity(in: source, provider: provider).stableID
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }

        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: stableSourceID)
        guard let prefixEnd = try await ledger.billedResponsesRecordedFrom(for: fingerprint), prefixEnd > 0,
              let checkpoint = try await ledger.checkpoint(for: fingerprint),
              try await ledger.agentActivityBackfillPrefix(for: fingerprint)?.isCounted == true,
              let responseSource = BilledResponseSource(fingerprint: fingerprint) else {
            return nothing
        }
        if let reason = try await preflightAttention(for: checkpoint, in: source, size: source.size) {
            return attention(reason, offset: prefixEnd)
        }
        guard prefixEnd <= checkpoint.byteOffset else {
            return attention(.replaced, offset: prefixEnd)
        }

        let scanNow = now()
        var adapter = ScannerAdapter(provider: provider, stableSourceID: stableSourceID, state: [:])
        var deduplicator = UsageDeduplicator()
        var contributions: [(lineOffset: Int64, contribution: LineContribution)] = []
        var offset: Int64 = 0
        while offset < prefixEnd {
            try Task.checkCancellation()
            let result = try reader.batch(from: source, startingAt: offset, maxLines: Self.maximumBatchLines)
            for line in result.lines where offset < prefixEnd {
                try Task.checkCancellation()
                guard line.endOffset <= prefixEnd else { return attention(.replaced, offset: offset) }
                let adapterResult: AdapterResult = line.data.isEmpty
                    ? .ignored
                    : adapter.consume(line: line.data, now: scanNow)
                contributions += try await lineContributions(
                    of: adapterResult,
                    deduplicator: &deduplicator,
                    sourceFingerprint: fingerprint,
                    identifyingResponses: true
                ).map { (line.startOffset, $0) }
                offset = line.endOffset
            }
            guard offset < prefixEnd else { break }
            if result.oversizedRecordOffset != nil {
                return attention(.oversizedRecord, offset: offset)
            }
            if result.lines.isEmpty || result.reachedEndOfFile {
                return attention(.replaced, offset: offset)
            }
        }

        // The old import counted every admitted usage record and all activity; keep what counts once.
        let owners = try await owners(of: contributions.compactMap(\.contribution.responseID))
        var filter = BilledResponseFilter(source: responseSource, followsCopy: false, owners: owners)
        var correction = BilledResponseCorrection()
        for (lineOffset, contribution) in contributions {
            var extraUsage = false
            var extraActivity = false
            if let id = contribution.responseID {
                switch filter.classify(id, lineOffset: lineOffset, usageAdmitted: contribution.usage != nil) {
                case .first:
                    if let admitted = contribution.usage {
                        correction.claims.append(BilledResponseClaim(
                            id: id,
                            owner: BilledResponseOwner(source: responseSource, lineOffset: lineOffset),
                            respondedAt: admitted.timestamp
                        ))
                    }
                case .ownLine:
                    break
                case .ownRepeat:
                    extraUsage = true
                case .copy:
                    extraUsage = true
                    extraActivity = true
                }
            } else if !contribution.isResponse {
                extraActivity = filter.followsCopy
            }
            if extraUsage, let usage = contribution.usage { correction.extraUsage.append(usage) }
            if extraActivity, let observation = contribution.agentActivity {
                correction.extraActivity.append(observation)
            }
        }
        try await ledger.commitBilledResponseCorrection(
            correction,
            fingerprint: fingerprint,
            expectedPrefixEnd: prefixEnd
        )
        return ScanOutcome(
            committedUsageRecords: correction.extraUsage.count,
            skippedRecords: 0,
            finalOffset: prefixEnd
        )
    }

    public func backfillActivityHistory(
        file: URL,
        provider: Provider
    ) async throws -> ScanOutcome {
        guard provider.responseStore == nil else {
            return ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0)
        }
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
            stableSourceID = try sourceProbe.identity(in: source, provider: provider).stableID
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }

        let scanNow = now()
        var adapter = ScannerAdapter(provider: provider, stableSourceID: stableSourceID, state: [:])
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
                for parsed in adapterResult.usageRecords where deduplicator.admit(
                    identity: parsed.usage.stableUsageID,
                    cumulativeMetrics: parsed.cumulativeMetrics
                ) && parsed.usage.tokenTotal > 0 {
                    observations.append(ActivityObservation(
                        timestamp: parsed.usage.timestamp,
                        provider: parsed.usage.provider
                    ))
                }
                if case .skipped = adapterResult { skippedCount += 1 }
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
    /// Usage-derived counters are added only below the prefix's `usageEnd` and adapter counters only below its
    /// `adapterEnd`, so a counter family that was already counted when the other started is not added again.
    public func backfillAgentActivity(
        file: URL,
        provider: Provider
    ) async throws -> ScanOutcome {
        guard provider.responseStore == nil else {
            return ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0)
        }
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
            stableSourceID = try sourceProbe.identity(in: source, provider: provider).stableID
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }

        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: stableSourceID)
        guard let prefix = try await ledger.agentActivityBackfillPrefix(for: fingerprint),
              !prefix.isCounted,
              let checkpoint = try await ledger.checkpoint(for: fingerprint) else {
            return ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0)
        }
        let countedFrom = prefix.end
        if let reason = try await preflightAttention(for: checkpoint, in: source, size: source.size) {
            return attention(reason, offset: countedFrom)
        }
        guard countedFrom <= checkpoint.byteOffset else {
            return attention(.replaced, offset: countedFrom)
        }

        let scanNow = now()
        var adapter = ScannerAdapter(provider: provider, stableSourceID: stableSourceID, state: [:])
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
                // Each boundary must fall between lines, or the prefix no longer describes these bytes.
                for boundary in [prefix.usageEnd, prefix.adapterEnd]
                where line.startOffset < boundary && line.endOffset > boundary {
                    return attention(.replaced, offset: offset)
                }
                let adapterResult: AdapterResult = line.data.isEmpty
                    ? .ignored
                    : adapter.consume(line: line.data, now: scanNow)
                for contribution in try await lineContributions(
                    of: adapterResult,
                    deduplicator: &deduplicator,
                    sourceFingerprint: fingerprint,
                    identifyingResponses: false
                ) {
                    if let usage = contribution.usage, line.endOffset <= prefix.usageEnd {
                        try aggregator.add(usage)
                        requestCount += 1
                    }
                    if let observation = contribution.agentActivity, line.endOffset <= prefix.adapterEnd {
                        try aggregator.add(observation)
                    }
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
            expected: prefix
        )
        return ScanOutcome(committedUsageRecords: requestCount, skippedRecords: 0, finalOffset: countedFrom)
    }

    /// Whether a replay started at `generation` may still write: detail is on and was not turned off since.
    func isCurrentProjectDetail(_ generation: UInt64) -> Bool {
        projectDetailEnabled && projectDetailGeneration == generation
    }

    /// Replays the prefix that usage import already accepted, from the source's own detail checkpoint, and
    /// attributes each deduplicated usage record to the project in effect on its line.
    ///
    /// It reproduces the usage import exactly (same adapter, deduplicator, and timestamp policy, from the same
    /// starting state), never reads past the usage checkpoint, and commits each batch with a compare-and-swap on
    /// its own checkpoint, so it is resumable and a repeat or crash never counts a line twice.
    private func replayProjectDetail(file: URL, provider: Provider, store: any ProjectDetailStore) async throws {
        let generation = projectDetailGeneration
        func isCurrent() -> Bool { isCurrentProjectDetail(generation) }
        if let responses = provider.responseStore {
            return try await replayProjectDetail(of: responses, file: file, provider: provider, store: store, generation: generation)
        }

        let source = try RetainedSourceFile(url: file)
        let identity = try sourceProbe.identity(in: source, provider: provider)
        let stableSourceID = identity.stableID
        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: stableSourceID)
        guard let base = try await ledger.checkpoint(for: fingerprint),
              try await preflightAttention(for: base, in: source, size: source.size) == nil else { return }
        var checkpoint = try await store.projectDetailCheckpoint(for: fingerprint)
        guard checkpoint.offset < base.byteOffset else { return }
        if checkpoint.offset > 0 {
            // The detail checkpoint must still point at the bytes it was taken from.
            guard let line = try reader.lineEnding(at: checkpoint.offset, in: source),
                  try await hash(line) == checkpoint.lineHash else { return }
        }

        let scanNow = now()
        // Project detail replays usage only, which needs no more adapter state than the model.
        var adapter = ScannerAdapter(
            provider: provider,
            stableSourceID: stableSourceID,
            state: checkpoint.currentModel.map { [AdapterStateKey.currentModel.rawValue: $0] } ?? [:],
            cumulativeMetrics: checkpoint.cumulative,
            startedByAgent: identity.startedByAgent
        )
        var deduplicator = UsageDeduplicator(
            lastUsageIdentity: checkpoint.usageHash,
            cumulativeMetrics: checkpoint.cumulative
        )
        var projects = ProjectResolver(ledger: ledger)
        // Lines imported before responses were recorded keep the old rule until their correction, which rebuilds
        // this detail if it changes anything; later lines count the line that counted the response.
        var recordedFrom = Int64.max
        if recordsBilledResponses {
            recordedFrom = try await ledger.billedResponsesRecordedFrom(for: fingerprint) ?? 0
        }
        guard let responseSource = BilledResponseSource(fingerprint: fingerprint) else { return }
        while checkpoint.offset < base.byteOffset {
            try Task.checkCancellation()
            guard isCurrent() else { return }
            let expectedOffset = checkpoint.offset
            let batch = try reader.batch(from: source, startingAt: expectedOffset, maxLines: Self.maximumBatchLines)
            var aggregator = ProjectUsageAggregator(sessionID: fingerprint)
            var attributed: [(usage: NormalizedUsage, project: ProjectIdentity, lineOffset: Int64, id: BilledResponseID?)] = []
            for line in batch.lines where line.endOffset <= base.byteOffset {
                try Task.checkCancellation()
                if let project = try await projects.project(onLine: line.data, provider: provider) {
                    checkpoint.project = project
                }
                let parsed: AdapterResult = line.data.isEmpty ? .ignored : adapter.consume(line: line.data, now: scanNow)
                let isRecorded = line.endOffset > recordedFrom
                for contribution in try await lineContributions(
                    of: parsed,
                    deduplicator: &deduplicator,
                    sourceFingerprint: fingerprint,
                    identifyingResponses: isRecorded
                ) {
                    guard let usage = contribution.usage, let project = checkpoint.project else { continue }
                    let id: BilledResponseID? = isRecorded ? contribution.responseID : nil
                    attributed.append((usage: usage, project: project, lineOffset: line.startOffset, id: id))
                }
                checkpoint.offset = line.endOffset
                checkpoint.lineHash = try await hash(line.data)
            }
            let owners = try await owners(of: attributed.compactMap(\.id))
            for entry in attributed {
                if let id = entry.id, let owner = owners[id],
                   owner != BilledResponseOwner(source: responseSource, lineOffset: entry.lineOffset) {
                    continue
                }
                try aggregator.add(entry.usage, project: entry.project)
            }
            guard checkpoint.offset > expectedOffset else { return }
            checkpoint.usageHash = deduplicator.lastUsageIdentity
            checkpoint.cumulative = deduplicator.cumulativeMetrics
            checkpoint.currentModel = try await storageSafeAdapterState(adapter.checkpointState)[
                AdapterStateKey.currentModel.rawValue
            ]
            guard isCurrent() else { return }
            guard try await store.commitProjectDetail(
                aggregator.rows,
                labels: aggregator.projects,
                fingerprint: fingerprint,
                expectedOffset: expectedOffset,
                checkpoint: checkpoint
            ) else { return }
        }
    }

    /// Finds the working directories in the part of a source imported before repositories were discovered (or
    /// while line counting was off), once. Only lines with a working directory are decoded, and a log last written
    /// before the retention window is marked searched without reading it.
    public func discoverRepositories(file: URL, provider: Provider) async throws -> ScanOutcome {
        let nothing = ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0)
        guard let repositoryDiscovery else { return nothing }
        if let store = provider.responseStore {
            return try await discoverRepositories(in: store, file: file, provider: provider, discovery: repositoryDiscovery)
        }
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
            stableSourceID = try sourceProbe.identity(in: source, provider: provider).stableID
        } catch SourceProbeError.missingStableIdentity {
            return attention(.missingStableIdentity, offset: 0)
        }
        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: stableSourceID)
        guard let end = try await repositoryDiscovery.pendingDiscoveryEnd(for: fingerprint),
              let checkpoint = try await ledger.checkpoint(for: fingerprint) else { return nothing }
        if let reason = try await preflightAttention(for: checkpoint, in: source, size: source.size) {
            return attention(reason, offset: 0)
        }
        let seenAt = min(source.modificationTime, now())
        var candidates = Set<RepositoryCandidate>()
        if seenAt >= now().addingTimeInterval(-GitLineService.retention) {
            let readEnd = min(end, checkpoint.byteOffset)
            var tracker = WorkingDirectoryTracker()
            var offset: Int64 = 0
            while offset < readEnd {
                try Task.checkCancellation()
                let result = try reader.batch(from: source, startingAt: offset, maxLines: Self.maximumBatchLines)
                for line in result.lines where line.endOffset <= readEnd {
                    if let candidate = tracker.candidate(onLine: line.data, provider: provider) {
                        candidates.insert(candidate)
                    }
                    offset = line.endOffset
                }
                guard let last = result.lines.last, last.endOffset <= readEnd, !result.reachedEndOfFile else { break }
            }
        }
        do {
            try await repositoryDiscovery.completeDiscovery(for: fingerprint, candidates: candidates, seenAt: seenAt)
        } catch GitLineServiceError.disabled {
            // Turned off mid-pass; turning it off also forgets what was pending.
            return nothing
        }
        return ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: end)
    }

    /// Carries over the checkpoint a source was stored under before it had an identity of its own.
    ///
    /// Earlier versions keyed a Claude Code subagent transcript by its parent's session id, so whichever of the
    /// two files was scanned first owned that checkpoint and the others were refused as replaced. The legacy
    /// checkpoint is re-keyed to this source only when this source's bytes verify against it, which means these
    /// lines were the ones counted under it; the parent then imports from its first byte, as it never was.
    /// Otherwise this source was never counted and starts empty.
    private func adoptLegacyCheckpoint(
        legacyStableID: String,
        fingerprint: String,
        provider: Provider,
        source: RetainedSourceFile
    ) async throws -> SourceCheckpoint? {
        let legacyFingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: legacyStableID)
        guard legacyFingerprint != fingerprint,
              let legacy = try await ledger.checkpoint(for: legacyFingerprint),
              legacy.byteOffset > 0,
              try await preflightAttention(for: legacy, in: source, size: source.size) == nil,
              try await ledger.adoptCheckpoint(from: legacyFingerprint, to: fingerprint, expecting: legacy) else {
            return nil
        }
        Self.logger.info("Moved a subagent transcript's checkpoint off its parent's session key")
        return try await ledger.checkpoint(for: fingerprint)
    }

    func emptyCheckpoint(
        fingerprint: String,
        provider: Provider,
        metadata: FileMetadata
    ) -> SourceCheckpoint {
        SourceCheckpoint(
            fingerprint: fingerprint,
            provider: provider,
            parserVersion: provider.parserVersion,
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

    func attention(_ reason: ScanOutcome.Attention, offset: Int64) -> ScanOutcome {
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
            stableUsageID: usageIdentityHash,
            modelCalls: usage.modelCalls
        )
    }

    /// What one adapter result adds to storage once repeated usage is dropped and identifiers are made safe.
    /// `identifyingResponses` derives the billed-response identity, which costs one more salted hash.
    private func lineContributions(
        of result: AdapterResult,
        deduplicator: inout UsageDeduplicator,
        sourceFingerprint: String,
        identifyingResponses: Bool
    ) async throws -> [LineContribution] {
        var contributions: [LineContribution] = []
        for parsed in result.usageRecords {
            contributions.append(try await contribution(
                of: parsed,
                deduplicator: &deduplicator,
                sourceFingerprint: sourceFingerprint,
                identifyingResponses: identifyingResponses
            ))
        }
        if case let .activity(observation) = result, !observation.delta.isZero {
            contributions.append(LineContribution(agentActivity: try await storageSafeAgentActivity(observation)))
        }
        return contributions.filter { !$0.isEmpty }
    }

    func contribution(
        of parsed: ParsedUsageRecord,
        deduplicator: inout UsageDeduplicator,
        sourceFingerprint: String,
        identifyingResponses: Bool
    ) async throws -> LineContribution {
        let usageIdentityHash: String?
        if let stableUsageID = parsed.usage.stableUsageID {
            usageIdentityHash = try await ledger.recordIdentityHash(stableUsageID)
        } else {
            usageIdentityHash = nil
        }
        var contribution = LineContribution(isResponse: true, repeatAddsActivity: parsed.repeatsAddActivity)
        if identifyingResponses, let responseID = parsed.billedResponseID {
            let digest = try await ledger.recordIdentityHash(
                BilledResponseID.hashInput(provider: parsed.usage.provider, responseID: responseID)
            )
            guard let id = BilledResponseID(digest: digest) else {
                throw LedgerError.corruptData("record identity hash is invalid")
            }
            contribution.responseID = id
        }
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

    /// Keeps only allowlisted state, with the model replaced by the same content-safe alias usage gets.
    private func storageSafeAdapterState(_ state: [String: String]) async throws -> [String: String] {
        var stored: [String: String] = [:]
        for key in AdapterStateKey.allCases {
            guard let value = state[key.rawValue] else { continue }
            let safe = key == .currentModel ? try await storageSafeModelID(value) : value
            if key.accepts(safe) { stored[key.rawValue] = safe }
        }
        return stored
    }

    private func storageSafeModelID(_ rawModelID: String) async throws -> String {
        guard !ModelIdentifierPolicy.isContentSafe(rawModelID) else { return rawModelID }
        return "unknown-\(try await ledger.recordIdentityHash(rawModelID))"
    }

}

/// Tracks the working directory a log line names and turns it into a stored project identity. Claude Code
/// writes `cwd` on every record, Codex on `session_meta` and `turn_context`, Pi on `session`. The hash input is the
/// project path and is kept only in memory, for one replay, so unchanged lines are not rehashed.
private struct ProjectResolver {
    private static let marker = Data("\"cwd\"".utf8)
    let ledger: any LedgerStore
    private var lastPath: String?
    private var lastIdentity: ProjectIdentity?

    init(ledger: any LedgerStore) {
        self.ledger = ledger
    }

    mutating func project(onLine line: Data, provider: Provider) async throws -> ProjectIdentity? {
        guard line.range(of: Self.marker) != nil,
              let directory = ProjectSourceMetadata.workingDirectory(onLine: line, provider: provider) else {
            return nil
        }
        if directory.projectPath == lastPath, let lastIdentity { return lastIdentity }
        let identity = ProjectIdentity(
            id: try await ledger.recordIdentityHash("project:" + directory.projectPath),
            label: directory.label
        )
        lastPath = directory.projectPath
        lastIdentity = identity
        return identity
    }
}

/// Finds the working directory a log line names, for repository discovery. Claude Code and Qwen Code repeat `cwd` on
/// every record, so a line is decoded only when the raw bytes of its `cwd` value differ from the previous line's.
struct WorkingDirectoryTracker {
    private static let marker = Data("\"cwd\"".utf8)
    private var lastRawValue: Data?
    private var lastCandidate: RepositoryCandidate?

    mutating func candidate(onLine line: Data, provider: Provider) -> RepositoryCandidate? {
        guard let marker = line.range(of: Self.marker) else { return nil }
        let raw: Data? = provider == .claudeCode || provider == .qwenCode ? Self.rawStringValue(in: line, after: marker.upperBound) : nil
        if let raw, raw == lastRawValue { return lastCandidate }
        let candidate = ProjectSourceMetadata.workingDirectory(onLine: line, provider: provider)
            .map(RepositoryCandidate.init)
        lastRawValue = raw
        lastCandidate = candidate
        return candidate
    }

    /// The undecoded bytes of the JSON string after `"cwd"` and its colon, or `nil` if none follows.
    static func rawStringValue(in line: Data, after index: Data.Index) -> Data? {
        var position = index
        func skipSpaces() {
            while position < line.endIndex, [0x20, 0x09].contains(line[position]) { position += 1 }
        }
        skipSpaces()
        guard position < line.endIndex, line[position] == 0x3A else { return nil }
        position += 1
        skipSpaces()
        guard position < line.endIndex, line[position] == 0x22 else { return nil }
        let start = position + 1
        position = start
        while position < line.endIndex {
            switch line[position] {
            case 0x5C: position += 2
            case 0x22: return line[start..<position]
            default: position += 1
            }
        }
        return nil
    }
}

private struct ProjectSourceMetadata: Decodable {
    let type: String?
    let cwd: String?
    let payload: Nested?
    let data: Nested?
    let environmentDisclosure: Nested?

    struct Nested: Decodable {
        let cwd: String?
        let context: Context?
    }

    struct Context: Decodable {
        let cwd: String?
    }

    static func workingDirectory(onLine line: Data, provider: Provider) -> ProjectWorkingDirectory? {
        guard let metadata = try? JSONDecoder().decode(Self.self, from: line),
              let raw = metadata.workingDirectory(provider: provider) else { return nil }
        return ProjectWorkingDirectory(raw)
    }

    func workingDirectory(provider: Provider) -> String? {
        switch provider {
        case .claudeCode: cwd
        case .codex: type == "session_meta" || type == "turn_context" ? payload?.cwd : nil
        case .pi, .openClaw: type == "session" ? cwd : nil
        case .qwenCode: cwd
        case .kimiCode: environmentDisclosure?.cwd ?? (type == "config.update" ? cwd : nil)
        case .copilotCLI:
            switch type {
            case "session.start", "session.resume": data?.context?.cwd
            case "session.context_changed": data?.cwd
            default: nil
            }
        // Gemini CLI and Kimi CLI record only a hash of the project path, Grok Build only its folder's name.
        // A response store names each response's folder itself.
        case .geminiCLI, .kimiCLI, .grokBuild, .goose, .zcode, .openCode, .kilo, .cline: nil
        }
    }
}

/// Sums replayed usage per UTC quarter hour, project, model, and metric for one source.
struct ProjectUsageAggregator {
    private struct Key: Hashable {
        let bucketStart: Int64
        let provider: Provider
        let projectID: String
        let observedModelID: String
        let metric: UsageMetric
    }

    let sessionID: String
    private var quantities: [Key: Int64] = [:]
    private var labels: [String: ProjectIdentity] = [:]

    init(sessionID: String) {
        self.sessionID = sessionID
    }

    mutating func add(_ usage: NormalizedUsage, project: ProjectIdentity) throws {
        labels[project.id] = project
        let bucket = UsageBucket.start(of: usage.timestamp)
        for (metric, quantity) in usage.metrics where quantity > 0 {
            let key = Key(
                bucketStart: bucket,
                provider: usage.provider,
                projectID: project.id,
                observedModelID: usage.observedModelID,
                metric: metric
            )
            let (total, overflow) = quantities[key, default: 0].addingReportingOverflow(quantity)
            guard !overflow else { throw LedgerError.quantityOverflow }
            quantities[key] = total
        }
    }

    var projects: [ProjectIdentity] {
        labels.values.sorted { $0.id < $1.id }
    }

    var rows: [ProjectUsageBucketRow] {
        quantities.map { key, quantity in
            ProjectUsageBucketRow(
                bucketStart: key.bucketStart,
                provider: key.provider,
                projectID: key.projectID,
                sessionID: sessionID,
                observedModelID: key.observedModelID,
                metric: key.metric,
                quantity: quantity
            )
        }
        .sorted {
            ($0.bucketStart, $0.provider.rawValue, $0.projectID, $0.observedModelID, $0.metric.rawValue)
                < ($1.bucketStart, $1.provider.rawValue, $1.projectID, $1.observedModelID, $1.metric.rawValue)
        }
    }
}

struct FileMetadata {
    let size: Int64
    let modificationTime: Date?
}

struct LineContribution {
    var usage: NormalizedUsage?
    var agentActivity: AgentActivityObservation?
    /// Whether the line carried billed usage, admitted or not, as opposed to activity alone.
    var isResponse = false
    /// Whether this line's activity counts even though its response was counted on an earlier line.
    var repeatAddsActivity = true
    var responseID: BilledResponseID?

    var isEmpty: Bool { usage == nil && agentActivity == nil && responseID == nil }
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

/// One source's adapter behind the timestamp policy every source shares.
private struct ScannerAdapter {
    private var adapter: any StatefulLogAdapter

    init(
        provider: Provider,
        stableSourceID: String,
        state: [String: String],
        cumulativeMetrics: [UsageMetric: Int64] = [:],
        startedByAgent: Bool = false
    ) {
        adapter = provider.makeAdapter(
            stableSourceID: stableSourceID,
            state: state,
            cumulativeMetrics: cumulativeMetrics,
            startedByAgent: startedByAgent
        )
    }

    var parserVersion: Int { type(of: adapter).parserVersion }

    var checkpointState: [String: String] { adapter.checkpointState }

    /// Parses one line, skipping records whose timestamp falls outside `UsageTimestampPolicy` at `now`. The
    /// adapter still consumes the line, so cumulative and model state stay in step with the log.
    mutating func consume(line: Data, now: Date) -> AdapterResult {
        let result = adapter.consume(line: line)
        let timestamp: Date? = switch result {
        case let .usage(parsed): parsed.usage.timestamp
        case let .usagePerModel(parsed): parsed.first?.usage.timestamp
        case let .activity(observation): observation.timestamp
        case .ignored, .skipped: nil
        }
        guard let timestamp, !UsageTimestampPolicy.accepts(timestamp, now: now) else { return result }
        return .skipped(AdapterDiagnostic(
            kind: .timestampOutOfRange,
            message: "record timestamp is outside the accepted range"
        ))
    }
}
