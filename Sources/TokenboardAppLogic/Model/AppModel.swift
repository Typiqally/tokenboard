import Foundation
import Observation
import TokenboardCore

/// The app's state and everything it does with the core. Each system's app draws it, and hands in what only that
/// system can do: choosing a folder, the clipboard, showing files, notifications and the screen lock.
@MainActor
@Observable
package final class AppModel {
    package static let productionVisibleHistoryRefreshInterval = Duration.seconds(60)
    package static let productionHiddenHistoryRefreshInterval = Duration.seconds(5 * 60)

    package private(set) var state: AppPublishedState {
        didSet { stateObservers.forEach { $0(state) } }
    }
    package private(set) var settingsState: AppSettingsState {
        didSet { settingsObservers.forEach { $0() } }
    }
    package private(set) var discordPresenceEnabled: Bool {
        didSet { if discordPresenceEnabled != oldValue { settingsObservers.forEach { $0() } } }
    }
    package private(set) var projectTrackingEnabled: Bool
    package var gitLineCountingEnabled: Bool
    private(set) var isBackfillingWorkPatternHistory = false

    package var onOpenDatabaseRecovery: (() -> Void)?
    @ObservationIgnored private var stateObservers: [@MainActor (AppPublishedState) -> Void] = []
    @ObservationIgnored private var settingsObservers: [@MainActor () -> Void] = []

    package var presentation: MenuPresentation? { state.presentation }
    package var health: TokenboardHealth { state.health }
    var sourceHealth: [Provider: SourceHealth] { state.sourceHealth }
    package var sourceFileCounts: [Provider: Int] { state.sourceFileCounts }
    package var onboardingRequired: Bool { state.onboardingRequired }
    var selectedTokenScope: UsageTokenScope { state.selectedTokenScope }
    package var menuBarValue: MenuBarValue { state.menuBarValue }
    var selectedDisplayCurrency: DisplayCurrency { state.selectedDisplayCurrency }
    func isDisplayCurrencyAvailable(_ currency: DisplayCurrency) -> Bool {
        currency == .usd
            || lastSummary?.exchangeRates?.rates[currency] != nil
            || settingsState.pricing.exchangeRates?.rates[currency] != nil
    }
    var historyState: UsageHistoryLoadState { state.historyState }
    package var lastUpdated: Date? { state.lastUpdated }
    package var canStartHistoricalImport: Bool { state.canStartHistoricalImport }
    var canBackfillWorkPatternHistory: Bool {
        isReadyForSources
            && preferences.historicalImportApproved
            && hasAnyGrant
            && activity == nil
            && !isDatabaseRestoreInProgress
            && !isDatabaseRecoveryActionLocked
    }
    package var isSourceMutationInProgress: Bool { sourceMutation != nil }
    package var isDatabaseRestoreInProgress: Bool {
        restoreActivity != nil || preservationActivity != nil || settingsState.isRestoringDatabase
    }
    var requiresDatabaseRecoveryRelaunch: Bool {
        settingsState.databaseRecoveryDisposition == .requiresRelaunch
    }
    package var databaseRecoveryPreservationRetryRequired: Bool {
        settingsState.databaseRecoveryDisposition == .preservationRetryRequired
    }
    package var isDatabaseRecoveryActionLocked: Bool {
        settingsState.databaseRecoveryDisposition != .none
    }
    package var discordPresenceRequiresConsent: Bool {
        preferences.discordPresenceConsentVersion < DiscordPresencePresentation.consentVersion
    }
    package var discordPresencePreview: DiscordPresenceActivity {
        makeDiscordPresenceActivity()
    }

    package let ledger: any AppLedgerRuntime
    package let queryService: any AppUsageQuerying
    package let coordinator: any AppIngestionCoordinating
    package let pricingInbox: any AppPricingInboxWatching
    package let grantStore: SourceGrantStore
    package let sourcePicker: any AppSourcePicking
    package let preferences: AppPreferences
    package let bundledCatalogData: Data
    package let applicationPaths: ApplicationPaths
    package let now: @Sendable () -> Date
    package private(set) var calendar: Calendar
    package let discovery: any LogDiscovering
    package let pasteboard: any AppPlainTextCopying
    package let localDataRevealer: any AppLocalDataRevealing
    package let databaseRecovery: any AppDatabaseRecovering
    package let historyRefreshClock: any IngestionClock
    package let visibleHistoryRefreshInterval: Duration
    package let hiddenHistoryRefreshInterval: Duration
    package let discordPresence: DiscordPresenceCoordinator
    package let notifications: NotificationHub
    package let workload: WorkloadGuardController
    package let alerts: AlertController
    package let online: OnlineCheckController
    /// `nil` in builds and tests without git line counting; the LINES cell then reads as off.
    package let gitLines: (any AppGitLineReading)?
    var gitLinesReadTask: Task<Void, Never>?
    var gitLinesReadGeneration: UInt64 = 0
    /// When the last read that finished was requested.
    var gitLinesLastReadAt: Date?
    var gitLinesRereadRequested = false
    var activeGrants: [Provider: ActiveSourceGrant] = [:]
    var lastSummary: UsageSummary?
    var lifecycleGeneration: UInt64 = 0
    var readyGeneration: UInt64?
    var queryGeneration: UInt64 = 0
    var inFlightQueries: [UInt64: Task<Result<UsageSummary, Error>, Never>] = [:]
    var historyQueryGeneration: UInt64 = 0
    var inFlightHistoryQueries: [
        UInt64: Task<Result<AppHistoryQueryResult, Error>, Never>
    ] = [:]
    var historyRefreshWindowTask: Task<Void, Never>?
    var historyRefreshWindowGeneration: UInt64 = 0
    var historyRefreshPending = false
    var historyPresentationConsumerCount = 0
    var isHistoryPresentationVisible: Bool { historyPresentationConsumerCount > 0 }
    var activityGeneration: UInt64 = 0
    var sourceMutationGeneration: UInt64 = 0
    var settingsActivityGeneration: UInt64 = 0
    var restoreActivityGeneration: UInt64 = 0
    var preservationActivityGeneration: UInt64 = 0
    var startupTask: Task<Void, Never>?
    package var activity: AppRuntimeActivity?
    var sourceMutation: AppRuntimeActivity?
    var settingsActivity: AppRuntimeActivity?
    var restoreActivity: AppRuntimeActivity?
    var preservationActivity: AppRuntimeActivity?
    var terminationRecoveryGate = TerminationRecoveryGate.idle
    var shutdownTask: Task<Bool, Never>?
    var recoveryBarrierTask: Task<Result<Void, any Error>, Never>?
    var isWriterQuiescing = false
    var resultConsumerTask: Task<Void, Never>?
    var pricingUpdateConsumerTask: Task<Void, Never>?
    var pendingIngestionResults: [IngestionResultKey: IngestionBatchResult] = [:]
    var knownIngestionResults: Set<IngestionResultKey> = []
    var ingestionResultWaiters: [IngestionResultKey: [CheckedContinuation<Void, Never>]] = [:]
    var lastAppliedSequence: [UInt64: UInt64] = [:]
    var inFlightCoordinatorInventoryRequests = 0
    var isProcessingIngestionResults = false
    var coordinatorStatus = AppRuntimeStatus.inactive
    var inboxStatus = AppRuntimeStatus.inactive

    package init(
        ledger: any AppLedgerRuntime,
        queryService: any AppUsageQuerying,
        coordinator: any AppIngestionCoordinating,
        pricingInbox: any AppPricingInboxWatching,
        grantStore: SourceGrantStore,
        preferences: AppPreferences,
        bundledCatalogData: Data,
        applicationPaths: ApplicationPaths,
        discordPresence: DiscordPresenceCoordinator? = nil,
        notifications: NotificationHub,
        screenLock: any ScreenLockMonitoring,
        gitLines: (any AppGitLineReading)? = nil,
        onlineChecks: (any OnlineCheckFetching)? = nil,
        currentVersion: ReleaseVersion? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = ViewingCalendar.current(),
        discovery: any LogDiscovering = LogDiscovery(),
        sourcePicker: any AppSourcePicking,
        pasteboard: any AppPlainTextCopying,
        localDataRevealer: any AppLocalDataRevealing,
        databaseRecovery: (any AppDatabaseRecovering)? = nil,
        historyRefreshClock: any IngestionClock = ContinuousIngestionClock(),
        visibleHistoryRefreshInterval: Duration = AppModel.productionVisibleHistoryRefreshInterval,
        hiddenHistoryRefreshInterval: Duration = AppModel.productionHiddenHistoryRefreshInterval
    ) {
        self.ledger = ledger
        self.queryService = queryService
        self.coordinator = coordinator
        self.pricingInbox = pricingInbox
        self.grantStore = grantStore
        self.sourcePicker = sourcePicker
        self.preferences = preferences
        self.bundledCatalogData = bundledCatalogData
        self.applicationPaths = applicationPaths
        self.now = now
        self.calendar = calendar
        self.discovery = discovery
        self.pasteboard = pasteboard
        self.localDataRevealer = localDataRevealer
        self.historyRefreshClock = historyRefreshClock
        self.visibleHistoryRefreshInterval = visibleHistoryRefreshInterval
        self.hiddenHistoryRefreshInterval = hiddenHistoryRefreshInterval
        self.databaseRecovery = databaseRecovery ?? DatabaseRecoveryService(
            databaseURL: applicationPaths.ledger,
            backupDirectory: applicationPaths.backups
        )
        self.discordPresence = discordPresence ?? DiscordPresenceCoordinator(
            configuration: nil,
            client: DiscordIPCClient()
        )
        self.notifications = notifications
        workload = WorkloadGuardController(
            preferences: preferences,
            now: now,
            calendar: calendar,
            notifications: notifications,
            screenLock: screenLock
        )
        alerts = AlertController(preferences: preferences, notifications: notifications)
        online = OnlineCheckController(
            preferences: preferences,
            fetcher: onlineChecks,
            currentVersion: currentVersion,
            now: now
        ) { try await pricingInbox.installPublishedCatalog($0, now: $1) }
        self.gitLines = gitLines
        gitLineCountingEnabled = gitLines != nil && preferences.gitLineCountingEnabled
        discordPresenceEnabled = preferences.discordPresenceEnabled
        projectTrackingEnabled = preferences.projectTrackingEnabled
        state = .initial(
            menuBarValue: preferences.menuBarValue,
            headlineValue: preferences.headlineValue,
            displayCurrency: preferences.selectedDisplayCurrency,
            tokenScope: preferences.selectedTokenScope,
            historicalImportApproved: preferences.historicalImportApproved,
            densityColorScheme: preferences.densityColorScheme
        )
        settingsState = .initial
        state.projectDetail = preferences.projectTrackingEnabled ? .on(nil) : .off
        state.gitLines = gitLineCountingEnabled ? .loading : .off
        alerts.onCopyPricingPrompt = { [weak self] in
            // The prompt lists the unpriced models the settings read last; read again so it names the new one.
            await self?.refreshSettings()
            await self?.copyAgentPrompt()
        }
        online.onNewVersion = { [alerts] in alerts.reportNewVersion($0) }
    }

    /// Runs `observer` now and after every published state, for what is drawn without SwiftUI, such as the menu bar.
    package func observeState(_ observer: @escaping @MainActor (AppPublishedState) -> Void) {
        stateObservers.append(observer)
        observer(state)
    }

    /// Runs `observer` after every change of `settingsState` or of sharing on Discord, for what is drawn without SwiftUI.
    package func observeSettings(_ observer: @escaping @MainActor () -> Void) { settingsObservers.append(observer) }

    /// Runs `observer` now and whenever this part of the published state becomes a different value.
    package func observeChanges<Value: Equatable>(
        of part: @escaping @MainActor (AppPublishedState) -> Value,
        _ observer: @escaping @MainActor (Value) -> Void
    ) {
        var last: Value?
        observeState { state in
            let value = part(state)
            guard value != last else { return }
            last = value
            observer(value)
        }
    }

    package func hasActiveGrant(for provider: Provider) -> Bool {
        activeGrants[provider] != nil
    }

    /// Also one that did not open at this start, such as a folder on a disk that is not connected; it would at the next.
    package func hasGrant(for provider: Provider) -> Bool {
        hasActiveGrant(for: provider) || grantStore.hasGrant(for: provider)
    }

    func commitState(_ next: AppPublishedState) {
        state = next
        observeAlerts(next)
    }

    func commitSettingsState(_ next: AppSettingsState) {
        settingsState = next
    }

    func setWorkPatternHistoryBackfillInProgress(_ value: Bool) {
        isBackfillingWorkPatternHistory = value
    }

    package func start() async {
        guard state.lifecycle != .ready else { return }
        guard await ensureReady(retryFailed: false) else { return }
        await finishStartupBehavior()
        await reconcileDiscordPresence()
    }

    package func startHistoricalImport() async {
        guard !isDatabaseRecoveryActionLocked,
              isReadyForSources,
              state.canStartHistoricalImport else { return }
        if let activity {
            await activity.task.value
            return
        }
        preferences.historicalImportApproved = true
        // The first-run window shows what goes online next to this action.
        online.acknowledgeDisclosure()
        var next = state
        next.historicalImportApproved = true
        next.onboardingRequired = false
        state = next
        await launchIngestion(refreshExisting: false)
    }

    package func refresh() async {
        guard !isDatabaseRestoreInProgress, !isDatabaseRecoveryActionLocked else { return }
        guard state.health.database == .healthy else { return }
        guard await ensureReady(retryFailed: true) else { return }
        guard isReadyForSources else { return }
        guard preferences.historicalImportApproved,
              hasAnyGrant else {
            var next = state
            next.onboardingRequired = true
            state = next
            if preferences.historicalImportApproved { await queryUsagePresentations() }
            return
        }
        if let activity {
            await activity.task.value
            return
        }
        await launchIngestion(refreshExisting: true)
    }

    func backfillWorkPatternHistory() async {
        guard canBackfillWorkPatternHistory else {
            if let activity { await activity.task.value }
            return
        }
        await launchActivityBackfill()
    }

    package func select(tokenScope: UsageTokenScope) async {
        guard tokenScope != state.selectedTokenScope,
              !isDatabaseRestoreInProgress, !isDatabaseRecoveryActionLocked,
              state.lifecycle != .stopped, state.lifecycle != .shuttingDown else { return }
        preferences.selectedTokenScope = tokenScope
        queryGeneration &+= 1
        historyQueryGeneration &+= 1
        lastSummary = nil
        var next = state
        if next.selectedTokenScope == .all {
            next.allTokenTodaySnapshot = next.historyState.snapshots?[.today] ?? next.allTokenTodaySnapshot
        }
        next.selectedTokenScope = tokenScope
        next.summaryError = nil
        next.presentation = nil
        next.historyState = .loading
        commitState(next)
        guard isReadyForSources else { return }
        await queryUsagePresentations()
    }

    package func select(menuBarValue: MenuBarValue) {
        guard menuBarValue != state.menuBarValue,
              !isDatabaseRestoreInProgress,
              !isDatabaseRecoveryActionLocked,
              state.lifecycle != .stopped,
              state.lifecycle != .shuttingDown else { return }
        preferences.menuBarValue = menuBarValue
        var next = state
        next.menuBarValue = menuBarValue
        if let lastSummary {
            next.presentation = makePresentation(summary: lastSummary, state: next)
        }
        state = next
    }

    /// A display preference only: nothing is queried again.
    package func select(headlineValue: HeadlineValue) {
        guard headlineValue != state.headlineValue else { return }
        preferences.headlineValue = headlineValue
        var next = state
        next.headlineValue = headlineValue
        state = next
    }

    /// A display preference only: nothing is queried again.
    package func select(densityColorScheme: DensityColorScheme) {
        guard densityColorScheme != state.densityColorScheme else { return }
        preferences.densityColorScheme = densityColorScheme
        var next = state
        next.densityColorScheme = densityColorScheme
        state = next
    }

    package func select(displayCurrency: DisplayCurrency) {
        guard !isDatabaseRestoreInProgress,
              !isDatabaseRecoveryActionLocked,
              state.lifecycle != .stopped,
              state.lifecycle != .shuttingDown,
              isDisplayCurrencyAvailable(displayCurrency) else { return }
        preferences.selectedDisplayCurrency = displayCurrency
        var next = state
        next.selectedDisplayCurrency = displayCurrency
        if let lastSummary {
            next.presentation = makePresentation(summary: lastSummary, state: next)
        }
        state = next
    }

    func normalizeDisplayCurrency(
        in state: inout AppPublishedState,
        for summary: UsageSummary
    ) {
        let currency = state.selectedDisplayCurrency
        guard currency != .usd,
              summary.exchangeRates?.rates[currency] == nil else { return }
        preferences.selectedDisplayCurrency = .usd
        state.selectedDisplayCurrency = .usd
    }

    package func confirmAndEnableDiscordPresence() async {
        preferences.discordPresenceConsentVersion = DiscordPresencePresentation.consentVersion
        await setDiscordPresenceEnabled(true)
    }

    package func setDiscordPresenceEnabled(_ enabled: Bool) async {
        guard !isDatabaseRestoreInProgress,
              !isDatabaseRecoveryActionLocked,
              state.lifecycle != .shuttingDown,
              state.lifecycle != .stopped else { return }
        guard !enabled || !discordPresenceRequiresConsent else { return }
        guard !enabled || discordPresence.isConfigured else { return }
        preferences.discordPresenceEnabled = enabled
        discordPresenceEnabled = enabled
        await discordPresence.setEnabled(enabled, activity: makeDiscordPresenceActivity())
    }

    package func retryDiscordPresence() async {
        guard discordPresenceEnabled else { return }
        if discordPresence.isEnabled {
            await discordPresence.update(makeDiscordPresenceActivity())
            await discordPresence.retry()
        } else {
            await discordPresence.setEnabled(true, activity: makeDiscordPresenceActivity())
        }
    }

    /// Opts in to or out of per-project detail.
    ///
    /// Turning it on runs a full inventory pass once any import in flight has finished, which backfills every
    /// surviving, already-granted log from where its replay stopped; usage totals are never recounted. Turning it
    /// off stops collection after the replay in flight and keeps what was collected.
    package func setProjectTracking(_ enabled: Bool) async {
        guard canChangeProjectTracking, enabled != projectTrackingEnabled else { return }
        preferences.projectTrackingEnabled = enabled
        projectTrackingEnabled = enabled
        var next = state
        next.projectDetail = enabled ? .on(nil) : .off
        commitState(next)
        await coordinator.setProjectDetailCollectionEnabled(enabled)
        guard enabled else { return }
        // An import already past some files would skip their replay; start a fresh inventory once none runs.
        while let activity { await activity.task.value }
        await refresh()
        if projectTrackingEnabled, state.projectDetail == .on(nil) {
            await queryUsageHistory()
        }
    }

    /// Turns tracking off, waits until no replay can write, then deletes every project label and bucket. Token
    /// totals, focus and pricing are untouched.
    package func deleteProjectDetail() async -> Bool {
        guard canChangeProjectTracking else { return false }
        preferences.projectTrackingEnabled = false
        projectTrackingEnabled = false
        var next = state
        next.projectDetail = .off
        commitState(next)
        await coordinator.setProjectDetailCollectionEnabled(false)
        do {
            try await ledger.deleteProjectDetail()
            return true
        } catch {
            publishWarning(.applicationFailure, message: "Project detail could not be deleted: \(Self.errorDescription(error))")
            return false
        }
    }

    private var canChangeProjectTracking: Bool {
        !isDatabaseRestoreInProgress
            && !isDatabaseRecoveryActionLocked
            && state.lifecycle != .shuttingDown
            && state.lifecycle != .stopped
    }

    package func discordBecameUnavailable() async {
        await discordPresence.discordBecameUnavailable()
    }

    func refreshDiscordPresenceForCalendarChange() async {
        guard discordPresenceEnabled else { return }
        await discordPresence.update(makeDiscordPresenceActivity())
    }

    /// Today's all-scope token total, independent of the selected token filter.
    func todayTokenTotal(at date: Date) -> Int64 {
        Self.todayTokenTotal(from: allTokenTodaySnapshot(for: state), at: date)
    }

    static func todayTokenTotal(from snapshot: UsageHistorySnapshot?, at date: Date) -> Int64 {
        guard let snapshot,
              snapshot.range == .today,
              snapshot.provider == nil,
              snapshot.currentInterval.contains(date) else { return 0 }
        return max(0, snapshot.breakdown.tokenTotal)
    }

    /// Adopts the zone or day the Mac is in now. The calendar is always kept, even while the ledger is busy, so a
    /// zone change is never lost; the re-query only runs when the ledger can answer it.
    package func refreshForCalendarChange(_ updatedCalendar: Calendar) async {
        calendar = updatedCalendar
        guard !isDatabaseRestoreInProgress,
              !isDatabaseRecoveryActionLocked,
              state.lifecycle == .ready else { return }
        refreshGitLines(maximumAge: 0)
        await queryUsagePresentations()
        if settingsState.pricing.coveragePeriod != nil {
            await refreshSettings()
        }
        await refreshDiscordPresenceForCalendarChange()
    }

    private func allTokenTodaySnapshot(for state: AppPublishedState) -> UsageHistorySnapshot? {
        if let today = state.historyState.snapshots?[.today], today.tokenScope == .all {
            return today
        }
        return state.allTokenTodaySnapshot
    }

    package func chooseSource(_ provider: Provider) async {
        guard !isDatabaseRecoveryActionLocked else { return }
        await startSourceMutation(.choose(provider))
    }

    /// Reads `provider`'s logs from `root`, which the user has just agreed to on the first-run screen.
    /// - Returns: `false` when that folder cannot be read; an earlier folder then stays in use.
    package func useSource(_ provider: Provider, at root: URL) async -> Bool {
        guard !isDatabaseRecoveryActionLocked else { return false }
        await startSourceMutation(.use(provider, root))
        return activeGrants[provider]?.root == root.standardizedFileURL
    }

    package func openDatabaseRecovery() {
        onOpenDatabaseRecovery?()
    }

    func historySnapshot(
        range: UsageHistoryRange,
        provider: Provider?,
        ignoreCache: Bool = false
    ) async throws -> UsageHistorySnapshot {
        if !ignoreCache,
           provider == nil,
           let cached = state.historyState.snapshots?[range],
           cached.tokenScope == state.selectedTokenScope {
            return cached
        }
        guard isReadyForSources else { throw AppUsageQueryError.historyUnavailable }
        return try await queryService.history(
            range: range,
            now: now(),
            calendar: calendar,
            provider: provider,
            tokenScope: state.selectedTokenScope
        )
    }

    @discardableResult
    package func shutdown() async -> Bool {
        if let shutdownTask {
            return await shutdownTask.value
        }
        terminationRecoveryGate = .terminating
        if let restoreActivity {
            await restoreActivity.task.value
        }
        if let preservationActivity {
            await preservationActivity.task.value
        }
        guard settingsState.databaseRecoveryDisposition != .preservationRetryRequired else {
            if terminationRecoveryGate == .terminating {
                terminationRecoveryGate = .idle
            }
            return false
        }
        if let shutdownTask {
            return await shutdownTask.value
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return true }
            let succeeded = await self.performShutdown()
            if !succeeded { self.shutdownTask = nil }
            return succeeded
        }
        shutdownTask = task
        let succeeded = await task.value
        if !succeeded, terminationRecoveryGate == .terminating {
            terminationRecoveryGate = .idle
        }
        return succeeded
    }

    private func performShutdown() async -> Bool {
        guard state.lifecycle != .stopped else { return true }

        guard case .success = await prepareForDatabaseRecovery() else {
            return false
        }

        await discordPresence.shutdown()
        publishStoppedState()
        return true
    }

    func reconcileDiscordPresence() async {
        guard discordPresenceEnabled else { return }
        guard !discordPresenceRequiresConsent else {
            preferences.discordPresenceEnabled = false
            discordPresenceEnabled = false
            await discordPresence.setEnabled(false, activity: makeDiscordPresenceActivity())
            return
        }
        let activity = makeDiscordPresenceActivity()
        if discordPresence.isEnabled {
            await discordPresence.update(activity)
        } else {
            await discordPresence.setEnabled(true, activity: activity)
        }
    }

    private func makeDiscordPresenceActivity() -> DiscordPresenceActivity {
        let date = now()
        let snapshot = allTokenTodaySnapshot(for: state)
        let isCurrent = snapshot?.currentInterval.contains(date) == true
        return DiscordPresencePresentation.activity(
            tokenTotal: todayTokenTotal(at: date),
            estimatedFocusMinutes: isCurrent ? snapshot?.workPatterns?.totalGradedFocusMinutes : 0,
            taskCount: isCurrent ? snapshot?.agentActivity.totals.tasks ?? 0 : 0
        )
    }

    func publishStoppedState() {
        lastSummary = nil
        var next = state
        next.lifecycle = .stopped
        next.presentation = nil
        next.historyState = .idle
        next.projectDetail = projectTrackingEnabled ? .on(nil) : .off
        next.allTokenTodaySnapshot = nil
        next.grantedProviders = []
        next.sourceFileCounts = [:]
        next.lastSuccessfulScans = [:]
        next.sourceHealth = [:]
        next.lastUpdated = nil
        next.isImporting = false
        next.onboardingRequired = false
        state = next
    }

    func prepareForDatabaseRecovery() async -> Result<Void, any Error> {
        if let recoveryBarrierTask {
            return await recoveryBarrierTask.value
        }
        let task = Task { @MainActor [weak self] () -> Result<Void, any Error> in
            guard let self else { return .success(()) }
            do {
                try await self.performRecoveryBarrier()
                return .success(())
            } catch {
                self.recoveryBarrierTask = nil
                return .failure(error)
            }
        }
        recoveryBarrierTask = task
        return await task.value
    }

    private func performRecoveryBarrier() async throws {
        isWriterQuiescing = true

        lifecycleGeneration &+= 1
        sourceMutationGeneration &+= 1
        readyGeneration = nil
        queryGeneration &+= 1
        historyQueryGeneration &+= 1
        historyRefreshWindowGeneration &+= 1
        historyRefreshPending = false
        historyPresentationConsumerCount = 0
        let startup = startupTask
        let currentActivity = activity?.task
        let currentSourceMutation = sourceMutation?.task
        let currentSettingsActivity = settingsActivity?.task
        let currentResultConsumer = resultConsumerTask
        let currentPricingUpdateConsumer = pricingUpdateConsumerTask
        let currentQueries = Array(inFlightQueries.values)
        let currentHistoryQueries = Array(inFlightHistoryQueries.values)
        let currentHistoryRefreshWindow = historyRefreshWindowTask
        let currentGitLinesRead = gitLinesReadTask
        gitLinesReadGeneration &+= 1
        currentGitLinesRead?.cancel()
        startup?.cancel()
        currentActivity?.cancel()
        currentSourceMutation?.cancel()
        currentResultConsumer?.cancel()
        currentPricingUpdateConsumer?.cancel()
        currentQueries.forEach { $0.cancel() }
        currentHistoryQueries.forEach { $0.cancel() }
        currentHistoryRefreshWindow?.cancel()
        pendingIngestionResults.removeAll()
        knownIngestionResults.removeAll()
        settleAllIngestionWaiters()
        inFlightCoordinatorInventoryRequests = 0
        var next = state
        next.lifecycle = .shuttingDown
        next.isImporting = false
        next.onboardingRequired = false
        state = next

        // First: the import may take a while to stop, and no request may start in the meantime.
        await online.stop()
        await coordinator.stop()
        await startup?.value
        await currentActivity?.value
        await currentSourceMutation?.value
        await currentSettingsActivity?.value
        await currentResultConsumer?.value
        await currentPricingUpdateConsumer?.value
        for query in currentQueries { _ = await query.value }
        for query in currentHistoryQueries { _ = await query.value }
        await currentHistoryRefreshWindow?.value
        await currentGitLinesRead?.value
        gitLinesReadTask = nil

        await coordinator.stop()
        let remainingQueries = Array(inFlightQueries.values)
        remainingQueries.forEach { $0.cancel() }
        for query in remainingQueries { _ = await query.value }
        try await pricingInbox.quiesce()
        try await pricingInbox.stop()
        let finalQueries = Array(inFlightQueries.values)
        finalQueries.forEach { $0.cancel() }
        for query in finalQueries { _ = await query.value }
        await settingsActivity?.task.value
        coordinatorStatus = .inactive
        inboxStatus = .inactive
        startupTask = nil
        activity = nil
        sourceMutation = nil
        settingsActivity = nil
        resultConsumerTask = nil
        pricingUpdateConsumerTask = nil
        lastAppliedSequence.removeAll()
        isProcessingIngestionResults = false
        inFlightQueries.removeAll()
        inFlightHistoryQueries.removeAll()
        historyRefreshWindowTask = nil
        closeActiveGrants()
        try await ledger.shutdown()
    }

}

enum TerminationRecoveryGate: Equatable {
    case idle
    case restoring
    case preserving
    case terminating
}
