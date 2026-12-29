import AppKit
import Combine
import TokenboardAppLogic
import TokenboardCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var statusItemController: StatusItemController?
    private var onboardingController: OnboardingWindowController?
    private var recoveryController: DatabaseRecoveryWindowController?
    /// What the onboarding window was last told; `nil` before the first state.
    private var isOnboardingShown: Bool?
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
            let gitLines = GitLineService(counter: GitLineCounter(), store: ledger)
            let scanner = IncrementalScanner(ledger: ledger, projectDetail: ledger, repositoryDiscovery: gitLines)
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
                discordPresence: discordPresence,
                gitLines: gitLines
            )
            self.model = model
            statusItemController = StatusItemController(model: model)
            let onboardingController = OnboardingWindowController(model: model)
            self.onboardingController = onboardingController
            let recoveryController = DatabaseRecoveryWindowController(model: model)
            self.recoveryController = recoveryController
            model.onOpenDatabaseRecovery = { [weak recoveryController] in
                recoveryController?.show()
            }
            model.observeState { [weak self] state in
                self?.updateOnboarding(isRequired: state.onboardingRequired)
            }
            observeDiscordLifecycle(model: model)
            observeCalendarChanges(model: model)
            Task { await model.start() }
        } catch {
            statusItemController = StatusItemController(startupError: error)
        }
    }

    /// Only a change reaches the window, so a window the user closed stays closed.
    private func updateOnboarding(isRequired: Bool) {
        guard isRequired != isOnboardingShown else { return }
        isOnboardingShown = isRequired
        onboardingController?.update(isRequired: isRequired)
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
