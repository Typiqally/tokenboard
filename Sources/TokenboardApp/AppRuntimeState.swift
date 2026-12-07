import Foundation
import TokenboardCore

protocol AppLedgerRuntime: Sendable {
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
    func shutdown() async throws {}

    func skippedRecordCountsByProvider() async throws -> [Provider: Int] { [:] }

    func agentActivityBackfillPendingCountsByProvider() async throws -> [Provider: Int] { [:] }

    @discardableResult
    func releaseUncountedAgentActivity(provider: Provider) async throws -> Int { 0 }

    func billedResponseCorrectionPendingCountsByProvider() async throws -> [Provider: Int] { [:] }

    @discardableResult
    func releaseUncorrectedBilledResponses(provider: Provider) async throws -> Int { 0 }

    func projectUsage(in interval: DateInterval, tokenScope: UsageTokenScope) async throws -> ProjectUsageSnapshot {
        ProjectUsageSnapshot(interval: interval, tokenScope: tokenScope, buckets: [], labels: [:])
    }

    func hasProjectDetail() async throws -> Bool { false }

    func hasCountedAgentActivity() async throws -> Bool { true }

    func deleteProjectDetail() async throws {}

    @discardableResult
    func resetProjectDetailIfAttributionChanged(to version: Int) async throws -> Bool { false }

    func hasRepositoryRoots() async throws -> Bool { false }

    func deleteRepositoryRoots() async throws {}

    func markRepositoryDiscoveryPending() async throws {}

    func repositoryDiscoveryPendingCountsByProvider() async throws -> [Provider: Int] { [:] }

    @discardableResult
    func releaseRepositoryDiscovery(provider: Provider) async throws -> Int { 0 }
}

/// Lines from git, as the app drives it: on or off, and one read of the user's commits since an instant.
protocol AppGitLineReading: Sendable {
    func setEnabled(_ enabled: Bool) async
    func canDiscoverRepositories() async -> Bool
    func read(since: Date) async -> GitLineReadResult
}

extension GitLineService: AppGitLineReading {}

protocol AppUsageQuerying: Sendable {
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

struct AppHistoryQueryResult: Sendable {
    let snapshots: [UsageHistoryRange: UsageHistorySnapshot]
    let allTokenToday: UsageHistorySnapshot?
    /// Project tokens for the seven-day snapshot's interval; `nil` when tracking is off or the read failed.
    let projectUsage: ProjectUsageSnapshot?
    /// Whether any adapter has ever counted agent activity; `nil` when the read failed.
    let agentActivityCounted: Bool?
    var workload: WorkloadHistory?
    /// The Insights tab's 41 days; `nil` when the read failed.
    var insights: WorkInsightHistory?
}

enum AppUsageQueryError: Error {
    case historyUnavailable
}

extension AppUsageQuerying {
    func history(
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

    func history(
        range: UsageHistoryRange,
        now: Date,
        calendar: Calendar,
        provider: Provider?,
        tokenScope: UsageTokenScope
    ) async throws -> UsageHistorySnapshot {
        throw AppUsageQueryError.historyUnavailable
    }

    func workloadHistory(now: Date, calendar: Calendar) async throws -> WorkloadHistory {
        throw AppUsageQueryError.historyUnavailable
    }

    func insightHistory(now: Date, calendar: Calendar) async throws -> WorkInsightHistory {
        throw AppUsageQueryError.historyUnavailable
    }
}

protocol AppIngestionCoordinating: Sendable {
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

protocol AppPricingInboxWatching: Sendable {
    func start() async throws
    func quiesce() async throws
    func stop() async throws
    func status() async -> PricingCatalogStatus?
    func updates() async -> AsyncStream<PricingCatalogStatus>
    func exportCurrentSnapshot() async throws
}

protocol AppDatabaseRecovering: Sendable {
    func availableBackups() async throws -> [DatabaseBackup]
    func restore(
        _ confirmedBackup: DatabaseBackup,
        afterShutdown: @Sendable () async throws -> Void
    ) async throws -> DatabaseBackup
    func retryPreservation() async throws
}

extension AppDatabaseRecovering {
    func retryPreservation() async throws {
        throw DatabaseRecoveryError.preservationFailed
    }
}

extension AppIngestionCoordinating {
    func setProjectDetailCollectionEnabled(_ enabled: Bool) async {}

    /// Coordinators without billed-response history report a batch no run accepts.
    func correctBilledResponses() async -> IngestionBatchResult {
        IngestionBatchResult(runID: 0, sequence: 0, scope: .billedResponseCorrection, providers: [:])
    }

    /// Coordinators without repository discovery report a batch no run accepts.
    func discoverRepositories() async -> IngestionBatchResult {
        IngestionBatchResult(runID: 0, sequence: 0, scope: .repositoryDiscovery, providers: [:])
    }
}

extension SQLiteLedger: AppLedgerRuntime {}
extension UsageQueryService: AppUsageQuerying {}
extension IngestionCoordinator: AppIngestionCoordinating {}
extension PricingInbox: AppPricingInboxWatching {}
extension DatabaseRecoveryService: AppDatabaseRecovering {}

enum AppLifecycleState: Equatable, Sendable {
    case idle
    case starting
    case ready
    case failed(message: String)
    case shuttingDown
    case stopped
}

/// Lines from git as the popover sees them.
enum GitLinesLoadState: Equatable, Sendable {
    /// ⚙︎ ▸ Count lines from git is off.
    case off
    /// On, before the first read finishes.
    case loading
    /// Git would prompt to install the Command Line Tools, so it is never run.
    case unavailable
    case counted(GitLineSnapshot)
}

/// Opt-in per-project detail as the popover sees it.
enum ProjectDetailLoadState: Equatable, Sendable {
    case off
    /// On; `nil` until the first read after enabling, or when the last read failed.
    case on(ProjectUsageSnapshot?)
}

enum UsageHistoryLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded([UsageHistoryRange: UsageHistorySnapshot])
    case failed(message: String)

    var snapshots: [UsageHistoryRange: UsageHistorySnapshot]? {
        guard case let .loaded(snapshots) = self else { return nil }
        return snapshots
    }
}

struct AppPublishedState: Equatable, Sendable {
    var lifecycle: AppLifecycleState
    var summaryError: String?
    var presentation: MenuPresentation?
    var sourceFileCounts: [Provider: Int]
    var grantedProviders: Set<Provider>
    var onboardingRequired: Bool
    var historicalImportApproved: Bool
    var selectedTokenScope: UsageTokenScope = .all
    var allTokenTodaySnapshot: UsageHistorySnapshot?
    var menuBarValue: MenuBarValue
    var selectedDisplayCurrency: DisplayCurrency
    var densityColorScheme: DensityColorScheme = .default
    var historyState: UsageHistoryLoadState
    var projectDetail: ProjectDetailLoadState = .off
    /// False while no adapter has ever counted a task, tool call or line, so those read as unknown, not zero.
    var agentActivityCounted = true
    var gitLines: GitLinesLoadState = .off
    /// The Insights tab's history; a failed read keeps the previous one.
    var insightHistory: WorkInsightHistory?
    var health: TokenboardHealth
    var isImporting: Bool

    /// The token summary always covers today: the popover's day view and the menu bar value are daily.
    var selectedPeriod: CalendarPeriod { .today }
    var selectedDisplayMetric: DisplayMetric { menuBarValue.displayMetric }

    var sourceHealth: [Provider: SourceHealth] {
        get { [.claudeCode: health.claude, .codex: health.codex] }
        set {
            health = health.replacing(
                claude: newValue[.claudeCode] ?? .notGranted,
                codex: newValue[.codex] ?? .notGranted
            )
        }
    }

    var lastSuccessfulScans: [Provider: Date] {
        get { health.providerLastSuccessfulScans }
        set { health = health.replacing(providerLastSuccessfulScans: newValue) }
    }

    var lastUpdated: Date? {
        get { health.lastSuccessfulScan }
        set { health = health.replacing(lastSuccessfulScan: .some(newValue)) }
    }

    static func initial(
        menuBarValue: MenuBarValue = .focusTime,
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
            selectedDisplayCurrency: displayCurrency,
            densityColorScheme: densityColorScheme,
            historyState: .idle,
            health: TokenboardHealth(
                claude: .notGranted,
                codex: .notGranted,
                database: .healthy,
                lastSuccessfulScan: nil,
                skippedRecordCount: 0,
                unpricedTokens: 0
            ),
            isImporting: false
        )
    }

    var canStartHistoricalImport: Bool {
        lifecycle == .ready
            && !isImporting
            && !historicalImportApproved
            && Provider.allCases.allSatisfy(grantedProviders.contains)
    }
}

enum AppRuntimeStatus: Equatable {
    case inactive
    case starting
    case active(runID: UInt64)
}

extension AppRuntimeStatus {
    var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

struct AppRuntimeActivity {
    let id: UInt64
    let task: Task<Void, Never>
}

enum AppSourceMutationRequest: Sendable {
    case choose(Provider)
    case revoke(Provider)
}

struct IngestionResultKey: Hashable {
    let runID: UInt64
    let sequence: UInt64
}

@MainActor
struct AppResolvedGrants {
    let grants: [Provider: ActiveSourceGrant]
    let health: [Provider: SourceHealth]
    let counts: [Provider: Int]
}
