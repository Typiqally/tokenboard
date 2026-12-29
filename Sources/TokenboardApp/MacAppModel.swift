import Foundation
import TokenboardAppLogic
import TokenboardCore

/// The app model with what macOS provides: the folder picker, clipboard, Finder, notifications and screen lock.
extension AppModel {
    convenience init(
        ledger: any AppLedgerRuntime,
        queryService: any AppUsageQuerying,
        coordinator: any AppIngestionCoordinating,
        pricingInbox: any AppPricingInboxWatching,
        grantStore: SourceGrantStore,
        preferences: AppPreferences,
        bundledCatalogData: Data,
        applicationPaths: ApplicationPaths,
        discordPresence: DiscordPresenceCoordinator? = nil,
        notifications: NotificationHub? = nil,
        gitLines: (any AppGitLineReading)? = nil,
        onlineChecks: (any OnlineCheckFetching)? = nil,
        currentVersion: ReleaseVersion? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = ViewingCalendar.current(),
        discovery: any LogDiscovering = LogDiscovery(),
        sourcePicker: (any AppSourcePicking)? = nil,
        pasteboard: (any AppPlainTextCopying)? = nil,
        localDataRevealer: (any AppLocalDataRevealing)? = nil,
        databaseRecovery: (any AppDatabaseRecovering)? = nil,
        historyRefreshClock: any IngestionClock = ContinuousIngestionClock(),
        visibleHistoryRefreshInterval: Duration = AppModel.productionVisibleHistoryRefreshInterval,
        hiddenHistoryRefreshInterval: Duration = AppModel.productionHiddenHistoryRefreshInterval
    ) {
        self.init(
            ledger: ledger,
            queryService: queryService,
            coordinator: coordinator,
            pricingInbox: pricingInbox,
            grantStore: grantStore,
            preferences: preferences,
            bundledCatalogData: bundledCatalogData,
            applicationPaths: applicationPaths,
            discordPresence: discordPresence,
            notifications: notifications ?? NotificationHub(),
            screenLock: DistributedScreenLockMonitor(),
            gitLines: gitLines,
            onlineChecks: onlineChecks,
            currentVersion: currentVersion,
            now: now,
            calendar: calendar,
            discovery: discovery,
            sourcePicker: sourcePicker ?? SourceGrantController(),
            pasteboard: pasteboard ?? GeneralPasteboardTextCopier(),
            localDataRevealer: localDataRevealer ?? WorkspaceLocalDataRevealer(),
            databaseRecovery: databaseRecovery,
            historyRefreshClock: historyRefreshClock,
            visibleHistoryRefreshInterval: visibleHistoryRefreshInterval,
            hiddenHistoryRefreshInterval: hiddenHistoryRefreshInterval
        )
    }
}
