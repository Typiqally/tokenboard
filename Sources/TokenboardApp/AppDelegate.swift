import AppKit
import Combine
import TokenboardCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var popoverController: RichPopoverController?
    private var onboardingController: OnboardingWindowController?
    private var settingsController: SettingsWindowController?
    private var historyController: HistoryWindowController?
    private var onboardingObservation: AnyCancellable?
    private var discordObservations: Set<AnyCancellable> = []
    private var calendarObservations: Set<AnyCancellable> = []
    private var terminationPending = false

    override init() {
        super.init()
    }

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let paths = try ApplicationPaths.resolve()
            let bundledCatalogURL = try bundledCatalogURL()
            let bundledCatalogData = try Data(contentsOf: bundledCatalogURL)
            let ledger = try SQLiteLedger(databaseURL: paths.ledger, backupDirectory: paths.backups)
            let scanner = IncrementalScanner(ledger: ledger)
            let coordinator = IngestionCoordinator(scanner: scanner)
            let pricingInbox = PricingInbox(
                ledger: ledger,
                applicationSupportDirectory: paths.root,
                bundledCatalogData: bundledCatalogData
            )
            let preferences = AppPreferences()
            let grantStore = SourceGrantStore()
            let discordPresence = DiscordPresenceCoordinator(
                configuration: DiscordApplicationConfiguration.load(),
                client: DiscordIPCClient()
            )
            let model = AppModel(
                ledger: ledger,
                queryService: UsageQueryService(ledger: ledger),
                coordinator: coordinator,
                pricingInbox: pricingInbox,
                grantStore: grantStore,
                preferences: preferences,
                bundledCatalogData: bundledCatalogData,
                applicationPaths: paths,
                discordPresence: discordPresence
            )
            self.model = model
            popoverController = RichPopoverController(model: model)
            let onboardingController = OnboardingWindowController(model: model)
            self.onboardingController = onboardingController
            let settingsController = SettingsWindowController(model: model)
            self.settingsController = settingsController
            let historyController = HistoryWindowController(model: model)
            self.historyController = historyController
            model.onOpenSettings = { [weak settingsController] in
                settingsController?.show(section: .general)
            }
            model.onOpenPricing = { [weak settingsController] in
                settingsController?.show(section: .pricing)
            }
            model.onOpenHistory = { [weak historyController] request in
                historyController?.show(request)
            }
            onboardingObservation = model.$state
                .map(\.onboardingRequired)
                .removeDuplicates()
                .sink { [weak self] required in
                    self?.onboardingController?.update(isRequired: required)
                }
            observeDiscordLifecycle(model: model)
            observeCalendarChanges(model: model)
            Task { await model.start() }
        } catch {
            popoverController = RichPopoverController(startupError: error)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model != nil else { return .terminateNow }
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        Task {
            let shutdownSucceeded = await shutdownForTermination()
            if !shutdownSucceeded { terminationPending = false }
            sender.reply(toApplicationShouldTerminate: shutdownSucceeded)
        }
        return .terminateLater
    }

    func shutdownForTermination() async -> Bool {
        guard let model else { return true }
        return await model.shutdown()
    }

    private func bundledCatalogURL() throws -> URL {
        guard let url = Bundle.main.url(
            forResource: "tokenboard-pricing",
            withExtension: "json"
        ) else {
            throw AppStartupError.missingBundledCatalog
        }
        return url
    }

    func observeDiscordLifecycle(
        model: AppModel,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        workspaceCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .compactMap(Self.runningApplication(from:))
            .filter(Self.isOfficialDiscord)
            .sink { _ in
                Task { @MainActor [weak model] in
                    try? await Task.sleep(for: .seconds(1))
                    await model?.retryDiscordPresence()
                }
            }
            .store(in: &discordObservations)

        workspaceCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .compactMap(Self.runningApplication(from:))
            .filter(Self.isOfficialDiscord)
            .sink { _ in
                Task { @MainActor [weak model] in
                    await model?.discordBecameUnavailable()
                }
            }
            .store(in: &discordObservations)

        workspaceCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { _ in
                Task { @MainActor [weak model] in
                    await model?.retryDiscordPresence()
                }
            }
            .store(in: &discordObservations)

    }

    /// The one observer of day and zone changes. The model re-cuts every surface, Discord included, in the zone
    /// the Mac is in now.
    func observeCalendarChanges(
        model: AppModel,
        calendarCenter: NotificationCenter = .default,
        currentCalendar: @escaping @MainActor () -> Calendar = ViewingCalendar.current
    ) {
        calendarCenter.publisher(for: .NSCalendarDayChanged)
            .merge(with: calendarCenter.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak model] _ in
                Task { @MainActor in
                    await model?.refreshForCalendarChange(currentCalendar())
                }
            }
            .store(in: &calendarObservations)
    }

    private static func runningApplication(from notification: Notification) -> NSRunningApplication? {
        notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    private static func isOfficialDiscord(_ application: NSRunningApplication) -> Bool {
        application.bundleIdentifier?.hasPrefix("com.hnc.Discord") == true
    }
}

private enum AppStartupError: Error {
    case missingBundledCatalog
}
