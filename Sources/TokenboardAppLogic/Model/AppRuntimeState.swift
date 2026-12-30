import Foundation
import TokenboardCore

package protocol AppLedgerRuntime: Sendable {
    func migrate() async throws
    func integrityCheck() async throws
    func latestAppliedPricingCatalogJSON() async throws -> Data?
    func applyPricingCatalog(
        _ catalog: ValidatedPricingCatalog,
        canonicalJSON: Data,
        origin: String,
        validationSummary: String
    ) async throws
    func pricingSnapshot() async throws -> PricingSnapshot
    func usageRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) async throws -> [DailyUsageRow]
    func skippedRecordCount() async throws -> Int
    func skippedRecordCountsByProvider() async throws -> [Provider: Int]
    func agentActivityBackfillPendingCountsByProvider() async throws -> [Provider: Int]
    @discardableResult
    func releaseUncountedAgentActivity(provider: Provider) async throws -> Int
    func billedResponseCorrectionPendingCountsByProvider() async throws -> [Provider: Int]
    @discardableResult
    func releaseUncorrectedBilledResponses(provider: Provider) async throws -> Int
    func projectUsage(in interval: DateInterval, tokenScope: UsageTokenScope) async throws -> ProjectUsageSnapshot
    func hasProjectDetail() async throws -> Bool
    func hasCountedAgentActivity() async throws -> Bool
    func deleteProjectDetail() async throws
    @discardableResult
    func resetProjectDetailIfAttributionChanged(to version: Int) async throws -> Bool
    func hasRepositoryRoots() async throws -> Bool
    func deleteRepositoryRoots() async throws
    func markRepositoryDiscoveryPending() async throws
    func repositoryDiscoveryPendingCountsByProvider() async throws -> [Provider: Int]
    @discardableResult
    func releaseRepositoryDiscovery(provider: Provider) async throws -> Int
    func shutdown() async throws
}

extension AppLedgerRuntime {
    package func shutdown() async throws {}

    package func skippedRecordCountsByProvider() async throws -> [Provider: Int] { [:] }

    package func agentActivityBackfillPendingCountsByProvider() async throws -> [Provider: Int] { [:] }

    @discardableResult
    package func releaseUncountedAgentActivity(provider: Provider) async throws -> Int { 0 }

    package func billedResponseCorrectionPendingCountsByProvider() async throws -> [Provider: Int] { [:] }

    @discardableResult
    package func releaseUncorrectedBilledResponses(provider: Provider) async throws -> Int { 0 }

    package func projectUsage(in interval: DateInterval, tokenScope: UsageTokenScope) async throws -> ProjectUsageSnapshot {
        ProjectUsageSnapshot(interval: interval, tokenScope: tokenScope, buckets: [], labels: [:])
    }

    package func hasProjectDetail() async throws -> Bool { false }

    package func hasCountedAgentActivity() async throws -> Bool { true }

    package func deleteProjectDetail() async throws {}

    @discardableResult
    package func resetProjectDetailIfAttributionChanged(to version: Int) async throws -> Bool { false }

    package func hasRepositoryRoots() async throws -> Bool { false }

    package func deleteRepositoryRoots() async throws {}

    package func markRepositoryDiscoveryPending() async throws {}

    package func repositoryDiscoveryPendingCountsByProvider() async throws -> [Provider: Int] { [:] }

    @discardableResult
    package func releaseRepositoryDiscovery(provider: Provider) async throws -> Int { 0 }
}

/// Lines from git, as the app drives it: on or off, and one read of the user's commits since an instant.
package protocol AppGitLineReading: Sendable {
    func setEnabled(_ enabled: Bool) async
    func canDiscoverRepositories() async -> Bool
    func read(since: Date) async -> GitLineReadResult
}

extension GitLineService: AppGitLineReading {}

package protocol AppUsageQuerying: Sendable {
    func summary(
        period: CalendarPeriod,
        now: Date,
        calendar: Calendar,
        tokenScope: UsageTokenScope
    ) async throws -> UsageSummary
    func history(
        range: UsageHistoryRange,
        now: Date,
        calendar: Calendar,
        provider: Provider?,
        tokenScope: UsageTokenScope
    ) async throws -> UsageHistorySnapshot
    func history(
        ranges: [UsageHistoryRange],
        now: Date,
        calendar: Calendar,
        provider: Provider?,
        tokenScope: UsageTokenScope
    ) async throws -> [UsageHistoryRange: UsageHistorySnapshot]
    func workloadHistory(now: Date, calendar: Calendar) async throws -> WorkloadHistory
    func insightHistory(now: Date, calendar: Calendar) async throws -> WorkInsightHistory
}

package struct AppHistoryQueryResult: Sendable {
    package let snapshots: [UsageHistoryRange: UsageHistorySnapshot]
    package let allTokenToday: UsageHistorySnapshot?
    /// Project tokens for the seven-day snapshot's interval; `nil` when tracking is off or the read failed.
    package let projectUsage: ProjectUsageSnapshot?
    /// Whether any adapter has ever counted agent activity; `nil` when the read failed.
    package let agentActivityCounted: Bool?
    package var workload: WorkloadHistory?
    /// Insights' 41 days; `nil` when the read failed.
    package var insights: WorkInsightHistory?
}

package enum AppUsageQueryError: Error {
    case historyUnavailable
}

extension AppUsageQuerying {
    package func history(
        ranges: [UsageHistoryRange],
        now: Date,
        calendar: Calendar,
        provider: Provider?,
        tokenScope: UsageTokenScope
    ) async throws -> [UsageHistoryRange: UsageHistorySnapshot] {
        var snapshots: [UsageHistoryRange: UsageHistorySnapshot] = [:]
        for range in ranges {
            snapshots[range] = try await history(
                range: range,
                now: now,
                calendar: calendar,
                provider: provider,
                tokenScope: tokenScope
            )
        }
        return snapshots
    }

    package func history(
        range: UsageHistoryRange,
        now: Date,
        calendar: Calendar,
        provider: Provider?,
        tokenScope: UsageTokenScope
    ) async throws -> UsageHistorySnapshot {
        throw AppUsageQueryError.historyUnavailable
    }

    package func workloadHistory(now: Date, calendar: Calendar) async throws -> WorkloadHistory {
        throw AppUsageQueryError.historyUnavailable
    }

    package func insightHistory(now: Date, calendar: Calendar) async throws -> WorkInsightHistory {
        throw AppUsageQueryError.historyUnavailable
    }
}

package protocol AppIngestionCoordinating: Sendable {
    func setProjectDetailCollectionEnabled(_ enabled: Bool) async
    func results() async -> AsyncStream<IngestionBatchResult>
    func startMonitoring(roots: [Provider: URL]) async throws -> IngestionBatchResult
    func refreshAll() async -> IngestionBatchResult
    func backfillActivityHistory() async -> IngestionBatchResult
    func backfillAgentActivity() async -> IngestionBatchResult
    func correctBilledResponses() async -> IngestionBatchResult
    func discoverRepositories() async -> IngestionBatchResult
    func replaceSource(
        _ provider: Provider,
        with root: URL,
        roots: [Provider: URL]
    ) async throws -> IngestionBatchResult
    func revokeSource(
        _ provider: Provider,
        remainingRoots: [Provider: URL]
    ) async throws -> UInt64?
    func stop() async
}

package protocol AppPricingInboxWatching: Sendable {
    func start() async throws
    func quiesce() async throws
    func stop() async throws
    func status() async -> PricingCatalogStatus?
    func updates() async -> AsyncStream<PricingCatalogStatus>
    func exportCurrentSnapshot() async throws
    func installPublishedCatalog(_ data: Data, now: Date) async throws -> PublishedCatalogResult
}

package protocol AppDatabaseRecovering: Sendable {
    func availableBackups() async throws -> [DatabaseBackup]
    func restore(
        _ confirmedBackup: DatabaseBackup,
        afterShutdown: @Sendable () async throws -> Void
    ) async throws -> DatabaseBackup
    func retryPreservation() async throws
}

extension AppDatabaseRecovering {
    package func retryPreservation() async throws {
        throw DatabaseRecoveryError.preservationFailed
    }
}

extension AppIngestionCoordinating {
    package func setProjectDetailCollectionEnabled(_ enabled: Bool) async {}

    /// Coordinators without billed-response history report a batch no run accepts.
    package func correctBilledResponses() async -> IngestionBatchResult {
        IngestionBatchResult(runID: 0, sequence: 0, scope: .billedResponseCorrection, providers: [:])
    }

    /// Coordinators without repository discovery report a batch no run accepts.
    package func discoverRepositories() async -> IngestionBatchResult {
        IngestionBatchResult(runID: 0, sequence: 0, scope: .repositoryDiscovery, providers: [:])
    }
}

extension SQLiteLedger: AppLedgerRuntime {}
extension UsageQueryService: AppUsageQuerying {}
extension IngestionCoordinator: AppIngestionCoordinating {}
extension PricingInbox: AppPricingInboxWatching {}
extension DatabaseRecoveryService: AppDatabaseRecovering {}

package enum AppLifecycleState: Equatable, Sendable {
    case idle
    case starting
    case ready
    case failed(message: String)
    case shuttingDown
    case stopped
}

/// Lines from git as the popover sees them.
package enum GitLinesLoadState: Equatable, Sendable {
    /// ⚙︎ ▸ Count lines from git is off.
    case off
    /// On, before the first read finishes.
    case loading
    /// Git would prompt to install the Command Line Tools, so it is never run.
    case unavailable
    case counted(GitLineSnapshot)
}

/// Opt-in per-project detail as the popover sees it.
package enum ProjectDetailLoadState: Equatable, Sendable {
    case off
    /// On; `nil` until the first read after enabling, or when the last read failed.
    case on(ProjectUsageSnapshot?)
}

package enum UsageHistoryLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded([UsageHistoryRange: UsageHistorySnapshot])
    case failed(message: String)

    package var snapshots: [UsageHistoryRange: UsageHistorySnapshot]? {
        guard case let .loaded(snapshots) = self else { return nil }
        return snapshots
    }
}

package struct AppPublishedState: Equatable, Sendable {
    package var lifecycle: AppLifecycleState
    package var summaryError: String?
    package var presentation: MenuPresentation?
    package var sourceFileCounts: [Provider: Int]
    package var grantedProviders: Set<Provider>
    package var onboardingRequired: Bool
    package var historicalImportApproved: Bool
    package var selectedTokenScope: UsageTokenScope = .all
    package var allTokenTodaySnapshot: UsageHistorySnapshot?
    package var menuBarValue: MenuBarValue
    package var headlineValue: HeadlineValue = .focusTime
    package var selectedDisplayCurrency: DisplayCurrency
    package var densityColorScheme: DensityColorScheme = .default
    package var historyState: UsageHistoryLoadState
    package var projectDetail: ProjectDetailLoadState = .off
    /// False while no adapter has ever counted a task, tool call or line, so those read as unknown, not zero.
    package var agentActivityCounted = true
    package var gitLines: GitLinesLoadState = .off
    /// Insights' history; a failed read keeps the previous one.
    package var insightHistory: WorkInsightHistory?
    package var health: TokenboardHealth
    package var isImporting: Bool

    /// The token summary always covers today: the popover's day view and the menu bar value are daily.
    package var selectedPeriod: CalendarPeriod { .today }
    package var selectedDisplayMetric: DisplayMetric { menuBarValue.displayMetric }

    package var sourceHealth: [Provider: SourceHealth] {
        get { Dictionary(uniqueKeysWithValues: Provider.allCases.map { ($0, health.source($0)) }) }
        set { health = health.replacing(sources: newValue) }
    }

    package var lastSuccessfulScans: [Provider: Date] {
        get { health.providerLastSuccessfulScans }
        set { health = health.replacing(providerLastSuccessfulScans: newValue) }
    }

    package var lastUpdated: Date? {
        get { health.lastSuccessfulScan }
        set { health = health.replacing(lastSuccessfulScan: .some(newValue)) }
    }

    package static func initial(
        menuBarValue: MenuBarValue = .focusTime,
        headlineValue: HeadlineValue = .focusTime,
        displayCurrency: DisplayCurrency = .usd,
        tokenScope: UsageTokenScope = .all,
        historicalImportApproved: Bool = false,
        densityColorScheme: DensityColorScheme = .default
    ) -> AppPublishedState {
        AppPublishedState(
            lifecycle: .idle,
            presentation: nil,
            sourceFileCounts: [:],
            grantedProviders: [],
            onboardingRequired: false,
            historicalImportApproved: historicalImportApproved,
            selectedTokenScope: tokenScope,
            menuBarValue: menuBarValue,
            headlineValue: headlineValue,
            selectedDisplayCurrency: displayCurrency,
            densityColorScheme: densityColorScheme,
            historyState: .idle,
            health: TokenboardHealth(
                database: .healthy,
                lastSuccessfulScan: nil,
                skippedRecordCount: 0,
                unpricedTokens: 0
            ),
            isImporting: false
        )
    }

    package var canStartHistoricalImport: Bool {
        lifecycle == .ready
            && !isImporting
            && !historicalImportApproved
            && !grantedProviders.isEmpty
    }
}

package enum AppRuntimeStatus: Equatable {
    case inactive
    case starting
    case active(runID: UInt64)
}

extension AppRuntimeStatus {
    package var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

package struct AppRuntimeActivity {
    package let id: UInt64
    package let task: Task<Void, Never>
}

package enum AppSourceMutationRequest: Sendable {
    case choose(Provider)
    /// A folder the user already agreed to.
    case use(Provider, URL)
    case revoke(Provider)
}

package struct IngestionResultKey: Hashable {
    package let runID: UInt64
    package let sequence: UInt64
}

@MainActor
package struct AppResolvedGrants {
    package let grants: [Provider: ActiveSourceGrant]
    package let health: [Provider: SourceHealth]
    package let counts: [Provider: Int]
}
