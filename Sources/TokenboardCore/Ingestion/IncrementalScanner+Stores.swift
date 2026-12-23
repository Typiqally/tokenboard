import Foundation

/// Imports from tools that keep responses as records in a file they update, rather than as appended lines.
///
/// The checkpoint's `byteOffset` is the number of responses counted from the store, and each one's place in that
/// count is the line offset its claim records. That gives the project replay the same append-only order a log has.
extension IncrementalScanner {
    /// How much of a store is read after it changed. Anything older that appeared since, such as an imported
    /// session, waits for the next full read.
    static let newestResponses = 200
    static let responsesPerPage = 1_000
    static let fullReadInterval: TimeInterval = 3_600

    func scan(_ store: any ResponseStore, file: URL, provider: Provider) async throws -> ScanOutcome {
        let started = now()
        let isFull = !store.isReadWhole && (lastFullReads[file].map { started.timeIntervalSince($0) >= Self.fullReadInterval || $0 > started } ?? true)
        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: store.sourceID(of: file))
        guard let source = BilledResponseSource(fingerprint: fingerprint) else {
            throw LedgerValidationError.invalidCheckpointFingerprint
        }
        var checkpoint: SourceCheckpoint?
        // Taken before the read: a write during it makes the file differ from what is recorded.
        let metadata = store.isReadWhole ? try? RetainedSourceFile(url: file) : nil
        if let metadata, let known = try await ledger.checkpoint(for: fingerprint), known.parserVersion == provider.parserVersion,
           known.fileSize == metadata.size, known.modificationTime.map({ abs($0.timeIntervalSince(metadata.modificationTime)) < 0.001 }) == true {
            return ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: known.byteOffset)
        }
        var isUnfinished = false
        var usageCount = 0
        var skippedCount = 0
        do {
            try await forEachPage(of: store, in: file, isFull: isFull) { page in
                let current = if let checkpoint { checkpoint } else { try await ledger.checkpoint(for: fingerprint) }
                let counted = try await commit(
                    page.responses, after: current, fingerprint: fingerprint, source: source, file: file, provider: provider
                )
                checkpoint = counted.checkpoint
                usageCount += counted.usage
                skippedCount += counted.skipped
                isUnfinished = isUnfinished || page.isUnfinished
                return true
            }
        } catch ForeignDatabaseError.notReady {
            // Its tool is mid-write. The write that follows, or the periodic check, brings the scan back.
            return ScanOutcome(committedUsageRecords: usageCount, skippedRecords: skippedCount, finalOffset: checkpoint?.byteOffset ?? 0)
        } catch ForeignDatabaseError.unsafeSource {
            return attention(.unsafeSource, offset: checkpoint?.byteOffset ?? 0)
        } catch is UnknownStoreFormat {
            return attention(.missingStableIdentity, offset: checkpoint?.byteOffset ?? 0)
        }
        if isFull { lastFullReads[file] = started }
        if let metadata, !isUnfinished {
            // Nothing is left in this version of the file, so later launches need not read it.
            var read = checkpoint ?? emptyCheckpoint(
                fingerprint: fingerprint, provider: provider, metadata: FileMetadata(size: 0, modificationTime: metadata.modificationTime)
            )
            read.parserVersion = provider.parserVersion
            read.fileSize = metadata.size
            read.modificationTime = metadata.modificationTime
            try await ledger.commit([], agentActivity: [], billedResponses: [], skipped: [], checkpoint: read)
        }
        return ScanOutcome(committedUsageRecords: usageCount, skippedRecords: skippedCount, finalOffset: checkpoint?.byteOffset ?? 0)
    }

    /// Reads the newest responses, or all of them page by page, until `body` returns false.
    private func forEachPage(
        of store: any ResponseStore, in file: URL, isFull: Bool, _ body: (StorePage) async throws -> Bool
    ) async throws {
        guard isFull, !store.isReadWhole else {
            _ = try await body(try store.responses(in: file, .newest(Self.newestResponses)))
            return
        }
        var position: Int64 = 0
        while true {
            try Task.checkCancellation()
            let page = try store.responses(in: file, .page(after: position, limit: Self.responsesPerPage))
            guard let last = page.lastPosition, last > position else { return }
            guard try await body(page) else { return }
            position = last
        }
    }

    private func commit(
        _ responses: [StoredResponse],
        after stored: SourceCheckpoint?,
        fingerprint: String,
        source: BilledResponseSource,
        file: URL,
        provider: Provider
    ) async throws -> (checkpoint: SourceCheckpoint?, usage: Int, skipped: Int) {
        let scanNow = now()
        var candidates: [(contribution: LineContribution, id: BilledResponseID, directory: String?)] = []
        var skipped: [SkippedRecord] = []
        for response in responses {
            try Task.checkCancellation()
            guard let contribution = try await contribution(of: response, fingerprint: fingerprint),
                  let id = contribution.responseID else {
                skipped.append(SkippedRecord(
                    sourceFingerprint: fingerprint,
                    byteOffset: 0,
                    recordHash: try await ledger.recordIdentityHash("stored-response:" + response.response.id),
                    parserVersion: provider.parserVersion,
                    reason: (UsageTimestampPolicy.accepts(response.response.timestamp, now: scanNow)
                        ? AdapterDiagnostic.Kind.malformedRecord : .timestampOutOfRange).rawValue
                ))
                continue
            }
            candidates.append((contribution, id, response.directory))
        }

        var seen = Set(try await ledger.billedResponseOwners(Set(candidates.map(\.id))).keys)
        var checkpoint = stored ?? emptyCheckpoint(
            fingerprint: fingerprint, provider: provider, metadata: FileMetadata(size: 0, modificationTime: scanNow)
        )
        var usage: [NormalizedUsage] = []
        var activity: [AgentActivityObservation] = []
        var claims: [BilledResponseClaim] = []
        var directories: [String: Date] = [:]
        for candidate in candidates where seen.insert(candidate.id).inserted {
            guard let counted = candidate.contribution.usage else { continue }
            usage.append(counted)
            if let observation = candidate.contribution.agentActivity { activity.append(observation) }
            claims.append(BilledResponseClaim(
                id: candidate.id,
                owner: BilledResponseOwner(source: source, lineOffset: checkpoint.byteOffset),
                respondedAt: counted.timestamp
            ))
            checkpoint.byteOffset += 1
            if let directory = candidate.directory {
                directories[directory] = max(directories[directory] ?? .distantPast, min(counted.timestamp, scanNow))
            }
        }
        guard !usage.isEmpty || !skipped.isEmpty else { return (stored, 0, 0) }
        checkpoint.parserVersion = provider.parserVersion
        checkpoint.fileSize = checkpoint.byteOffset
        checkpoint.modificationTime = scanNow
        try await ledger.commit(
            usage, agentActivity: activity, billedResponses: claims, skipped: skipped, checkpoint: checkpoint
        )
        if let repositoryDiscovery {
            for (directory, seenAt) in directories {
                guard let folder = ProjectWorkingDirectory(directory) else { continue }
                await repositoryDiscovery.note([RepositoryCandidate(folder)], seenAt: seenAt)
            }
        }
        return (checkpoint, usage.count, skipped.count)
    }

    /// What a response adds, or `nil` when its counts are invalid or its time is out of range.
    private func contribution(of response: StoredResponse, fingerprint: String) async throws -> LineContribution? {
        guard UsageTimestampPolicy.accepts(response.response.timestamp, now: now()), let record = response.record else { return nil }
        // Every response is new to a fresh deduplicator: the ledger's claims decide what repeats.
        var deduplicator = UsageDeduplicator()
        return try await contribution(
            of: record, deduplicator: &deduplicator, sourceFingerprint: fingerprint, identifyingResponses: true
        )
    }

    /// Adds the project of every response counted since the detail checkpoint, in one commit. A response the tool
    /// has deleted since keeps its place in the totals and stays without a project.
    func replayProjectDetail(
        of responses: any ResponseStore,
        file: URL,
        provider: Provider,
        store: any ProjectDetailStore,
        generation: UInt64
    ) async throws {
        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: responses.sourceID(of: file))
        guard let source = BilledResponseSource(fingerprint: fingerprint),
              let end = try await ledger.checkpoint(for: fingerprint)?.byteOffset else { return }
        var checkpoint = try await store.projectDetailCheckpoint(for: fingerprint)
        let start = checkpoint.offset
        guard start < end else { return }

        var aggregator = ProjectUsageAggregator(sessionID: fingerprint)
        var projects: [String: ProjectIdentity] = [:]
        var found = Set<Int64>()
        for isFull in [false, true] where found.count < end - start {
            try await forEachPage(of: responses, in: file, isFull: isFull) { page in
                guard isCurrentProjectDetail(generation) else { return false }
                var entries: [(usage: NormalizedUsage, id: BilledResponseID, directory: String?)] = []
                for response in page.responses {
                    guard let contribution = try await contribution(of: response, fingerprint: fingerprint),
                          let usage = contribution.usage, let id = contribution.responseID else { continue }
                    entries.append((usage, id, response.directory))
                }
                let owners = try await ledger.billedResponseOwners(Set(entries.map(\.id)))
                for entry in entries {
                    guard let owner = owners[entry.id], owner.source == source, (start..<end).contains(owner.lineOffset),
                          found.insert(owner.lineOffset).inserted,
                          let directory = entry.directory, let folder = ProjectWorkingDirectory(directory) else { continue }
                    let project: ProjectIdentity
                    if let known = projects[folder.projectPath] {
                        project = known
                    } else {
                        project = ProjectIdentity(
                            id: try await ledger.recordIdentityHash("project:" + folder.projectPath), label: folder.label
                        )
                        projects[folder.projectPath] = project
                    }
                    try aggregator.add(entry.usage, project: project)
                }
                return found.count < end - start
            }
        }
        guard isCurrentProjectDetail(generation) else { return }
        checkpoint.offset = end
        _ = try await store.commitProjectDetail(
            aggregator.rows, labels: aggregator.projects, fingerprint: fingerprint, expectedOffset: start, checkpoint: checkpoint
        )
    }

    /// Finds the folders of responses imported while line counting was off, once.
    func discoverRepositories(
        in store: any ResponseStore, file: URL, provider: Provider, discovery: any RepositoryDiscovering
    ) async throws -> ScanOutcome {
        let nothing = ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0)
        let fingerprint = try await ledger.sourceFingerprint(provider: provider, stableID: store.sourceID(of: file))
        guard let end = try await discovery.pendingDiscoveryEnd(for: fingerprint) else { return nothing }
        let scanNow = now()
        let oldest = scanNow.addingTimeInterval(-GitLineService.retention)
        var seenAt = oldest
        var candidates = Set<RepositoryCandidate>()
        try await forEachPage(of: store, in: file, isFull: true) { page in
            for response in page.responses where response.response.timestamp >= oldest {
                guard let folder = response.directory.flatMap(ProjectWorkingDirectory.init) else { continue }
                candidates.insert(RepositoryCandidate(folder))
                seenAt = max(seenAt, min(response.response.timestamp, scanNow))
            }
            return true
        }
        do {
            try await discovery.completeDiscovery(for: fingerprint, candidates: candidates, seenAt: seenAt)
        } catch GitLineServiceError.disabled {
            return nothing
        }
        return ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: end)
    }
}
