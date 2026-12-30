import Foundation
import TokenboardCore

@MainActor
extension AppModel {
    func startSourceMutation(_ request: AppSourceMutationRequest) async {
        guard !isDatabaseRecoveryActionLocked, isReadyForSources else { return }
        if let sourceMutation {
            await sourceMutation.task.value
            return
        }
        sourceMutationGeneration &+= 1
        let id = sourceMutationGeneration
        let generation = lifecycleGeneration
        setSourceMutationInProgress(true)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runSourceMutation(
                request,
                generation: generation,
                mutationID: id
            )
        }
        sourceMutation = AppRuntimeActivity(id: id, task: task)
        await task.value
        guard sourceMutation?.id == id else { return }
        sourceMutation = nil
        if accepts(generation) {
            setSourceMutationInProgress(false)
        }
    }

    func runSourceMutation(
        _ request: AppSourceMutationRequest,
        generation: UInt64,
        mutationID: UInt64
    ) async {
        if let activity { await activity.task.value }
        guard acceptsSourceMutation(generation: generation, id: mutationID) else { return }
        switch request {
        case let .choose(provider):
            do {
                guard let url = try await sourcePicker.select(provider: provider) else { return }
                guard acceptsSourceMutation(generation: generation, id: mutationID) else { return }
                await launchReplacement(
                    provider: provider,
                    url: url,
                    sourceMutationID: mutationID
                )
            } catch {
                return
            }
        case let .use(provider, url):
            await launchReplacement(provider: provider, url: url, sourceMutationID: mutationID)
        case let .revoke(provider):
            await runRevocation(
                provider: provider,
                generation: generation,
                mutationID: mutationID
            )
        }
    }

    func acceptsSourceMutation(generation: UInt64, id: UInt64) -> Bool {
        sourceMutationGeneration == id
            && sourceMutation?.id == id
            && readyGeneration == generation
            && accepts(generation)
    }

    func launchIngestion(refreshExisting: Bool) async {
        guard activity == nil, isReadyForSources else { return }
        let generation = lifecycleGeneration
        activityGeneration &+= 1
        let id = activityGeneration
        var next = state
        next.isImporting = true
        commitState(next)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runIngestion(refreshExisting: refreshExisting, generation: generation)
        }
        activity = AppRuntimeActivity(id: id, task: task)
        await task.value
        if activity?.id == id {
            activity = nil
            if accepts(generation), state.lifecycle == .ready {
                next = state
                next.isImporting = false
                commitState(next)
            }
        }
    }

    func runIngestion(refreshExisting: Bool, generation: UInt64) async {
        guard readyGeneration == generation, accepts(generation), hasAnyGrant else { return }
        await ensureResultConsumer(generation: generation)
        guard readyGeneration == generation, accepts(generation) else { return }

        do {
            let result: IngestionBatchResult
            switch coordinatorStatus {
            case .inactive:
                prepareForCoordinatorStart()
                beginCoordinatorInventoryRequest()
                do {
                    result = try await coordinator.startMonitoring(roots: activeRoots())
                } catch {
                    completeCoordinatorInventoryRequest()
                    throw error
                }
                guard readyGeneration == generation, accepts(generation) else {
                    completeCoordinatorInventoryRequest()
                    return
                }
                coordinatorStatus = .active(runID: result.runID)
                discardPendingResults(exceptRunID: result.runID)
            case let .active(runID):
                guard refreshExisting else { return }
                beginCoordinatorInventoryRequest()
                result = await coordinator.refreshAll()
                guard readyGeneration == generation,
                      accepts(generation),
                      result.runID == runID else {
                    completeCoordinatorInventoryRequest()
                    return
                }
            case .starting:
                return
            }
            await submitAndWaitForIngestionResult(
                result,
                generation: generation,
                completesInventoryRequest: true
            )
            await backfillAgentActivityIfPending(generation: generation)
            await correctBilledResponsesIfPending(generation: generation)
            await discoverRepositoriesIfPending(generation: generation)
        } catch {
            guard readyGeneration == generation, accepts(generation) else { return }
            coordinatorStatus = .inactive
            publishWarning(.importFailure, message: "Historical import paused: \(Self.errorDescription(error))")
        }
    }

    /// Counts agent activity in history imported before activity counting existed. It runs after an import, in
    /// the same runtime activity, only while a granted provider still has an uncounted prefix, so it never
    /// competes with other source work. After a pass that visited every file of a provider, whatever that provider
    /// still has uncounted belongs to logs that are gone or unreadable and is released, so later imports stop
    /// asking.
    func backfillAgentActivityIfPending(generation: UInt64) async {
        await runHistoryPassIfPending(
            generation: generation,
            pending: { try await self.ledger.agentActivityBackfillPendingCountsByProvider() },
            pass: { await self.coordinator.backfillAgentActivity() },
            release: { try await self.ledger.releaseUncountedAgentActivity(provider: $0) }
        )
    }

    /// Subtracts billed responses that history imported before they were recorded counted in more than one log,
    /// the same way and right after the agent-activity backfill, which it waits for per source. Logs that are
    /// gone cannot be corrected and are released after a complete pass.
    func correctBilledResponsesIfPending(generation: UInt64) async {
        await runHistoryPassIfPending(
            generation: generation,
            pending: { try await self.ledger.billedResponseCorrectionPendingCountsByProvider() },
            pass: { await self.coordinator.correctBilledResponses() },
            release: { try await self.ledger.releaseUncorrectedBilledResponses(provider: $0) }
        )
    }

    /// Finds the git repositories in history imported before they were discovered, or while line counting was
    /// off, once per source and only while counting is on; then reads lines again so they count at once.
    func discoverRepositoriesIfPending(generation: UInt64) async {
        guard gitLineCountingEnabled, let gitLines else { return }
        let ran = await runHistoryPassIfPending(
            generation: generation,
            // Git is probed only when history is pending; a pass that cannot run git would fail every file.
            pending: {
                let counts = try await self.ledger.repositoryDiscoveryPendingCountsByProvider()
                guard counts.values.contains(where: { $0 > 0 }) else { return counts }
                return await gitLines.canDiscoverRepositories() ? counts : [:]
            },
            pass: { await self.coordinator.discoverRepositories() },
            release: { try await self.ledger.releaseRepositoryDiscovery(provider: $0) }
        )
        if ran { refreshGitLines(maximumAge: 0) }
    }

    @discardableResult
    private func runHistoryPassIfPending(
        generation: UInt64,
        pending: () async throws -> [Provider: Int],
        pass: () async -> IngestionBatchResult,
        release: (Provider) async throws -> Int
    ) async -> Bool {
        let grantedProviders = Set(activeRoots().keys)
        guard readyGeneration == generation,
              accepts(generation),
              case let .active(runID) = coordinatorStatus,
              let pendingCounts = try? await pending(),
              pendingCounts.contains(where: { grantedProviders.contains($0.key) && $0.value > 0 }),
              readyGeneration == generation,
              accepts(generation),
              coordinatorStatus == .active(runID: runID) else { return false }

        beginCoordinatorInventoryRequest()
        let result = await pass()
        guard readyGeneration == generation,
              accepts(generation),
              result.runID == runID else {
            completeCoordinatorInventoryRequest()
            return false
        }
        for (provider, outcome) in result.providers {
            switch outcome {
            case let .success(discoveredFiles, scannedFiles), let .attention(discoveredFiles, scannedFiles):
                guard scannedFiles == discoveredFiles else { continue }
                _ = try? await release(provider)
            case .failure:
                continue
            }
        }
        await submitAndWaitForIngestionResult(
            result,
            generation: generation,
            completesInventoryRequest: true
        )
        return true
    }

    func launchActivityBackfill() async {
        guard activity == nil, isReadyForSources else { return }
        let generation = lifecycleGeneration
        activityGeneration &+= 1
        let id = activityGeneration
        setWorkPatternHistoryBackfillInProgress(true)
        var next = state
        next.isImporting = true
        commitState(next)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runActivityBackfill(generation: generation)
        }
        activity = AppRuntimeActivity(id: id, task: task)
        await task.value
        if activity?.id == id {
            activity = nil
            setWorkPatternHistoryBackfillInProgress(false)
            if accepts(generation), state.lifecycle == .ready {
                next = state
                next.isImporting = false
                commitState(next)
            }
        }
    }

    func runActivityBackfill(generation: UInt64) async {
        guard readyGeneration == generation, accepts(generation), hasAnyGrant else { return }
        if coordinatorStatus == .inactive {
            await runIngestion(refreshExisting: false, generation: generation)
        }
        guard readyGeneration == generation,
              accepts(generation),
              case let .active(runID) = coordinatorStatus else { return }

        beginCoordinatorInventoryRequest()
        let result = await coordinator.backfillActivityHistory()
        guard readyGeneration == generation,
              accepts(generation),
              result.runID == runID else {
            completeCoordinatorInventoryRequest()
            return
        }
        await submitAndWaitForIngestionResult(
            result,
            generation: generation,
            completesInventoryRequest: true
        )
    }

    func ensureResultConsumer(generation: UInt64) async {
        guard resultConsumerTask == nil else { return }
        let stream = await coordinator.results()
        guard readyGeneration == generation, accepts(generation) else { return }
        resultConsumerTask = Task { @MainActor [weak self] in
            for await result in stream {
                guard !Task.isCancelled else { break }
                await self?.receiveIngestionResult(result, generation: generation)
            }
        }
    }

    func prepareForCoordinatorStart() {
        let discarded = Array(pendingIngestionResults.keys)
        pendingIngestionResults.removeAll()
        discarded.forEach(settleIngestionResult)
        lastAppliedSequence.removeAll()
        coordinatorStatus = .starting
    }

    func discardPendingResults(exceptRunID runID: UInt64) {
        let staleKeys = pendingIngestionResults.keys.filter { $0.runID != runID }
        for key in staleKeys {
            pendingIngestionResults[key] = nil
            settleIngestionResult(key)
        }
    }

    func activateRestoredCoordinator(
        _ result: IngestionBatchResult,
        generation: UInt64
    ) async {
        coordinatorStatus = .active(runID: result.runID)
        discardPendingResults(exceptRunID: result.runID)
        await submitAndWaitForIngestionResult(
            result,
            generation: generation,
            completesInventoryRequest: true
        )
    }

    func submitAndWaitForIngestionResult(
        _ result: IngestionBatchResult,
        generation: UInt64,
        completesInventoryRequest: Bool = false
    ) async {
        let key = IngestionResultKey(runID: result.runID, sequence: result.sequence)
        await receiveIngestionResult(result, generation: generation)
        if completesInventoryRequest {
            completeCoordinatorInventoryRequest()
            await processPendingIngestionResults(generation: generation)
        }
        await waitForIngestionResult(key)
    }

    func beginCoordinatorInventoryRequest() {
        inFlightCoordinatorInventoryRequests += 1
    }

    func completeCoordinatorInventoryRequest() {
        inFlightCoordinatorInventoryRequests = max(
            0,
            inFlightCoordinatorInventoryRequests - 1
        )
    }

    func receiveIngestionResult(
        _ result: IngestionBatchResult,
        generation: UInt64
    ) async {
        let key = IngestionResultKey(runID: result.runID, sequence: result.sequence)
        guard readyGeneration == generation, accepts(generation) else {
            settleIngestionResult(key)
            return
        }
        if result.sequence <= lastAppliedSequence[result.runID, default: 0] {
            settleIngestionResult(key)
            return
        }
        switch coordinatorStatus {
        case let .active(runID) where runID != result.runID:
            knownIngestionResults.insert(key)
            settleIngestionResult(key)
            return
        case .inactive:
            knownIngestionResults.insert(key)
            settleIngestionResult(key)
            return
        case .active, .starting:
            break
        }
        if knownIngestionResults.insert(key).inserted {
            pendingIngestionResults[key] = result
        }
        await processPendingIngestionResults(generation: generation)
    }

    func processPendingIngestionResults(generation: UInt64) async {
        guard !isProcessingIngestionResults,
              case let .active(runID) = coordinatorStatus else { return }
        isProcessingIngestionResults = true

        while readyGeneration == generation, accepts(generation),
              coordinatorStatus == .active(runID: runID) {
            let candidates = pendingIngestionResults
                .filter { $0.key.runID == runID }
                .sorted { $0.key.sequence < $1.key.sequence }
            guard let first = candidates.first else { break }
            let expectedSequence = lastAppliedSequence[runID, default: 0] + 1
            let next: (key: IngestionResultKey, value: IngestionBatchResult)?
            if first.key.sequence == expectedSequence {
                next = first
            } else if inFlightCoordinatorInventoryRequests == 0,
                      let marker = candidates.first(where: {
                          $0.value.requiresInventoryRefresh
                      }),
                      first.key.sequence <= marker.key.sequence {
                lastAppliedSequence[runID] = first.key.sequence - 1
                continue
            } else {
                break
            }
            guard let (key, result) = next else { break }
            pendingIngestionResults[key] = nil
            guard result.sequence > lastAppliedSequence[runID, default: 0] else {
                settleIngestionResult(key)
                continue
            }
            await applyBatchAndQuery(result, generation: generation)
            if readyGeneration == generation,
               accepts(generation),
               coordinatorStatus == .active(runID: runID) {
                lastAppliedSequence[runID] = result.sequence
            }
            settleIngestionResult(key)
        }
        isProcessingIngestionResults = false
        if readyGeneration == generation,
           accepts(generation),
           case let .active(currentRunID) = coordinatorStatus,
           hasProcessableIngestionResult(runID: currentRunID) {
            await processPendingIngestionResults(generation: generation)
        }
    }

    func hasProcessableIngestionResult(runID: UInt64) -> Bool {
        let expectedSequence = lastAppliedSequence[runID, default: 0] + 1
        let results = pendingIngestionResults.values.filter { $0.runID == runID }
        if results.contains(where: { $0.sequence == expectedSequence }) {
            return true
        }
        return inFlightCoordinatorInventoryRequests == 0
            && results.contains(where: \.requiresInventoryRefresh)
    }

    func waitForIngestionResult(_ key: IngestionResultKey) async {
        guard key.sequence > lastAppliedSequence[key.runID, default: 0],
              knownIngestionResults.contains(key) else { return }
        await withCheckedContinuation { continuation in
            ingestionResultWaiters[key, default: []].append(continuation)
        }
    }

    func settleIngestionResult(_ key: IngestionResultKey) {
        knownIngestionResults.remove(key)
        let waiters = ingestionResultWaiters.removeValue(forKey: key) ?? []
        waiters.forEach { $0.resume() }
    }

    func settleAllIngestionWaiters() {
        let waiters = ingestionResultWaiters.values.flatMap { $0 }
        ingestionResultWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func applyBatchAndQuery(
        _ result: IngestionBatchResult,
        generation: UInt64
    ) async {
        if result.requiresInventoryRefresh {
            beginCoordinatorInventoryRequest()
            let recovery = await coordinator.refreshAll()
            guard readyGeneration == generation,
                  accepts(generation),
                  coordinatorStatus == .active(runID: result.runID),
                  recovery.runID == result.runID else {
                completeCoordinatorInventoryRequest()
                return
            }
            await receiveIngestionResult(recovery, generation: generation)
            completeCoordinatorInventoryRequest()
            return
        }

        let period = state.selectedPeriod
        let (queryID, summaryResult) = await requestSummary(period: period)
        let skippedCount = try? await ledger.skippedRecordCount()
        let durableSkipped = (try? await ledger.skippedRecordCountsByProvider()) ?? [:]
        guard readyGeneration == generation,
              accepts(generation),
              coordinatorStatus == .active(runID: result.runID),
              lastAppliedSequence[result.runID, default: 0] + 1 == result.sequence else {
            return
        }

        var next = state
        var nextSourceHealth = next.sourceHealth
        if let skippedCount {
            next.health = next.health.replacing(skippedRecordCount: skippedCount)
        }
        let hasCompletedProvider = result.providers.values.contains { outcome in
            switch outcome {
            case .success, .attention: true
            case .failure: false
            }
        }
        let completedUpdate = hasCompletedProvider ? now() : nil
        for (provider, outcome) in result.providers {
            switch outcome {
            case let .success(discoveredFiles, _):
                if let completedUpdate {
                    next.lastSuccessfulScans[provider] = completedUpdate
                }
                if result.scope == .inventory {
                    next.sourceFileCounts[provider] = discoveredFiles
                }
                if let completedUpdate,
                   result.scope == .inventory
                    || !Self.isWarning(nextSourceHealth[provider] ?? .notGranted) {
                    nextSourceHealth[provider] = durableSkipped[provider, default: 0] > 0
                        ? .warning(issue: .unknownFormats, message: TokenboardHealth.Issue.unknownFormats.message)
                        : .healthy(
                            fileCount: next.sourceFileCounts[provider, default: 0],
                            lastUpdated: completedUpdate
                        )
                }
            case let .attention(discoveredFiles, _):
                if result.scope == .inventory {
                    next.sourceFileCounts[provider] = discoveredFiles
                }
                let issue = healthIssue(for: result.diagnostics[provider])
                nextSourceHealth[provider] = .warning(
                    issue: issue,
                    message: issue.message
                )
            case .failure:
                nextSourceHealth[provider] = .warning(issue: .importFailure, message: "Import failed")
            }
        }
        next.sourceHealth = nextSourceHealth
        if hasCompletedProvider {
            next.lastUpdated = completedUpdate
        }
        if queryID == queryGeneration,
           period == state.selectedPeriod,
           case let .success(summary) = summaryResult,
           summary.tokenScope == state.selectedTokenScope {
            lastSummary = summary
            next.summaryError = nil
            normalizeDisplayCurrency(in: &next, for: summary)
            next.health = next.health.replacing(unpricedTokens: summary.allTokenUnpricedTokens)
            next.presentation = makePresentation(summary: summary, state: next)
        } else if let lastSummary {
            next.presentation = makePresentation(summary: lastSummary, state: next)
        }
        if case let .failure(error) = summaryResult, queryID == queryGeneration {
            for provider in activeGrants.keys {
                next.sourceHealth[provider] = .warning(
                    issue: .applicationFailure,
                    message: "Summary unavailable: \(Self.errorDescription(error))"
                )
            }
            if let lastSummary {
                next.presentation = makePresentation(summary: lastSummary, state: next)
            }
        }
        commitState(next)
        await refreshUsageHistoryAfterIngestion(scope: result.scope)
    }

    func launchReplacement(
        provider: Provider,
        url: URL,
        sourceMutationID: UInt64
    ) async {
        guard activity == nil, isReadyForSources else { return }
        let generation = lifecycleGeneration
        activityGeneration &+= 1
        let id = activityGeneration
        var next = state
        next.isImporting = true
        commitState(next)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runReplacement(
                provider: provider,
                url: url,
                generation: generation,
                sourceMutationID: sourceMutationID
            )
        }
        activity = AppRuntimeActivity(id: id, task: task)
        await task.value
        if activity?.id == id {
            activity = nil
            if accepts(generation), state.lifecycle == .ready {
                next = state
                next.isImporting = false
                commitState(next)
            }
        }
    }

    func runReplacement(
        provider: Provider,
        url: URL,
        generation: UInt64,
        sourceMutationID: UInt64
    ) async {
        guard acceptsSourceMutation(
            generation: generation,
            id: sourceMutationID
        ) else { return }
        let prepared: PreparedSourceGrant
        do {
            prepared = try grantStore.prepareGrant(url: url, for: provider)
        } catch {
            return
        }

        let oldRoots = activeRoots()
        let oldGrant = activeGrants[provider]
        let oldState = state
        let hadActiveOldRuntime = coordinatorStatus.isActive
        var proposedRoots = oldRoots
        proposedRoots[provider] = prepared.root
        do {
            proposedRoots = try IngestionRootValidator.validateMonitoringRoots(proposedRoots)
        } catch {
            prepared.close()
            return
        }

        let fileCount: Int
        do {
            fileCount = try await discoveredFileCount(under: prepared.root, provider: provider)
        } catch {
            prepared.close()
            return
        }
        guard acceptsSourceMutation(generation: generation, id: sourceMutationID) else {
            prepared.close()
            return
        }

        let newGrant = grantStore.activate(prepared, for: provider)
        activeGrants[provider] = newGrant

        if preferences.historicalImportApproved, hasAnyGrant {
            do {
                await ensureResultConsumer(generation: generation)
                prepareForCoordinatorStart()
                beginCoordinatorInventoryRequest()
                let result: IngestionBatchResult
                do {
                    if hadActiveOldRuntime {
                        result = try await coordinator.replaceSource(
                            provider,
                            with: prepared.root,
                            roots: proposedRoots
                        )
                    } else {
                        result = try await coordinator.startMonitoring(roots: proposedRoots)
                    }
                } catch {
                    completeCoordinatorInventoryRequest()
                    throw error
                }
                guard acceptsSourceMutation(generation: generation, id: sourceMutationID) else {
                    completeCoordinatorInventoryRequest()
                    await coordinator.stop()
                    restoreGrantAfterInterruptedReplacement(
                        provider: provider,
                        oldGrant: oldGrant,
                        newGrant: newGrant
                    )
                    return
                }
                coordinatorStatus = .active(runID: result.runID)
                discardPendingResults(exceptRunID: result.runID)
                grantStore.commitBookmark(prepared, for: provider)
                oldGrant?.close()
                var accepted = state
                accepted.grantedProviders = Set(activeGrants.keys)
                accepted.onboardingRequired = !hasAnyGrant
                commitState(accepted)
                await submitAndWaitForIngestionResult(
                    result,
                    generation: generation,
                    completesInventoryRequest: true
                )
                return
            } catch {
                await coordinator.stop()
                activeGrants[provider] = oldGrant
                newGrant.close()
                coordinatorStatus = .inactive
                guard acceptsSourceMutation(generation: generation, id: sourceMutationID) else {
                    return
                }
                commitState(oldState)
                guard hadActiveOldRuntime else { return }
                do {
                    prepareForCoordinatorStart()
                    beginCoordinatorInventoryRequest()
                    let restored: IngestionBatchResult
                    do {
                        restored = try await coordinator.startMonitoring(roots: oldRoots)
                    } catch {
                        completeCoordinatorInventoryRequest()
                        throw error
                    }
                    guard acceptsSourceMutation(
                        generation: generation,
                        id: sourceMutationID
                    ) else {
                        completeCoordinatorInventoryRequest()
                        return
                    }
                    await activateRestoredCoordinator(restored, generation: generation)
                } catch {
                    coordinatorStatus = .inactive
                    guard acceptsSourceMutation(
                        generation: generation,
                        id: sourceMutationID
                    ) else { return }
                    publishWarning(.importFailure, message: "Historical import paused: \(Self.errorDescription(error))")
                }
                return
            }
        }

        grantStore.commitBookmark(prepared, for: provider)
        oldGrant?.close()
        var next = state
        next.grantedProviders.insert(provider)
        next.sourceFileCounts[provider] = fileCount
        next.sourceHealth[provider] = .indexing(fileCount: fileCount)
        next.onboardingRequired = !preferences.historicalImportApproved || !hasAnyGrant
        commitState(next)
    }

    func restoreGrantAfterInterruptedReplacement(
        provider: Provider,
        oldGrant: ActiveSourceGrant?,
        newGrant: ActiveSourceGrant
    ) {
        activeGrants[provider] = oldGrant
        newGrant.close()
    }

    func requeryWithoutScanning() async {
        guard preferences.historicalImportApproved,
              isReadyForSources else { return }
        await querySelectedSummary()
    }

    func querySelectedSummary() async {
        let generation = lifecycleGeneration
        let period = state.selectedPeriod
        let (queryID, result) = await requestSummary(period: period)
        switch result {
        case let .success(summary):
            guard readyGeneration == generation,
                  accepts(generation),
                  queryGeneration == queryID,
                  state.selectedPeriod == period,
                  summary.tokenScope == state.selectedTokenScope else { return }
            lastSummary = summary
            var next = state
            next.summaryError = nil
            normalizeDisplayCurrency(in: &next, for: summary)
            next.health = next.health.replacing(unpricedTokens: summary.allTokenUnpricedTokens)
            next.presentation = makePresentation(summary: summary, state: next)
            commitState(next)
        case let .failure(error):
            guard readyGeneration == generation,
                  accepts(generation),
                  queryGeneration == queryID else { return }
            var next = state
            next.summaryError = "Summary unavailable: \(Self.errorDescription(error))"
            commitState(next)
            publishWarning(.applicationFailure, message: "Summary unavailable: \(Self.errorDescription(error))")
        }
    }

    func queryUsagePresentations() async {
        await querySelectedSummary()
        await queryUsageHistory()
    }

    func refreshUsageHistoryAfterIngestion(scope: IngestionBatchScope) async {
        if scope != .incremental {
            historyRefreshPending = false
            cancelHistoryRefreshWindow()
            if isHistoryPresentationVisible {
                startHistoryRefreshWindow()
            }
            await queryUsageHistory()
            return
        }

        historyRefreshPending = true
        guard historyRefreshWindowTask == nil else {
            return
        }
        startHistoryRefreshWindow()
        guard isHistoryPresentationVisible else { return }
        historyRefreshPending = false
        await queryUsageHistory()
    }

    package func historyPresentationDidAppear() {
        historyPresentationConsumerCount += 1
        guard historyPresentationConsumerCount == 1 else { return }
        refreshGitLines(maximumAge: Self.gitLinesPopoverRefreshAge)
        rescheduleHistoryRefreshForPresentationVisibility()
    }

    package func historyPresentationDidDisappear() {
        guard historyPresentationConsumerCount > 0 else { return }
        historyPresentationConsumerCount -= 1
        guard historyPresentationConsumerCount == 0 else { return }
        rescheduleHistoryRefreshForPresentationVisibility()
    }

    func rescheduleHistoryRefreshForPresentationVisibility() {
        cancelHistoryRefreshWindow()
        guard historyRefreshPending else { return }
        startHistoryRefreshWindow()
        guard isHistoryPresentationVisible else { return }
        historyRefreshPending = false
        Task { @MainActor [weak self] in
            await self?.queryUsageHistory()
        }
    }

    func cancelHistoryRefreshWindow() {
        historyRefreshWindowGeneration &+= 1
        historyRefreshWindowTask?.cancel()
        historyRefreshWindowTask = nil
    }

    func startHistoryRefreshWindow() {
        historyRefreshWindowGeneration &+= 1
        let generation = historyRefreshWindowGeneration
        historyRefreshWindowTask?.cancel()
        let clock = historyRefreshClock
        let interval = isHistoryPresentationVisible
            ? visibleHistoryRefreshInterval
            : hiddenHistoryRefreshInterval
        historyRefreshWindowTask = Task { @MainActor [weak self] in
            do {
                try await clock.sleep(for: interval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.historyRefreshWindowElapsed(generation: generation)
        }
    }

    func historyRefreshWindowElapsed(generation: UInt64) async {
        guard generation == historyRefreshWindowGeneration else { return }
        historyRefreshWindowTask = nil
        guard historyRefreshPending else { return }
        historyRefreshPending = false
        startHistoryRefreshWindow()
        await queryUsageHistory()
    }

    nonisolated static let projectLogger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "project-detail")

    /// The popover shows today and the six days before it, so only these ranges are queried.
    static let popoverHistoryRanges: [UsageHistoryRange] = [.today, .sevenDays]

    func queryUsageHistory() async {
        guard preferences.historicalImportApproved, isReadyForSources else { return }
        let generation = lifecycleGeneration
        let tokenScope = state.selectedTokenScope
        let cachedSnapshots = state.historyState.snapshots
        historyQueryGeneration &+= 1
        let queryID = historyQueryGeneration
        if cachedSnapshots == nil {
            var next = state
            next.historyState = .loading
            commitState(next)
        }

        let queryService = self.queryService
        let ledger = self.ledger
        let requestedAt = now()
        let calendar = self.calendar
        let tracksProjects = projectTrackingEnabled
        let task = Task<Result<AppHistoryQueryResult, Error>, Never> {
            do {
                let snapshots = try await queryService.history(
                    ranges: Self.popoverHistoryRanges,
                    now: requestedAt,
                    calendar: calendar,
                    provider: nil,
                    tokenScope: tokenScope
                )
                let allTokenToday = tokenScope == .all ? snapshots[.today] : try await queryService.history(
                    range: .today, now: requestedAt, calendar: calendar,
                    provider: nil, tokenScope: .all
                )
                // Read with the same instant and calendar as the blocks it is split against. A failed read only
                // hides the project split; it never fails the day.
                var projectUsage: ProjectUsageSnapshot?
                if tracksProjects, let week = snapshots[.sevenDays] {
                    do {
                        projectUsage = try await ledger.projectUsage(in: week.currentInterval, tokenScope: tokenScope)
                    } catch {
                        Self.projectLogger.error(
                            "Project detail read failed: \(String(describing: type(of: error)), privacy: .public)"
                        )
                    }
                }
                var agentActivityCounted: Bool?
                do {
                    agentActivityCounted = try await ledger.hasCountedAgentActivity()
                } catch {
                    Self.projectLogger.error(
                        "Agent activity coverage read failed: \(String(describing: type(of: error)), privacy: .public)"
                    )
                }
                return .success(AppHistoryQueryResult(
                    snapshots: snapshots,
                    allTokenToday: allTokenToday,
                    projectUsage: projectUsage,
                    agentActivityCounted: agentActivityCounted,
                    workload: await Self.queryWorkloadHistory(queryService, now: requestedAt, calendar: calendar),
                    insights: await Self.queryInsightHistory(queryService, now: requestedAt, calendar: calendar)
                ))
            } catch {
                return .failure(error)
            }
        }
        inFlightHistoryQueries[queryID] = task
        let result = await task.value
        inFlightHistoryQueries[queryID] = nil

        guard readyGeneration == generation,
              accepts(generation),
              historyQueryGeneration == queryID,
              state.selectedTokenScope == tokenScope else { return }
        var next = state
        switch result {
        case let .success(result):
            next.historyState = .loaded(result.snapshots)
            next.allTokenTodaySnapshot = result.allTokenToday
            next.projectDetail = projectTrackingEnabled && tracksProjects ? .on(result.projectUsage) : next.projectDetail
            next.agentActivityCounted = result.agentActivityCounted ?? next.agentActivityCounted
            next.insightHistory = result.insights ?? next.insightHistory
        case let .failure(error):
            if let cachedSnapshots {
                next.historyState = .loaded(cachedSnapshots)
            } else {
                next.historyState = .failed(message: Self.errorDescription(error))
            }
        }
        commitState(next)
        refreshGitLines(maximumAge: Self.gitLinesHistoryRefreshAge)
        if case let .success(result) = result {
            await workload.historyDidLoad(result.workload, calendar: calendar)
        }
        await reconcileDiscordPresence()
    }

    func retryUsageHistory() async {
        await queryUsageHistory()
    }

    func requestSummary(
        period: CalendarPeriod
    ) async -> (UInt64, Result<UsageSummary, Error>) {
        queryGeneration &+= 1
        let queryID = queryGeneration
        let queryService = self.queryService
        let requestedAt = now()
        let calendar = self.calendar
        let tokenScope = state.selectedTokenScope
        let task = Task<Result<UsageSummary, Error>, Never> {
            do {
                return .success(try await queryService.summary(
                    period: period,
                    now: requestedAt,
                    calendar: calendar,
                    tokenScope: tokenScope
                ))
            } catch {
                return .failure(error)
            }
        }
        inFlightQueries[queryID] = task
        let result = await task.value
        inFlightQueries[queryID] = nil
        return (queryID, result)
    }

    func makePresentation(
        summary: UsageSummary,
        state: AppPublishedState
    ) -> MenuPresentation {
        return MenuPresentation(
            summary: summary,
            displayMetric: state.selectedDisplayMetric,
            displayCurrency: state.selectedDisplayCurrency
        )
    }

    func discoveredFileCount(under root: URL, provider: Provider) async throws -> Int {
        let discovery = self.discovery
        return try await Task.detached(priority: .utility) {
            try discovery.jsonlFiles(under: root).filter { provider.isSessionLog($0, in: root) }.count
        }.value
    }

    func activeRoots() -> [Provider: URL] {
        Dictionary(uniqueKeysWithValues: activeGrants.map { ($0.key, $0.value.root) })
    }

    func closeActiveGrants() {
        for grant in activeGrants.values { grant.close() }
        activeGrants.removeAll()
    }

    func accepts(_ generation: UInt64) -> Bool {
        lifecycleGeneration == generation
            && state.lifecycle != .shuttingDown
            && state.lifecycle != .stopped
            && !Task.isCancelled
    }

    func publishWarning(_ issue: TokenboardHealth.Issue, message: String) {
        var next = state
        next.sourceHealth = warningHealth(issue: issue, message: message)
        commitState(next)
    }

    func warningHealth(
        issue: TokenboardHealth.Issue,
        message: String
    ) -> [Provider: SourceHealth] {
        Dictionary(uniqueKeysWithValues: activeGrants.keys.map {
            ($0, SourceHealth.warning(issue: issue, message: message))
        })
    }

    static func isWarning(_ health: SourceHealth) -> Bool {
        switch health {
        case .notGranted, .warning:
            true
        case .indexing, .healthy:
            false
        }
    }

    package static func errorDescription(_ error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return String(describing: error)
    }

    func healthIssue(
        for diagnostics: ProviderIngestionDiagnostics?
    ) -> TokenboardHealth.Issue {
        guard let diagnostics else { return .unknownFormats }
        let priority: [ScanOutcome.Attention] = [
            .unsafeSource,
            .oversizedRecord,
            .truncated,
            .replaced,
            .missingStableIdentity
        ]
        for attention in priority where diagnostics.attention.contains(attention) {
            return healthIssue(for: attention)
        }
        return .unknownFormats
    }

    private func healthIssue(for attention: ScanOutcome.Attention) -> TokenboardHealth.Issue {
        switch attention {
        case .unsafeSource: .unsafeSource
        case .oversizedRecord: .oversizedRecord
        case .truncated: .truncatedLog
        case .replaced: .replacedLog
        case .missingStableIdentity: .missingStableIdentity
        }
    }
}
