import Foundation
import XCTest
@testable import TokenboardAppLogic
import TokenboardCore

@MainActor
final class AppModelTests: XCTestCase {
    func testTokenScopeRefreshesUsageWithoutScanningAndKeepsDailyExtras() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()
        let dailyTotal = setup.model.todayTokenTotal(at: setup.model.now())
        let discord = setup.model.discordPresencePreview
        await setup.model.select(tokenScope: .output)
        let historyUpdated = await waitUntil {
            setup.model.historyState.snapshots?[.sevenDays]?.tokenScope == .output
        }
        XCTAssertTrue(historyUpdated)
        XCTAssertEqual(setup.preferences.selectedTokenScope, .output)
        XCTAssertEqual(setup.model.presentation?.tokenTotal, 21)
        XCTAssertEqual(setup.model.presentation?.apiValueTitle, "≈ $0.25 output API equivalent")
        XCTAssertEqual(setup.model.historyState.snapshots?[.today]?.breakdown.tokenTotal, 21)
        XCTAssertEqual(setup.model.todayTokenTotal(at: setup.model.now()), dailyTotal)
        XCTAssertEqual(setup.model.discordPresencePreview, discord)
        let counts = await setup.coordinator.counts()
        XCTAssertEqual(counts, [1, 0])
        await setup.model.shutdown()
    }

    // MARK: Lines from git

    func testStartupEnablesGitCountingBeforeTheFirstScanAndReadsTheInsightDaysPlusOne() async throws {
        let git = FakeGitLines(events: OrderedRecorder())
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), gitLines: git)
        defer { setup.cleanup() }

        await setup.model.start()
        await setup.model.gitLinesReadTask?.value

        XCTAssertTrue(setup.model.gitLineCountingEnabled)
        XCTAssertEqual(Array(git.events.snapshot.prefix(1)), ["git.enabled.true"])
        let reads = await git.reads
        XCTAssertEqual(reads.count, 1)
        let expectedStart = AppModel.gitLinesWindowStart(now: setup.model.now(), calendar: setup.model.calendar)
        XCTAssertEqual(reads.first, expectedStart)
        XCTAssertEqual(
            setup.model.calendar.dateComponents([.day], from: expectedStart, to: setup.model.now()).day, 41,
            "the 41 days Insights compares, plus one of margin"
        )
        guard case .counted = setup.model.state.gitLines else {
            return XCTFail("expected a count, got \(setup.model.state.gitLines)")
        }
        await setup.model.shutdown()
    }

    func testHistoryRefreshReadsGitAtMostEveryFiveMinutesAndThePopoverAfterOne() async throws {
        let git = FakeGitLines(events: OrderedRecorder())
        let clock = TestNow(Date(timeIntervalSince1970: 1_775_000_000))
        let setup = try makeSetup(
            approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), gitLines: git, now: { clock.value }
        )
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.model.gitLinesReadTask?.value

        clock.advance(by: 59)
        setup.model.historyPresentationDidAppear()
        await setup.model.queryUsageHistory()
        await setup.model.gitLinesReadTask?.value
        var reads = await git.reads.count
        XCTAssertEqual(reads, 1, "younger than a minute: neither the popover nor history reads")
        setup.model.historyPresentationDidDisappear()

        clock.advance(by: 2)
        setup.model.historyPresentationDidAppear()
        await setup.model.gitLinesReadTask?.value
        reads = await git.reads.count
        XCTAssertEqual(reads, 2, "the popover opens with data older than a minute")
        setup.model.historyPresentationDidDisappear()

        clock.advance(by: 240)
        await setup.model.queryUsageHistory()
        await setup.model.gitLinesReadTask?.value
        reads = await git.reads.count
        XCTAssertEqual(reads, 2, "history refreshes read git at most every five minutes")

        clock.advance(by: 61)
        await setup.model.queryUsageHistory()
        await setup.model.gitLinesReadTask?.value
        reads = await git.reads.count
        XCTAssertEqual(reads, 3)
        await setup.model.shutdown()
    }

    func testADayOrZoneChangeReadsGitAtOnce() async throws {
        let git = FakeGitLines(events: OrderedRecorder())
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), gitLines: git)
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.model.gitLinesReadTask?.value

        var updated = setup.model.calendar
        updated.timeZone = TimeZone(identifier: "America/New_York")!
        await setup.model.refreshForCalendarChange(updated)
        await setup.model.gitLinesReadTask?.value

        let reads = await git.reads
        XCTAssertEqual(reads.count, 2)
        XCTAssertEqual(reads.last, AppModel.gitLinesWindowStart(now: setup.model.now(), calendar: updated))
        await setup.model.shutdown()
    }

    func testAFailedReadKeepsTheLastGoodLinesAndUnavailableGitIsShown() async throws {
        let git = FakeGitLines(events: OrderedRecorder())
        let clock = TestNow(Date(timeIntervalSince1970: 1_775_000_000))
        let setup = try makeSetup(
            approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), gitLines: git, now: { clock.value }
        )
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.model.gitLinesReadTask?.value
        let good = setup.model.state.gitLines

        await git.setNextResult(.failed)
        clock.advance(by: 301)
        await setup.model.queryUsageHistory()
        await setup.model.gitLinesReadTask?.value
        XCTAssertEqual(setup.model.state.gitLines, good)

        await git.setNextResult(.unavailable)
        setup.model.refreshGitLines(maximumAge: 0)
        await setup.model.gitLinesReadTask?.value
        XCTAssertEqual(setup.model.state.gitLines, .unavailable)
        await setup.model.shutdown()
    }

    func testTurningGitCountingOffStopsReadingAndDeletesTheRootsThenOnRediscovers() async throws {
        let git = FakeGitLines(events: OrderedRecorder())
        let clock = TestNow(Date(timeIntervalSince1970: 1_775_000_000))
        let setup = try makeSetup(
            approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), gitLines: git, now: { clock.value }
        )
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.model.gitLinesReadTask?.value

        await setup.model.setGitLineCounting(false)

        XCTAssertFalse(setup.preferences.gitLineCountingEnabled)
        XCTAssertEqual(setup.model.state.gitLines, .off)
        XCTAssertEqual(git.events.snapshot.last, "git.enabled.false")
        XCTAssertEqual(setup.projectEvents.snapshot.last, "ledger.deleteRepositoryRoots",
                       "deleted only after the service stopped")
        clock.advance(by: 3_600)
        await setup.model.refreshForCalendarChange(setup.model.calendar)
        setup.model.historyPresentationDidAppear()
        XCTAssertNil(setup.model.gitLinesReadTask)
        var reads = await git.reads.count
        XCTAssertEqual(reads, 1, "no git runs while off")
        setup.model.historyPresentationDidDisappear()

        await setup.model.setGitLineCounting(true)
        await setup.model.gitLinesReadTask?.value

        XCTAssertTrue(setup.preferences.gitLineCountingEnabled)
        XCTAssertEqual(git.events.snapshot.last, "git.enabled.true")
        let events = setup.projectEvents.snapshot
        let marked = try XCTUnwrap(events.lastIndex(of: "ledger.markRepositoryDiscoveryPending"))
        let refreshed = try XCTUnwrap(events.lastIndex(of: "coordinator.refresh"))
        XCTAssertLessThan(marked, refreshed, "history is marked before the import that discovers it")
        reads = await git.reads.count
        XCTAssertGreaterThanOrEqual(reads, 2)
        await setup.model.shutdown()
    }

    func testStartupWithGitCountingOffDeletesRootsARestoredBackupBroughtBack() async throws {
        let git = FakeGitLines(events: OrderedRecorder())
        let setup = try makeSetup(
            approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), gitLines: git, gitLineCounting: false
        )
        defer { setup.cleanup() }
        await setup.ledger.storeRepositoryRoots()

        await setup.model.start()

        XCTAssertEqual(setup.model.state.gitLines, .off)
        XCTAssertTrue(setup.projectEvents.snapshot.contains("ledger.deleteRepositoryRoots"))
        let reads = await git.reads.count
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(git.events.snapshot, ["git.enabled.false"])
        await setup.model.shutdown()
    }

    func testGitLinesNeverReachTheDiscordActivity() async throws {
        let git = FakeGitLines(events: OrderedRecorder())
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), gitLines: git)
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.model.gitLinesReadTask?.value
        let before = setup.model.discordPresencePreview

        await git.setNextResult(.counted(GitLineSnapshot(
            readAt: setup.model.now(),
            since: .distantPast,
            repositories: ["/synthetic/alpha": [GitCommit(
                hash: String(repeating: "a", count: 40),
                authorTime: Int64(setup.model.now().timeIntervalSince1970),
                linesAdded: 9_999,
                linesRemoved: 8_888,
                changeSignature: "a"
            )]]
        )))
        setup.model.refreshGitLines(maximumAge: 0)
        await setup.model.gitLinesReadTask?.value

        XCTAssertEqual(setup.model.discordPresencePreview, before)
        let text = "\(setup.model.discordPresencePreview)"
        XCTAssertFalse(text.contains("9999") || text.contains("9,999") || text.contains("10K") || text.contains("repo"))
        await setup.model.shutdown()
    }

    // MARK: Project tracking

    func testProjectTrackingIsOffUntilEnabledAndStartupTellsTheScannerFirst() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }

        await setup.model.start()

        XCTAssertFalse(setup.model.projectTrackingEnabled)
        XCTAssertEqual(setup.model.state.projectDetail, .off)
        XCTAssertEqual(setup.projectEvents.snapshot, [
            "ledger.hasProjectDetail", "coordinator.projectDetail.false", "coordinator.start",
        ])
        await setup.model.shutdown()
    }

    func testEnablingProjectTrackingPersistsBackfillsWithAFullInventoryAndReadsProjects() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()

        await setup.model.setProjectTracking(true)

        XCTAssertTrue(setup.preferences.projectTrackingEnabled)
        XCTAssertTrue(setup.model.projectTrackingEnabled)
        XCTAssertEqual(setup.projectEvents.snapshot, [
            "ledger.hasProjectDetail", "coordinator.projectDetail.false", "coordinator.start",
            "coordinator.projectDetail.true", "coordinator.refresh", "ledger.projectUsage.all",
        ])
        guard case let .on(usage?) = setup.model.state.projectDetail else {
            return XCTFail("project detail was not read: \(setup.model.state.projectDetail)")
        }
        XCTAssertEqual(usage.labels.values.sorted(), ["alpha"])
        await setup.model.shutdown()
    }

    func testARelaunchWithTrackingOnResumesCollectionBeforeTheFirstScan() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), projectTracking: true)
        defer { setup.cleanup() }

        await setup.model.start()

        XCTAssertEqual(Array(setup.projectEvents.snapshot.prefix(2)), ["coordinator.projectDetail.true", "coordinator.start"])
        XCTAssertTrue(setup.projectEvents.snapshot.contains("ledger.projectUsage.all"))
        await setup.model.shutdown()
    }

    func testTurningTrackingOffKeepsDetailAndDeleteStopsCollectionBeforeDeleting() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), projectTracking: true)
        defer { setup.cleanup() }
        await setup.model.start()

        await setup.model.setProjectTracking(false)
        XCTAssertFalse(setup.preferences.projectTrackingEnabled)
        XCTAssertEqual(setup.model.state.projectDetail, .off)
        XCTAssertFalse(setup.projectEvents.snapshot.contains("ledger.deleteProjectDetail"))

        await setup.model.setProjectTracking(true)
        let deleted = await setup.model.deleteProjectDetail()

        XCTAssertTrue(deleted)
        XCTAssertFalse(setup.preferences.projectTrackingEnabled)
        XCTAssertFalse(setup.model.projectTrackingEnabled)
        XCTAssertEqual(setup.model.state.projectDetail, .off)
        XCTAssertEqual(Array(setup.projectEvents.snapshot.suffix(2)), [
            "coordinator.projectDetail.false", "ledger.deleteProjectDetail",
        ])
        await setup.model.shutdown()
    }

    func testStartupWithTrackingOffDeletesDetailARestoredBackupBroughtBack() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.ledger.storeProjectDetail()

        await setup.model.start()

        XCTAssertEqual(Array(setup.projectEvents.snapshot.prefix(4)), [
            "ledger.hasProjectDetail", "ledger.deleteProjectDetail",
            "coordinator.projectDetail.false", "coordinator.start",
        ])
        let remaining = await setup.ledger.isProjectDetailStored()
        XCTAssertFalse(remaining)
        await setup.model.shutdown()
    }

    func testStartupWithTrackingOnKeepsDetail() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), projectTracking: true)
        defer { setup.cleanup() }
        await setup.ledger.storeProjectDetail()

        await setup.model.start()

        XCTAssertFalse(setup.projectEvents.snapshot.contains("ledger.deleteProjectDetail"))
        XCTAssertFalse(setup.projectEvents.snapshot.contains("ledger.hasProjectDetail"))
        await setup.model.shutdown()
    }

    func testHistoryCarriesWhetherAnyAgentActivityWasEverCounted() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.ledger.setCountedAgentActivity(false)

        await setup.model.start()
        XCTAssertFalse(setup.model.state.agentActivityCounted)

        await setup.ledger.setCountedAgentActivity(true)
        await setup.model.queryUsageHistory()
        XCTAssertTrue(setup.model.state.agentActivityCounted)
        await setup.model.shutdown()
    }

    func testProjectTrackingCannotChangeAfterShutdown() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.model.shutdown()

        await setup.model.setProjectTracking(true)
        let deleted = await setup.model.deleteProjectDetail()

        XCTAssertFalse(setup.preferences.projectTrackingEnabled)
        XCTAssertFalse(deleted)
        XCTAssertFalse(setup.projectEvents.snapshot.contains("ledger.deleteProjectDetail"))
    }

    func testFailedScopeChangeShowsFailureAndCanRetryWithoutOldTotals() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.query.failSummary(scope: .output)
        await setup.model.select(tokenScope: .output)
        XCTAssertNil(setup.model.presentation)
        XCTAssertEqual(WorkdayPopoverPresentation.contentKind(state: setup.model.state), .failed)
        await setup.query.failSummary(scope: nil)
        await setup.model.queryUsagePresentations()
        XCTAssertEqual(setup.model.presentation?.tokenTotal, 21)
        XCTAssertNil(setup.model.state.summaryError)
        await setup.model.shutdown()
    }

    func testLateSummaryCannotOverwriteNewTokenScope() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.query.holdSummary(scope: .input)
        let input = Task { await setup.model.select(tokenScope: .input) }
        let isHeld = await waitUntil { await setup.query.hasHeldSummary() }
        XCTAssertTrue(isHeld)
        await setup.model.select(tokenScope: .output)
        await setup.query.resumeSummary()
        await input.value
        XCTAssertEqual(setup.model.selectedTokenScope, .output)
        XCTAssertEqual(setup.model.presentation?.tokenTotal, 21)
        XCTAssertEqual(setup.model.historyState.snapshots?[.today]?.tokenScope, .output)
        await setup.model.shutdown()
    }

    func testStartupRunsIntegrityAndBundledCatalogBeforeInboxGrantsScanAndQuery() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }

        await setup.model.start()
        await setup.model.start()

        XCTAssertEqual(setup.recorder.snapshot, [
            "ledger.migrate", "ledger.integrity", "ledger.latestCatalog",
            "ledger.applyCatalog", "inbox.start",
            "grant.resolve.claude_code", "grant.start.claude_code",
            "grant.resolve.codex", "grant.start.codex",
            "coordinator.start", "query.today"
        ])
        XCTAssertFalse(setup.model.onboardingRequired)
        XCTAssertEqual(setup.model.presentation?.tokenTitle, "321 tokens")
    }

    func testStartupScansTheOneActiveGrantWhenPreviouslyApproved() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: [.claudeCode])
        defer { setup.cleanup() }

        await setup.model.start()

        XCTAssertFalse(setup.model.onboardingRequired)
        let counts = await setup.coordinator.counts()
        XCTAssertEqual(counts, [1, 0])
        XCTAssertEqual(setup.model.presentation?.tokenTitle, "321 tokens")
        XCTAssertEqual(setup.model.presentation?.statusTitle, "321")
        XCTAssertEqual(setup.access.startCount, 1)
        XCTAssertEqual(setup.access.stopCount, 0)

        await setup.model.shutdown()
        XCTAssertEqual(setup.access.stopCount, 1)
    }

    func testStartupUpgradesAnOlderBundledRepositoryCatalog() async throws {
        let bundledData = try bundledCatalogData()
        let olderBundledData = try catalogData(
            basedOn: bundledData,
            catalogID: "older-bundled-catalog",
            generatedAt: "2026-08-07T00:00:00Z",
            originKind: "tokenboard_repository"
        )
        let setup = try makeSetup(
            approved: false,
            grantedProviders: [],
            existingCatalogData: olderBundledData
        )
        defer { setup.cleanup() }

        await setup.model.start()

        let currentData = await setup.ledger.currentCatalogData()
        let appliedData = try XCTUnwrap(currentData)
        let applied = try PricingCatalogValidator().validate(PricingCatalogLoader().load(appliedData))
        let bundled = try PricingCatalogValidator().validate(PricingCatalogLoader().load(bundledData))
        XCTAssertEqual(applied.catalogID, bundled.catalogID)
        XCTAssertTrue(setup.recorder.snapshot.contains("ledger.applyCatalog"))
    }

    func testStartupPreservesAnAgentManagedCatalogWhenBundledCatalogIsNewer() async throws {
        let agentData = try catalogData(
            basedOn: bundledCatalogData(),
            catalogID: "agent-managed-catalog",
            generatedAt: "2026-08-07T00:00:00Z",
            originKind: "web_research"
        )
        let setup = try makeSetup(
            approved: false,
            grantedProviders: [],
            existingCatalogData: agentData
        )
        defer { setup.cleanup() }

        await setup.model.start()

        let currentData = await setup.ledger.currentCatalogData()
        let appliedData = try XCTUnwrap(currentData)
        let applied = try PricingCatalogValidator().validate(PricingCatalogLoader().load(appliedData))
        XCTAssertEqual(applied.catalogID, "agent-managed-catalog")
        XCTAssertFalse(setup.recorder.snapshot.contains("ledger.applyCatalog"))
    }

    func testExplicitImportHoldsBothScopesAndSelectionsNeverRescan() async throws {
        let setup = try makeSetup(approved: false, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }

        await setup.model.start()
        var counts = await setup.coordinator.counts()
        XCTAssertEqual(counts, [0, 0])
        XCTAssertFalse(setup.preferences.historicalImportApproved)
        XCTAssertEqual(setup.access.startCount, 2)
        XCTAssertEqual(setup.access.stopCount, 0)

        await setup.model.startHistoricalImport()
        XCTAssertTrue(setup.preferences.historicalImportApproved)
        counts = await setup.coordinator.counts()
        XCTAssertEqual(counts, [1, 0])
        XCTAssertEqual(setup.access.stopCount, 0)

        setup.model.select(menuBarValue: .apiValue)
        XCTAssertEqual(setup.preferences.menuBarValue, .apiValue)
        counts = await setup.coordinator.counts()
        XCTAssertEqual(counts, [1, 0])
        XCTAssertEqual(setup.model.presentation?.statusTitle, "$1.25")

        let queriesBeforeCurrencySelection = setup.recorder.snapshot.filter {
            $0.hasPrefix("query.")
        }.count
        setup.model.select(displayCurrency: .eur)
        XCTAssertEqual(setup.preferences.selectedDisplayCurrency, .eur)
        XCTAssertEqual(setup.model.state.selectedDisplayCurrency, .eur)
        XCTAssertEqual(setup.model.presentation?.statusTitle, "€1.00")
        XCTAssertEqual(
            setup.recorder.snapshot.filter { $0.hasPrefix("query.") }.count,
            queriesBeforeCurrencySelection
        )

        await setup.model.refresh()
        counts = await setup.coordinator.counts()
        XCTAssertEqual(counts, [1, 1])

        await setup.model.shutdown()
        XCTAssertEqual(setup.access.startCount, 2)
        XCTAssertEqual(setup.access.stopCount, 2)
    }

    func testWorkPatternHistoryBackfillUsesDedicatedCoordinatorPathAndRefreshesHistory() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()
        let rangesBefore = await setup.query.queriedHistoryRanges()

        await setup.model.backfillWorkPatternHistory()

        let backfillCount = await setup.coordinator.backfillCount
        let coordinatorCounts = await setup.coordinator.counts()
        let queriedRanges = await setup.query.queriedHistoryRanges()
        XCTAssertEqual(backfillCount, 1)
        XCTAssertEqual(coordinatorCounts, [1, 0])
        XCTAssertEqual(
            queriedRanges,
            rangesBefore + AppModel.popoverHistoryRanges
        )
        XCTAssertTrue(setup.recorder.snapshot.contains("coordinator.backfill"))
        XCTAssertFalse(setup.model.state.isImporting)
    }

    func testWorkPatternHistoryBackfillPublishesDedicatedProgressUntilCompletion() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()
        await setup.coordinator.suspendNextBackfill()

        let backfill = Task { @MainActor in
            await setup.model.backfillWorkPatternHistory()
        }
        await setup.coordinator.waitUntilBackfillStarts()

        XCTAssertTrue(setup.model.isBackfillingWorkPatternHistory)
        XCTAssertTrue(setup.model.state.isImporting)

        await setup.coordinator.resumeBackfill()
        await backfill.value
        XCTAssertFalse(setup.model.isBackfillingWorkPatternHistory)
        XCTAssertFalse(setup.model.state.isImporting)
    }

    func testUnavailableDisplayCurrencyCannotBeSelectedOrPersisted() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: [.codex])
        defer { setup.cleanup() }
        await setup.model.start()

        setup.model.select(displayCurrency: .jpy)

        XCTAssertEqual(setup.model.selectedDisplayCurrency, .usd)
        XCTAssertEqual(setup.preferences.selectedDisplayCurrency, .usd)

        setup.model.select(displayCurrency: .eur)

        XCTAssertEqual(setup.model.selectedDisplayCurrency, .eur)
        XCTAssertEqual(setup.preferences.selectedDisplayCurrency, .eur)
    }

    func testImportCachesOnlyTheRangesThePopoverShows() async throws {
        let setup = try makeSetup(approved: false, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }

        await setup.model.start()
        XCTAssertEqual(setup.model.historyState, .idle)

        await setup.model.startHistoricalImport()

        let queriedRanges = await setup.query.queriedHistoryRanges()
        XCTAssertEqual(queriedRanges, [.today, .sevenDays])
        guard case let .loaded(snapshots) = setup.model.historyState else {
            return XCTFail("expected cached history snapshots")
        }
        XCTAssertEqual(Set(snapshots.keys), [.today, .sevenDays])

        setup.model.select(menuBarValue: .tokens)
        let rangesAfterSelection = await setup.query.queriedHistoryRanges()
        XCTAssertEqual(rangesAfterSelection, queriedRanges)
    }

    func testHiddenIncrementalUpdatesWaitForTheFiveMinuteSafetyRefresh() async throws {
        XCTAssertEqual(AppModel.productionVisibleHistoryRefreshInterval, .seconds(60))
        XCTAssertEqual(AppModel.productionHiddenHistoryRefreshInterval, .seconds(5 * 60))
        let clock = ManualHistoryRefreshClock()
        let setup = try makeSetup(
            approved: true,
            grantedProviders: Set([Provider.claudeCode, .codex]),
            historyRefreshClock: clock
        )
        defer { setup.cleanup() }
        await setup.model.start()
        let initialRanges = await setup.query.queriedHistoryRanges()
        XCTAssertEqual(initialRanges, AppModel.popoverHistoryRanges)
        let initialTimerCount = await clock.requestCount
        XCTAssertEqual(initialTimerCount, 0)

        await setup.model.receiveIngestionResult(
            incrementalResult(sequence: 2),
            generation: setup.model.lifecycleGeneration
        )
        await setup.model.receiveIngestionResult(
            incrementalResult(sequence: 3),
            generation: setup.model.lifecycleGeneration
        )

        let safetyRefreshScheduled = await waitUntil {
            await clock.requestCount == 1
        }
        XCTAssertTrue(safetyRefreshScheduled)
        let hiddenRequestedDurations = await clock.requestedDurations
        XCTAssertEqual(
            hiddenRequestedDurations,
            [AppModel.productionHiddenHistoryRefreshInterval]
        )
        let deferredRanges = await setup.query.queriedHistoryRanges()
        XCTAssertEqual(
            deferredRanges,
            initialRanges,
            "hidden incremental updates must not recompute history before the safety deadline"
        )

        await clock.resumeNext()
        let safetyRefreshCompleted = await waitUntil {
            await setup.query.queriedHistoryRanges().count == initialRanges.count * 2
        }
        XCTAssertTrue(safetyRefreshCompleted)
        let cooldownStarted = await waitUntil {
            await clock.requestCount == 2
        }
        XCTAssertTrue(cooldownStarted)
        let hiddenCooldownDuration = await clock.lastRequestedDuration()
        XCTAssertEqual(
            hiddenCooldownDuration,
            AppModel.productionHiddenHistoryRefreshInterval
        )
        await clock.resumeNext()
        let refreshWindowBecameIdle = await waitUntil {
            setup.model.historyRefreshWindowTask == nil
        }
        XCTAssertTrue(refreshWindowBecameIdle)
    }

    func testVisibleIncrementalUpdatesRefreshImmediatelyThenCoalesceForOneMinute() async throws {
        let clock = ManualHistoryRefreshClock()
        let setup = try makeSetup(
            approved: true,
            grantedProviders: Set([Provider.claudeCode, .codex]),
            historyRefreshClock: clock
        )
        defer { setup.cleanup() }
        await setup.model.start()
        setup.model.historyPresentationDidAppear()
        let initialRanges = await setup.query.queriedHistoryRanges()

        await setup.model.receiveIngestionResult(
            incrementalResult(sequence: 2),
            generation: setup.model.lifecycleGeneration
        )

        let leadingRefreshCompleted = await waitUntil {
            await setup.query.queriedHistoryRanges().count == initialRanges.count * 2
        }
        XCTAssertTrue(leadingRefreshCompleted)
        let visibleWindowStarted = await waitUntil {
            await clock.requestCount == 1
        }
        XCTAssertTrue(visibleWindowStarted)
        let visibleRequestedDurations = await clock.requestedDurations
        XCTAssertEqual(
            visibleRequestedDurations,
            [AppModel.productionVisibleHistoryRefreshInterval]
        )

        await setup.model.receiveIngestionResult(
            incrementalResult(sequence: 3),
            generation: setup.model.lifecycleGeneration
        )
        let rangesDuringVisibleWindow = await setup.query.queriedHistoryRanges()
        XCTAssertEqual(
            rangesDuringVisibleWindow.count,
            initialRanges.count * 2,
            "visible incremental bursts must coalesce until the one-minute deadline"
        )

        await clock.resumeNext()
        let trailingRefreshCompleted = await waitUntil {
            await setup.query.queriedHistoryRanges().count == initialRanges.count * 3
        }
        XCTAssertTrue(trailingRefreshCompleted)
        let visibleCooldownDuration = await clock.lastRequestedDuration()
        XCTAssertEqual(visibleCooldownDuration, .seconds(60))
        await clock.resumeNext()
        let refreshWindowBecameIdle = await waitUntil {
            setup.model.historyRefreshWindowTask == nil
        }
        XCTAssertTrue(refreshWindowBecameIdle)
        setup.model.historyPresentationDidDisappear()
    }

    func testOpeningHistoryPresentationImmediatelyFlushesHiddenDirtyHistory() async throws {
        let clock = ManualHistoryRefreshClock()
        let setup = try makeSetup(
            approved: true,
            grantedProviders: Set([Provider.claudeCode, .codex]),
            historyRefreshClock: clock
        )
        defer { setup.cleanup() }
        await setup.model.start()
        let initialRanges = await setup.query.queriedHistoryRanges()

        await setup.model.receiveIngestionResult(
            incrementalResult(sequence: 2),
            generation: setup.model.lifecycleGeneration
        )
        let hiddenWindowStarted = await waitUntil {
            await clock.requestCount == 1
        }
        XCTAssertTrue(hiddenWindowStarted)
        let rangesBeforeOpening = await setup.query.queriedHistoryRanges()
        XCTAssertEqual(rangesBeforeOpening, initialRanges)

        setup.model.historyPresentationDidAppear()

        let openingRefreshCompleted = await waitUntil {
            await setup.query.queriedHistoryRanges().count == initialRanges.count * 2
        }
        XCTAssertTrue(openingRefreshCompleted)
        let visibleWindowStarted = await waitUntil {
            await clock.requestCount == 2
        }
        XCTAssertTrue(visibleWindowStarted)
        let openingRequestedDurations = await clock.requestedDurations
        XCTAssertEqual(
            openingRequestedDurations,
            [
                AppModel.productionHiddenHistoryRefreshInterval,
                AppModel.productionVisibleHistoryRefreshInterval,
            ]
        )

        // Release the cancelled hidden timer followed by the active visible timer.
        await clock.resumeNext()
        await clock.resumeNext()
        setup.model.historyPresentationDidDisappear()
    }

    func testCalendarChangeRequeriesToday() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.query.setHistoryTokenTotal(0)
        await setup.model.start()
        XCTAssertEqual(setup.model.todayTokenTotal(at: setup.model.now()), 0)

        await setup.query.setHistoryTokenTotal(100_000_000)
        var updatedCalendar = setup.model.calendar
        updatedCalendar.timeZone = TimeZone(identifier: "America/New_York")!
        await setup.model.refreshForCalendarChange(updatedCalendar)

        XCTAssertEqual(setup.model.calendar.timeZone.identifier, "America/New_York")
        XCTAssertEqual(setup.model.todayTokenTotal(at: setup.model.now()), 100_000_000)
    }

    func testSettingsObserversHearWhenSharingOnDiscordTurnsOnAndOff() async throws {
        let setup = try makeSetup(
            approved: true, grantedProviders: Set([Provider.claudeCode, .codex]), discordEnabled: true,
            discordConsentVersion: DiscordPresencePresentation.consentVersion
        )
        defer { setup.cleanup() }
        await setup.model.start()
        var heard: [Bool] = []
        setup.model.observeSettings { [model = setup.model] in
            if heard.last != model.discordPresenceEnabled { heard.append(model.discordPresenceEnabled) }
        }
        await setup.model.setDiscordPresenceEnabled(false)
        XCTAssertEqual(heard, [false])
        await setup.model.setDiscordPresenceEnabled(true)
        XCTAssertEqual(heard, [false, true])
    }

    func testDiscordPresenceIsOptInPublishesTodayAndClearsOnShutdown() async throws {
        let setup = try makeSetup(
            approved: true,
            grantedProviders: Set([Provider.claudeCode, .codex]),
            discordEnabled: true,
            discordConsentVersion: DiscordPresencePresentation.consentVersion
        )
        defer { setup.cleanup() }

        await setup.model.start()

        XCTAssertTrue(setup.model.discordPresenceEnabled)
        XCTAssertFalse(setup.model.discordPresenceRequiresConsent)
        XCTAssertEqual(setup.discordPresence.status, .connected)
        let initialActivities = await setup.discordClient.activities()
        XCTAssertEqual(initialActivities, [
            DiscordPresencePresentation.activity(
                tokenTotal: 321,
                estimatedFocusMinutes: nil
            )
        ])

        await setup.query.setHistoryTokenTotal(84)
        await setup.model.retryUsageHistory()

        let updatedActivities = await setup.discordClient.activities()
        XCTAssertEqual(updatedActivities.last, DiscordPresencePresentation.activity(
            tokenTotal: 84,
            estimatedFocusMinutes: nil
        ))

        await setup.model.shutdown()

        let clearCount = await setup.discordClient.recordedClearCount()
        let disconnectCount = await setup.discordClient.recordedDisconnectCount()
        XCTAssertEqual(clearCount, 1)
        XCTAssertEqual(disconnectCount, 1)
    }

    func testDiscordFirstEnablePersistsVersionedConsentAndDisableClears() async throws {
        let setup = try makeSetup(approved: true, grantedProviders: Set([Provider.claudeCode, .codex]))
        defer { setup.cleanup() }
        await setup.model.start()

        XCTAssertTrue(setup.model.discordPresenceRequiresConsent)
        await setup.model.confirmAndEnableDiscordPresence()

        XCTAssertTrue(setup.preferences.discordPresenceEnabled)
        XCTAssertEqual(
            setup.preferences.discordPresenceConsentVersion,
            DiscordPresencePresentation.consentVersion
        )
        XCTAssertEqual(setup.discordPresence.status, .connected)

        await setup.model.setDiscordPresenceEnabled(false)

        XCTAssertFalse(setup.model.discordPresenceEnabled)
        XCTAssertFalse(setup.preferences.discordPresenceEnabled)
        XCTAssertEqual(setup.discordPresence.status, .disabled)
        let clearCount = await setup.discordClient.recordedClearCount()
        XCTAssertEqual(clearCount, 1)
    }

    func testDiscordDoesNotPublishAfterTheSharedMetricChangesWithoutFreshConsent() async throws {
        let setup = try makeSetup(
            approved: true,
            grantedProviders: Set([Provider.claudeCode, .codex]),
            discordEnabled: true,
            discordConsentVersion: DiscordPresencePresentation.consentVersion - 1
        )
        defer { setup.cleanup() }

        await setup.model.start()

        XCTAssertFalse(setup.model.discordPresenceEnabled)
        XCTAssertFalse(setup.preferences.discordPresenceEnabled)
        XCTAssertTrue(setup.model.discordPresenceRequiresConsent)
        let activities = await setup.discordClient.activities()
        XCTAssertEqual(activities, [])
    }

    private func makeSetup(
        approved: Bool,
        grantedProviders: Set<Provider>,
        existingCatalogData: Data? = nil,
        discordEnabled: Bool = false,
        discordConsentVersion: Int = 0,
        calendar: Calendar = Calendar(identifier: .gregorian),
        companionSeed: UInt64? = nil,
        historyRefreshClock: any IngestionClock = ContinuousIngestionClock(),
        discordArtworkKeys: Set<String> = [],
        projectTracking: Bool = false,
        gitLines: (any AppGitLineReading)? = nil,
        gitLineCounting: Bool = true,
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_775_000_000) }
    ) throws -> ModelSetup {
        let suiteName = "AppModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        if let companionSeed {
            defaults.set(String(companionSeed), forKey: "companionSeed")
        }
        let preferences = AppPreferences(defaults: defaults)
        preferences.historicalImportApproved = approved
        preferences.discordPresenceEnabled = discordEnabled
        preferences.discordPresenceConsentVersion = discordConsentVersion
        preferences.projectTrackingEnabled = projectTracking
        preferences.gitLineCountingEnabled = gitLineCounting
        let recorder = OrderedRecorder()
        let projectEvents = OrderedRecorder()
        let access = RuntimeBookmarkAccess(recorder: recorder)
        for provider in grantedProviders {
            let marker = provider == .claudeCode ? Data([1]) : Data([2])
            defaults.set(marker, forKey: "sourceBookmark.\(provider.rawValue)")
            access.roots[marker] = URL(
                fileURLWithPath: "/tmp/tokenboard-\(suiteName)-\(provider.rawValue)",
                isDirectory: true
            )
        }
        let ledger = RuntimeLedger(recorder: recorder, appliedCatalog: existingCatalogData, projectEvents: projectEvents)
        let coordinator = RuntimeCoordinator(recorder: recorder, projectEvents: projectEvents)
        let query = RuntimeQuery(recorder: recorder)
        let discordClient = ModelDiscordPresenceClient()
        let discordPresence = DiscordPresenceCoordinator(
            configuration: DiscordApplicationConfiguration(
                applicationID: "123456789012345678"
            )!,
            client: discordClient
        )
        let model = AppModel(
            ledger: ledger,
            queryService: query,
            coordinator: coordinator,
            pricingInbox: RuntimePricingInbox(recorder: recorder),
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: access),
            preferences: preferences,
            bundledCatalogData: try bundledCatalogData(),
            applicationPaths: ApplicationPaths(
                root: URL(fileURLWithPath: "/tmp/\(suiteName)-support", isDirectory: true)
            ),
            discordPresence: discordPresence,
            gitLines: gitLines,
            now: now,
            calendar: calendar,
            historyRefreshClock: historyRefreshClock
        )
        return ModelSetup(
            model: model,
            ledger: ledger,
            query: query,
            preferences: preferences,
            coordinator: coordinator,
            discordPresence: discordPresence,
            discordClient: discordClient,
            access: access,
            recorder: recorder,
            projectEvents: projectEvents,
            defaults: defaults,
            suiteName: suiteName,
            cleanup: { defaults.removePersistentDomain(forName: suiteName) }
        )
    }

    private func bundledCatalogData() throws -> Data {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try Data(contentsOf: repository.appending(path: "Resources/tokenboard-pricing.json"))
    }

    private func catalogData(
        basedOn data: Data,
        catalogID: String,
        generatedAt: String,
        originKind: String
    ) throws -> Data {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        object["catalogID"] = catalogID
        object["generatedAt"] = generatedAt
        var origin = try XCTUnwrap(object["origin"] as? [String: Any])
        origin["kind"] = originKind
        if originKind == "web_research" {
            origin["url"] = "https://developers.openai.com/api/docs/pricing"
        }
        object["origin"] = origin
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func incrementalResult(sequence: UInt64) -> IngestionBatchResult {
        IngestionBatchResult(
            runID: 1,
            sequence: sequence,
            scope: .incremental,
            providers: [
                .codex: .success(discoveredFiles: 0, scannedFiles: 1)
            ]
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        condition: @escaping () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock().now.advanced(by: timeout)
        while ContinuousClock().now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }
}

private actor FakeGitLines: AppGitLineReading {
    nonisolated let events: OrderedRecorder
    private(set) var reads: [Date] = []
    private var nextResult: GitLineReadResult?

    init(events: OrderedRecorder) {
        self.events = events
    }

    func setNextResult(_ result: GitLineReadResult) { nextResult = result }

    func setEnabled(_ enabled: Bool) { events.append("git.enabled.\(enabled)") }

    func canDiscoverRepositories() -> Bool { true }

    func read(since: Date) -> GitLineReadResult {
        reads.append(since)
        defer { nextResult = nil }
        return nextResult ?? .counted(GitLineSnapshot(readAt: since, since: since, repositories: [:]))
    }
}

private final class TestNow: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date) { current = date }

    var value: Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private struct ModelSetup {
    let model: AppModel
    let ledger: RuntimeLedger
    let query: RuntimeQuery
    let preferences: AppPreferences
    let coordinator: RuntimeCoordinator
    let discordPresence: DiscordPresenceCoordinator
    let discordClient: ModelDiscordPresenceClient
    let access: RuntimeBookmarkAccess
    let recorder: OrderedRecorder
    /// Project-tracking calls and the scans around them, kept apart so startup-order assertions stay exact.
    let projectEvents: OrderedRecorder
    let defaults: UserDefaults
    let suiteName: String
    let cleanup: () -> Void
}

private actor ModelDiscordPresenceClient: DiscordPresenceClient {
    private var recordedActivities: [DiscordPresenceActivity] = []
    private var clears = 0
    private var disconnects = 0

    func connect(applicationID: String) {}

    func setActivity(_ activity: DiscordPresenceActivity?) {
        if let activity {
            recordedActivities.append(activity)
        } else {
            clears += 1
        }
    }

    func disconnect() {
        disconnects += 1
    }

    func activities() -> [DiscordPresenceActivity] { recordedActivities }
    func recordedClearCount() -> Int { clears }
    func recordedDisconnectCount() -> Int { disconnects }
}

private final class OrderedRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    var snapshot: [String] { lock.withLock { events } }
    func append(_ event: String) { lock.withLock { events.append(event) } }
}

private actor RuntimeLedger: AppLedgerRuntime {
    static let projectID = String(repeating: "a", count: 64)
    let recorder: OrderedRecorder
    let projectEvents: OrderedRecorder
    private var appliedCatalog: Data?

    init(recorder: OrderedRecorder, appliedCatalog: Data? = nil, projectEvents: OrderedRecorder = OrderedRecorder()) {
        self.recorder = recorder
        self.appliedCatalog = appliedCatalog
        self.projectEvents = projectEvents
    }

    func projectUsage(in interval: DateInterval, tokenScope: UsageTokenScope) -> ProjectUsageSnapshot {
        projectEvents.append("ledger.projectUsage.\(tokenScope.rawValue)")
        return ProjectUsageSnapshot(
            interval: interval,
            tokenScope: tokenScope,
            buckets: [ProjectTokenBucket(
                bucketStart: Int64(interval.start.timeIntervalSince1970) / 900 * 900,
                projectID: Self.projectID,
                attributionTokens: 40,
                scopedTokens: 40
            )],
            labels: [Self.projectID: "alpha"]
        )
    }

    private var storedProjectDetail = false
    func storeProjectDetail() { storedProjectDetail = true }
    func isProjectDetailStored() -> Bool { storedProjectDetail }

    private var countedAgentActivity = true
    func setCountedAgentActivity(_ value: Bool) { countedAgentActivity = value }
    func hasCountedAgentActivity() -> Bool { countedAgentActivity }

    func hasProjectDetail() -> Bool {
        projectEvents.append("ledger.hasProjectDetail")
        return storedProjectDetail
    }

    func deleteProjectDetail() {
        projectEvents.append("ledger.deleteProjectDetail")
        storedProjectDetail = false
    }

    private var storedRepositoryRoots = false
    func storeRepositoryRoots() { storedRepositoryRoots = true }
    func hasRepositoryRoots() -> Bool {
        projectEvents.append("ledger.hasRepositoryRoots")
        return storedRepositoryRoots
    }
    func deleteRepositoryRoots() {
        projectEvents.append("ledger.deleteRepositoryRoots")
        storedRepositoryRoots = false
    }
    func markRepositoryDiscoveryPending() {
        projectEvents.append("ledger.markRepositoryDiscoveryPending")
    }

    func migrate() { recorder.append("ledger.migrate") }
    func integrityCheck() { recorder.append("ledger.integrity") }
    func latestAppliedPricingCatalogJSON() -> Data? {
        recorder.append("ledger.latestCatalog")
        return appliedCatalog
    }
    func currentCatalogData() -> Data? { appliedCatalog }
    func applyPricingCatalog(
        _ catalog: ValidatedPricingCatalog,
        canonicalJSON: Data,
        origin: String,
        validationSummary: String
    ) {
        recorder.append("ledger.applyCatalog")
        appliedCatalog = canonicalJSON
    }
    func pricingSnapshot() -> PricingSnapshot {
        PricingSnapshot(catalogIDs: [], rates: [], aliases: [])
    }
    func usageRows(in interval: DateInterval?, calendar: Calendar) -> [DailyUsageRow] { [] }
    func skippedRecordCount() -> Int { 0 }
    func skippedRecordCountsByProvider() -> [Provider: Int] { [:] }
    func shutdown() { recorder.append("ledger.shutdown") }
}

private actor RuntimeQuery: AppUsageQuerying {
    let recorder: OrderedRecorder
    private var historyRanges: [UsageHistoryRange] = []
    private var historyTokenTotal: Int64 = 321
    private var failingScope: UsageTokenScope?
    func failSummary(scope: UsageTokenScope?) { failingScope = scope }
    private var heldScope: UsageTokenScope?
    private var heldSummary: CheckedContinuation<Void, Never>?
    func holdSummary(scope: UsageTokenScope) { heldScope = scope }
    func hasHeldSummary() -> Bool { heldSummary != nil }
    func resumeSummary() {
        heldScope = nil
        heldSummary?.resume()
        heldSummary = nil
    }
    init(recorder: OrderedRecorder) { self.recorder = recorder }

    func summary(period: CalendarPeriod, now: Date, calendar: Calendar, tokenScope: UsageTokenScope) async throws -> UsageSummary {
        recorder.append("query.\(period.rawValue)")
        if failingScope == tokenScope { throw AppUsageQueryError.historyUnavailable }
        if heldScope == tokenScope {
            await withCheckedContinuation { heldSummary = $0 }
        }
        return UsageSummary(
            period: period,
            tokenTotal: tokenScope == .all ? 321 : tokenScope == .input ? 300 : 21,
            knownAPIEquivalentUSD: Decimal(string: tokenScope == .all ? "1.25" : tokenScope == .input ? "1" : "0.25")!,
            unpricedTokens: 0,
            exchangeRates: ExchangeRateSnapshot(
                catalogID: "test",
                effectiveDate: "2026-08-07",
                verifiedAt: "2026-08-07",
                provenanceURL: URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!,
                rates: [.usd: 1, .eur: Decimal(string: "0.8")!]
            ),
            tokenScope: tokenScope
        )
    }

    func history(
        range: UsageHistoryRange,
        now: Date,
        calendar: Calendar,
        provider: Provider?,
        tokenScope: UsageTokenScope
    ) -> UsageHistorySnapshot {
        historyRanges.append(range)
        let selectedTotal = tokenScope == .all ? historyTokenTotal : tokenScope == .input ? max(0, historyTokenTotal - 21) : 21
        let interval = DateInterval(start: now, duration: 1)
        return UsageHistorySnapshot(
            range: range,
            provider: provider,
            currentInterval: interval,
            previousInterval: interval,
            points: [],
            comparison: UsageComparison(
                currentTokenTotal: selectedTotal,
                previousTokenTotal: 300,
                tokenDelta: selectedTotal - 300,
                percentChange: 7
            ),
            breakdown: UsageBreakdown(
                tokenTotal: selectedTotal,
                knownAPIEquivalentUSD: Decimal(string: tokenScope == .all ? "1.25" : tokenScope == .input ? "1" : "0.25")!,
                unpricedTokens: 0,
                exchangeRates: nil,
                providers: [],
                models: [],
                tokenTypes: []
            ),
            tokenScope: tokenScope
        )
    }

    func queriedHistoryRanges() -> [UsageHistoryRange] { historyRanges }
    func setHistoryTokenTotal(_ value: Int64) { historyTokenTotal = value }
}

private actor ManualHistoryRefreshClock: IngestionClock {
    private var continuations: [CheckedContinuation<Void, any Error>] = []
    private(set) var requestedDurations: [Duration] = []
    var requestCount: Int { requestedDurations.count }

    func sleep(for duration: Duration) async throws {
        requestedDurations.append(duration)
        try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func resumeNext() {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume()
    }

    func lastRequestedDuration() -> Duration? {
        requestedDurations.last
    }
}

private actor RuntimeCoordinator: AppIngestionCoordinating {
    let recorder: OrderedRecorder
    private(set) var startCount = 0
    private(set) var refreshCount = 0
    private(set) var backfillCount = 0
    private var runID: UInt64 = 0
    private var sequence: UInt64 = 0
    private var activeProviders: Set<Provider> = []
    private var shouldSuspendBackfill = false
    private var backfillStarted = false
    private var backfillContinuation: CheckedContinuation<Void, Never>?
    private var backfillStartWaiters: [CheckedContinuation<Void, Never>] = []

    let projectEvents: OrderedRecorder

    init(recorder: OrderedRecorder, projectEvents: OrderedRecorder = OrderedRecorder()) {
        self.recorder = recorder
        self.projectEvents = projectEvents
    }

    func setProjectDetailCollectionEnabled(_ enabled: Bool) {
        projectEvents.append("coordinator.projectDetail.\(enabled)")
    }

    func results() -> AsyncStream<IngestionBatchResult> {
        AsyncStream { _ in }
    }

    func start(roots: [Provider: URL]) -> IngestionBatchResult {
        projectEvents.append("coordinator.start")
        startCount += 1
        runID += 1
        sequence = 0
        recorder.append("coordinator.start")
        activeProviders = Set(roots.keys)
        return result()
    }
    func startMonitoring(roots: [Provider: URL]) -> IngestionBatchResult {
        start(roots: roots)
    }
    func refreshAll() -> IngestionBatchResult {
        projectEvents.append("coordinator.refresh")
        refreshCount += 1
        recorder.append("coordinator.refresh")
        return result()
    }
    func backfillActivityHistory() async -> IngestionBatchResult {
        backfillCount += 1
        recorder.append("coordinator.backfill")
        backfillStarted = true
        let waiters = backfillStartWaiters
        backfillStartWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if shouldSuspendBackfill {
            shouldSuspendBackfill = false
            await withCheckedContinuation { backfillContinuation = $0 }
        }
        return result(scope: .activityBackfill)
    }
    func backfillAgentActivity() -> IngestionBatchResult {
        recorder.append("coordinator.agentActivityBackfill")
        return result(scope: .agentActivityBackfill)
    }
    func discoverRepositories() -> IngestionBatchResult {
        projectEvents.append("coordinator.discoverRepositories")
        return result(scope: .repositoryDiscovery)
    }
    func replaceSource(
        _ provider: Provider,
        with root: URL,
        roots: [Provider: URL]
    ) -> IngestionBatchResult {
        start(roots: roots)
    }
    func revokeSource(_ provider: Provider, remainingRoots: [Provider: URL]) -> UInt64? {
        guard !remainingRoots.isEmpty else { return nil }
        runID += 1
        sequence = 0
        return runID
    }
    func stop() { recorder.append("coordinator.stop") }
    func counts() -> [Int] { [startCount, refreshCount] }
    func suspendNextBackfill() { shouldSuspendBackfill = true }
    func waitUntilBackfillStarts() async {
        guard !backfillStarted else { return }
        await withCheckedContinuation { backfillStartWaiters.append($0) }
    }
    func resumeBackfill() {
        backfillContinuation?.resume()
        backfillContinuation = nil
    }

    private func result(scope: IngestionBatchScope = .inventory) -> IngestionBatchResult {
        sequence += 1
        return IngestionBatchResult(
            runID: runID,
            sequence: sequence,
            scope: scope,
            providers: Dictionary(uniqueKeysWithValues: activeProviders.map {
                ($0, .success(discoveredFiles: 0, scannedFiles: 0))
            })
        )
    }
}

private actor RuntimePricingInbox: AppPricingInboxWatching {
    func installPublishedCatalog(_ data: Data, now: Date) -> PublishedCatalogResult { .alreadyCurrent }

    let recorder: OrderedRecorder
    init(recorder: OrderedRecorder) { self.recorder = recorder }
    func start() { recorder.append("inbox.start") }
    func quiesce() {}
    func stop() { recorder.append("inbox.stop") }
    func status() -> PricingCatalogStatus? { nil }
    func updates() -> AsyncStream<PricingCatalogStatus> { AsyncStream { $0.finish() } }
    func exportCurrentSnapshot() {}
}

private final class RuntimeBookmarkAccess: SourceBookmarkAccessing, @unchecked Sendable {
    private let recorder: OrderedRecorder
    var roots: [Data: URL] = [:]
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(recorder: OrderedRecorder) { self.recorder = recorder }

    func makeBookmark(for url: URL) -> Data { Data([9]) }
    func resolveBookmark(_ data: Data) throws -> ResolvedSourceBookmark {
        let provider = data == Data([1]) ? Provider.claudeCode : .codex
        recorder.append("grant.resolve.\(provider.rawValue)")
        return ResolvedSourceBookmark(url: roots[data]!, isStale: false)
    }
    func startAccessing(_ url: URL) -> Bool {
        startCount += 1
        let provider = url.lastPathComponent.hasSuffix(Provider.claudeCode.rawValue)
            ? Provider.claudeCode : .codex
        recorder.append("grant.start.\(provider.rawValue)")
        return true
    }
    func stopAccessing(_ url: URL) { stopCount += 1 }
}

private final class DiscordModelTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    func read() -> Date { lock.withLock { value } }
    func set(_ value: Date) { lock.withLock { self.value = value } }
}
