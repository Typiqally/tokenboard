import Foundation
import TokenboardCore

@MainActor
extension AppModel {
    /// Every source is optional: one granted folder is enough to track.
    var hasAnyGrant: Bool { !activeGrants.isEmpty }

    var isReadyForSources: Bool {
        state.lifecycle == .ready && readyGeneration == lifecycleGeneration
    }

    /// Until it is over, nobody knows whether the first run is due or the ledger is damaged.
    package var isStarting: Bool { state.lifecycle == .idle || state.lifecycle == .starting }

    func ensureReady(retryFailed: Bool) async -> Bool {
        switch state.lifecycle {
        case .ready:
            return isReadyForSources
        case .starting:
            await startupTask?.value
            return isReadyForSources
        case .failed where !retryFailed:
            return false
        case .shuttingDown, .stopped:
            return false
        case .idle, .failed:
            break
        }

        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        readyGeneration = nil
        var next = state
        next.lifecycle = .starting
        next.onboardingRequired = false
        next.isImporting = false
        commitState(next)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStartup(generation: generation)
        }
        startupTask = task
        await task.value
        if lifecycleGeneration == generation {
            startupTask = nil
        }
        return isReadyForSources
    }

    func performStartup(generation: UInt64) async {
        do {
            try await ledger.migrate()
        } catch {
            await publishDatabaseRecovery(.migrationFailure, generation: generation)
            return
        }
        guard accepts(generation) else { return }
        do {
            try await ledger.integrityCheck()
        } catch {
            await publishDatabaseRecovery(.integrityFailure, generation: generation)
            return
        }
        guard accepts(generation) else { return }
        await purgeUntrackedProjectDetail()
        await rebuildProjectDetailAfterAttributionChange()
        await prepareGitLineCountingAtStartup()
        guard accepts(generation) else { return }

        do {
            try await installBundledCatalogIfNeeded()
            guard accepts(generation) else { return }

            inboxStatus = .starting
            let pricingUpdates = await pricingInbox.updates()
            try await pricingInbox.start()
            guard accepts(generation) else { return }
            inboxStatus = .active(runID: generation)
            // Before any path can start the coordinator (startup import, a new grant, a restore), so a backfill
            // interrupted by quitting resumes with the first scan.
            await coordinator.setProjectDetailCollectionEnabled(preferences.projectTrackingEnabled)
            guard accepts(generation) else { return }
            readyGeneration = generation

            guard let resolved = await resolveStoredGrants(generation: generation),
                  accepts(generation) else { return }
            let durableSkipped = (try? await ledger.skippedRecordCountsByProvider()) ?? [:]
            let skippedCount = (try? await ledger.skippedRecordCount()) ?? 0
            guard accepts(generation) else {
                resolved.grants.values.forEach { $0.close() }
                return
            }
            activeGrants = resolved.grants
            var next = state
            next.lifecycle = .ready
            next.sourceHealth = resolved.health
            for (provider, count) in durableSkipped where count > 0
                && resolved.grants[provider] != nil {
                next.sourceHealth[provider] = .warning(
                    issue: .unknownFormats,
                    message: TokenboardHealth.Issue.unknownFormats.message
                )
            }
            next.health = next.health.replacing(skippedRecordCount: skippedCount)
            next.sourceFileCounts = resolved.counts
            next.grantedProviders = Set(resolved.grants.keys)
            next.onboardingRequired = !preferences.historicalImportApproved
                || resolved.grants.isEmpty
            commitState(next)
            startPricingUpdateConsumer(pricingUpdates, generation: generation)
            online.start()
        } catch {
            guard accepts(generation) else { return }
            readyGeneration = nil
            if inboxStatus == .starting {
                try? await pricingInbox.stop()
                inboxStatus = .inactive
            }
            guard accepts(generation) else { return }
            var next = state
            next.lifecycle = .failed(message: Self.errorDescription(error))
            next.onboardingRequired = false
            next.grantedProviders = []
            next.sourceFileCounts = [:]
            next.sourceHealth = warningHealth(
                issue: .applicationFailure,
                message: "Startup paused: \(Self.errorDescription(error))"
            )
            commitState(next)
        }
    }

    /// With Track projects off, no project detail may stay: a restored backup or the web start page build can
    /// bring some back. It is securely deleted before anything reads or scans. A failure is logged and retried on
    /// the next launch; it never blocks startup.
    func purgeUntrackedProjectDetail() async {
        guard !preferences.projectTrackingEnabled else { return }
        do {
            guard try await ledger.hasProjectDetail() else { return }
            try await ledger.deleteProjectDetail()
            Self.projectLogger.notice("Deleted project detail stored while Track projects is off")
        } catch {
            Self.projectLogger.error(
                "Project detail purge failed: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    /// When the rules that name a project change (worktrees folded into their repository), detail stored under
    /// the old rules is deleted before collection starts, and the resumable backfill rebuilds it from surviving
    /// logs. A failure is logged and retried on the next launch; it never blocks startup.
    func rebuildProjectDetailAfterAttributionChange() async {
        do {
            if try await ledger.resetProjectDetailIfAttributionChanged(to: ProjectWorkingDirectory.attributionVersion) {
                Self.projectLogger.notice("Rebuilding project detail under updated project rules")
            }
        } catch {
            Self.projectLogger.error(
                "Project rule update failed: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    func publishDatabaseRecovery(
        _ issue: TokenboardHealth.Issue,
        generation: UInt64
    ) async {
        guard accepts(generation) else { return }
        readyGeneration = nil
        if coordinatorStatus != .inactive {
            await coordinator.stop()
        }
        pricingUpdateConsumerTask?.cancel()
        await pricingUpdateConsumerTask?.value
        pricingUpdateConsumerTask = nil
        if inboxStatus != .inactive {
            try? await pricingInbox.stop()
        }
        coordinatorStatus = .inactive
        inboxStatus = .inactive
        guard accepts(generation) else { return }
        var next = state
        next.lifecycle = .failed(message: issue.message)
        next.onboardingRequired = false
        next.grantedProviders = []
        next.sourceFileCounts = [:]
        next.sourceHealth = [:]
        next.health = next.health.replacing(
            database: .recoveryRequired(message: issue.message)
        )
        commitState(next)
        await performLoadRecoveryBackups()
    }

    func startPricingUpdateConsumer(
        _ updates: AsyncStream<PricingCatalogStatus>,
        generation: UInt64
    ) {
        pricingUpdateConsumerTask?.cancel()
        pricingUpdateConsumerTask = Task { @MainActor [weak self] in
            for await status in updates {
                guard !Task.isCancelled else { break }
                await self?.receivePricingCatalogStatus(status, generation: generation)
            }
        }
    }

    func receivePricingCatalogStatus(
        _ status: PricingCatalogStatus,
        generation: UInt64
    ) async {
        guard accepts(generation), isReadyForSources else { return }
        await runSettingsOperation { [weak self] in
            guard let self,
                  self.accepts(generation),
                  self.isReadyForSources else { return }
            if case .current = status {
                await self.queryUsagePresentations()
            }
            await self.performRefreshSettings(statusMessage: nil)
        }
    }

    func finishStartupBehavior() async {
        guard isReadyForSources else { return }
        if preferences.historicalImportApproved, hasAnyGrant {
            await launchIngestion(refreshExisting: false)
        } else if preferences.historicalImportApproved {
            await queryUsagePresentations()
        }
    }

    func installBundledCatalogIfNeeded() async throws {
        let loader = PricingCatalogLoader()
        let validator = PricingCatalogValidator()
        let loaded = try loader.load(bundledCatalogData)
        let validated = try validator.validate(loaded)
        if let currentData = try await ledger.latestAppliedPricingCatalogJSON(),
           let current = try? validator.validate(loader.load(currentData)),
           !PricingCatalogUpgradePolicy.shouldReplaceRepositoryCatalog(
               current,
               with: validated
           ) {
            return
        }
        guard let validationSummary = PricingImportMetadata.validationSummary(
            for: validated.schemaVersion
        ) else {
            throw PricingLedgerError.invalidImportMetadata
        }
        try await ledger.applyPricingCatalog(
            validated,
            canonicalJSON: validated.canonicalJSON,
            origin: PricingImportMetadata.bundledRepositoryOrigin,
            validationSummary: validationSummary
        )
    }

    func resolveStoredGrants(generation: UInt64) async -> AppResolvedGrants? {
        guard readyGeneration == generation, accepts(generation) else { return nil }
        var grants: [Provider: ActiveSourceGrant] = [:]
        var health: [Provider: SourceHealth] = [:]
        var counts: [Provider: Int] = [:]
        for provider in Provider.allCases {
            guard readyGeneration == generation, accepts(generation) else {
                grants.values.forEach { $0.close() }
                return nil
            }
            do {
                guard let grant = try grantStore.openGrant(for: provider) else {
                    health[provider] = .notGranted
                    continue
                }
                grants[provider] = grant
                do {
                    let count = try await discoveredFileCount(under: grant.root, provider: provider)
                    guard readyGeneration == generation, accepts(generation) else {
                        grants.values.forEach { $0.close() }
                        return nil
                    }
                    counts[provider] = count
                    health[provider] = .indexing(fileCount: count)
                } catch {
                    health[provider] = .warning(
                        issue: .missingRoot,
                        message: TokenboardHealth.Issue.missingRoot.message
                    )
                }
            } catch {
                health[provider] = .warning(
                    issue: .staleBookmark,
                    message: TokenboardHealth.Issue.staleBookmark.message
                )
            }
        }
        return AppResolvedGrants(grants: grants, health: health, counts: counts)
    }
}
