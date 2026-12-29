import Foundation
@testable import TokenboardAppLogic
import TokenboardCore

/// `AppModel` on a system that offers nothing: no folder is chosen, nothing is copied, shown or notified.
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
            notifications: notifications ?? NotificationHub(makeNotifier: { nil }),
            screenLock: NoScreenLock(),
            gitLines: gitLines,
            onlineChecks: onlineChecks,
            currentVersion: currentVersion,
            now: now,
            calendar: calendar,
            discovery: discovery,
            sourcePicker: sourcePicker ?? NoSystem(),
            pasteboard: pasteboard ?? NoSystem(),
            localDataRevealer: localDataRevealer ?? NoSystem(),
            databaseRecovery: databaseRecovery,
            historyRefreshClock: historyRefreshClock,
            visibleHistoryRefreshInterval: visibleHistoryRefreshInterval,
            hiddenHistoryRefreshInterval: hiddenHistoryRefreshInterval
        )
    }
}

@MainActor
private final class NoSystem: AppSourcePicking, AppPlainTextCopying, AppLocalDataRevealing {
    func select(provider: Provider) throws -> URL? { nil }
    func replace(with value: String) -> Bool { false }
    func reveal(_ urls: [URL]) {}
}

@MainActor
private final class NoScreenLock: ScreenLockMonitoring {
    let isLocked = false
    func start(onChange: @escaping @MainActor (Bool) -> Void) {}
    func stop() {}
}
