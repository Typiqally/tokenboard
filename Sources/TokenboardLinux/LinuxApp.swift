import CGtk
import Foundation
import TokenboardAppLogic
import TokenboardCore
import TokenboardLinuxSystem

/// Owns everything the app is made of, from its start to its end: the model, the tray icon and the window.
@MainActor
final class LinuxApp {
    private static let logger = CoreLogger(subsystem: BuildInfo.bundleIdentifier, category: "app")

    private let application: UnsafeMutablePointer<GtkApplication>
    private let installation: Installation
    private let desktop = Desktop.current
    private let autostart: AutostartEntry
    private let dialogs = Dialogs()
    private var startsInBackground: Bool
    private var running: Running?
    private var failure: Widget?
    private var isQuitting = false
    private var isAskingAboutOnlineChecks = false

    /// What exists once the ledger is open.
    private struct Running {
        let model: AppModel
        let window: MainWindow
        let tray: TrayIcon?
        let notifier: DesktopNotifier?
        let events: SystemEvents
        let colorScheme: ColorSchemePreference?
    }

    /// - Parameter inBackground: starts with the tray icon alone, as at login.
    init(application: UnsafeMutablePointer<GtkApplication>, installation: Installation, inBackground: Bool) {
        self.application = application
        self.installation = installation
        startsInBackground = inBackground
        autostart = AutostartEntry(executable: installation.executable)
        connect(application, "startup") { [weak self] in self?.start() }
        connect(application, "activate") { [weak self] in self?.activate() }
    }

    // MARK: Starting

    private func start() {
        MainLoop.serveMainQueue()
        // Without a window GTK would end the app.
        g_application_hold(tb_application(application))
        endOnSignals()
        do {
            running = try makeRunning()
        } catch {
            Self.logger.error("Startup failed: \(String(describing: error), privacy: .public)")
            showFailure(error)
            return
        }
        guard let model = running?.model else { return }
        Task {
            await model.prepareNotifications()
        }
        Task { await model.start() }
    }

    /// The launcher, a second start, and a click on a notification all come here.
    private func activate() {
        if startsInBackground {
            startsInBackground = false
            return
        }
        if let failure { gtk_window_present(tb_window(failure)) }
        guard let running else { return }
        Task {
            await Self.settle(running)
            running.window.show()
        }
    }

    /// The day belongs beside the icon, the first run in the middle, and a moment after the start neither is known.
    /// Returns once both are, and after a second in any case.
    private static func settle(_ running: Running) async {
        let end = ContinuousClock.now.advanced(by: .seconds(1))
        await running.tray?.settle()
        while running.model.isStarting, ContinuousClock.now < end,
              (try? await Task.sleep(for: .milliseconds(10))) != nil {}
    }

    private func makeRunning() throws -> Running {
        let sessionBus = DBusConnection(.session), systemBus = DBusConnection(.system)
        let environment = ProcessInfo.processInfo.environment
        let notifier = sessionBus.map { DesktopNotifier(bus: $0) }
        let data = UserDirectories.tokenboard(environment: environment)
        try UserDirectories.makePrivate(data)
        let services = try AppServices(
            paths: ApplicationPaths(root: data),
            bundledCatalog: installation.pricingCatalog
        )
        // Named, or the settings would follow the program's file name.
        let defaults = SavedDefaults(suiteName: BuildInfo.bundleIdentifier) ?? .standard
        let about = installation.about
        let model = AppModel(
            ledger: services.ledger,
            queryService: services.queryService,
            coordinator: services.coordinator,
            pricingInbox: services.pricingInbox,
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: PathAccess()),
            preferences: AppPreferences(defaults: defaults),
            bundledCatalogData: services.bundledCatalogData,
            applicationPaths: services.paths,
            discordPresence: DiscordPresenceCoordinator(
                configuration: about?.discordApplicationID.flatMap(DiscordApplicationConfiguration.init),
                client: DiscordIPCClient()
            ),
            notifications: NotificationHub(makeNotifier: { notifier }),
            screenLock: SessionLockMonitor(bus: systemBus),
            gitLines: services.gitLines,
            onlineChecks: GitHubChecks(),
            currentVersion: about.flatMap { ReleaseVersion($0.version) },
            sourcePicker: dialogs,
            pasteboard: DisplayClipboard(),
            localDataRevealer: FileRevealer(bus: sessionBus)
        )
        gtk_window_set_default_icon_name(BuildInfo.bundleIdentifier)
        let window = MainWindow(
            application: application,
            model: model,
            placement: TrayPlacement(desktop: desktop),
            firstRun: FirstRun(model: model, home: UserDirectories.home(environment: environment)),
            recover: { [weak self] in self?.recover($0) },
            makeSettings: { [unowned self] in makeSettings() }
        )
        model.onOpenDatabaseRecovery = { [weak window] in window?.show() }
        dialogs.parent = window.widget
        window.isHeldOpen = { [dialogs] in dialogs.isOpen }
        window.onShow = { [weak self] in self?.windowDidShow() }

        let tray = sessionBus.flatMap { makeTray(on: $0, model: model, window: window) }
        window.hasTray = { [weak tray] in tray?.isShown == true }
        // A desktop still starting at login may have been too busy to say whether it shows notifications.
        tray?.onPresenceChange = { isShown in
            guard isShown else { return }
            Task { await model.refreshNotificationPermission() }
        }
        model.observeState { [weak window] _ in
            window?.update()
            tray?.show(Self.appearance(model))
        }
        // The dial fills against the daily limit, so it follows the workload settings too.
        model.workload.observeSettings { [weak window] _ in
            window?.update()
            tray?.show(Self.appearance(model))
        }
        model.notifications.onOpen = { [weak window] in window?.show() }
        model.alerts.onShowRelease = { FileRevealer.open(PublishedRelease.page(for: $0)) }

        let events = SystemEvents(systemBus: systemBus, runtimeFolder: environment["XDG_RUNTIME_DIR"])
        events.onCalendarChange = { Task { await model.refreshForCalendarChange(ViewingCalendar.current()) } }
        events.onWake = { Task { await model.retryDiscordPresence() } }
        events.onDiscordChange = { isRunning in
            Task {
                guard isRunning else { return await model.discordBecameUnavailable() }
                // Its socket appears a moment before it answers.
                try? await Task.sleep(for: .seconds(1))
                await model.retryDiscordPresence()
            }
        }
        return Running(
            model: model, window: window, tray: tray, notifier: notifier, events: events,
            colorScheme: sessionBus.map { ColorSchemePreference(bus: $0) { [weak window] in window?.use(isDark: $0) } }
        )
    }

    // MARK: Tray

    private func makeTray(on bus: DBusConnection, model: AppModel, window: MainWindow) -> TrayIcon? {
        do {
            return try TrayIcon(
                bus: bus,
                desktop: desktop,
                iconThemePath: installation.iconThemePath(),
                appearance: Self.appearance(model),
                toolTip: { TrayToolTip.make(Self.presentation(model), value: model.state.menuBarValue) },
                menu: {
                    let now = Date()
                    return TrayMenu.entries(
                        Self.presentation(model), workload: model.workload.presentation(selectedDay: now, now: now)
                    )
                },
                onActivate: { [weak window] token in
                    guard let window else { return }
                    // The click that took the focus from it has closed it already.
                    if window.isShown || window.hasJustLeft { window.close() } else { window.show(activationToken: token) }
                },
                perform: { [weak self, weak window] command in
                    switch command {
                    case let .open(page): window?.show(page)
                    case .refresh: window?.refresh()
                    case .quit: self?.quit()
                    }
                }
            )
        } catch {
            // The window still opens from the launcher.
            Self.logger.error("No tray icon: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private static func presentation(_ model: AppModel) -> WorkdayPopoverPresentation {
        .make(state: model.state, dayOffset: 0, now: Date(), calendar: model.calendar)
    }

    private static func appearance(_ model: AppModel) -> TrayAppearance {
        let status = StatusItemPresentation.make(
            state: model.state, now: Date(), dailyLimitMinutes: model.workload.settings.dailyLimitMinutes
        )
        return TrayAppearance(
            iconName: TrayGlyph.name(status.symbol), label: status.title, spoken: status.accessibilityLabel
        )
    }

    // MARK: Settings

    private func makeSettings() -> SettingsPopover {
        guard let running else { return SettingsPopover([]) { _ in } }
        let model = running.model
        let entries = SettingsMenu.entries(
            .make(model: model, launchAtLogin: autostart.isEnabled),
            wording: .current,
            // Without a tray there is no place where the choice would show.
            statusValue: running.tray?.isShown != true ? nil
                : desktop.showsTrayLabel ? SystemWording.current.statusValue : "Tooltip Shows"
        )
        Task { await model.refreshSettings() }
        return SettingsPopover(entries) { [weak self] command in
            guard let self else { return }
            SettingsCommandRouter(model: model, host: self).perform(command)
        }
    }

    private func recover(_ action: DatabaseRecoveryPresentation.Action) {
        guard let model = running?.model else { return }
        switch action {
        case let .restore(backup):
            confirm(DatabaseRecoveryPresentation.confirmation(for: backup)) { Task { await model.restoreBackup(backup) } }
        case .retryPreservation:
            Task { await model.retryDatabasePreservation() }
        case .quit:
            quit()
        }
    }

    private func windowDidShow() {
        guard let model = running?.model else { return }
        Task { await model.refreshNotificationPermission() }
        guard model.needsOnlineCheckNotice, !isAskingAboutOnlineChecks else { return }
        isAskingAboutOnlineChecks = true
        Task {
            let answer = await dialogs.ask(
                OnlineCheckDisclosure.title, OnlineCheckDisclosure.message,
                answers: [OnlineCheckDisclosure.stayOffline, OnlineCheckDisclosure.allow], preferred: 1
            )
            isAskingAboutOnlineChecks = false
            switch answer {
            case 0: model.online.acknowledgeDisclosure(.offline)
            // A check already turned off stays off.
            case 1: model.online.acknowledgeDisclosure(model.online.settings.isOffline ? .default : nil)
            // Dismissed unanswered; asked again next time.
            default: break
            }
        }
    }

    // MARK: Ending

    /// Finishes what is being written, then ends. Not while the only copy of a damaged ledger is held by this process:
    /// the window says so and offers to try again.
    func quit() {
        guard !isQuitting else { return }
        if let running, running.model.databaseRecoveryPreservationRetryRequired { return running.window.show() }
        isQuitting = true
        // An open picker holds up a change of folder, which the model waits for.
        dialogs.cancelAll()
        Task {
            if let running, await !running.model.shutdown() {
                // A restore that was still under way can end like this.
                if running.model.databaseRecoveryPreservationRetryRequired {
                    isQuitting = false
                    dialogs.goOn()
                    return running.window.show()
                }
                // The ledger's own journal keeps it whole.
                Self.logger.error("Quitting although the ledger did not close cleanly")
            }
            await running?.notifier?.withdrawAll()
            g_application_quit(tb_application(application))
        }
    }

    /// Logging out and `kill` end the app as Quit does.
    private func endOnSignals() {
        for signal in [SIGTERM, SIGINT, SIGHUP] {
            g_unix_signal_add_full(G_PRIORITY_DEFAULT, signal, { data in
                Callback.run(data)
                return 1
            }, Callback { [weak self] in self?.quit() }.retained, { Callback.release($0) })
        }
    }

    private func showFailure(_ error: any Error) {
        let window = gtk_application_window_new(application)!.styled("tokenboard")
        gtk_window_set_title(tb_window(window), "Tokenboard")
        gtk_window_set_resizable(tb_window(window), 0)
        gtk_window_set_child(tb_window(window), Widget.column(spacing: 12, [
            .row(spacing: 8, [.icon(.warning, style: "mark"), .label("Tokenboard couldn't start", style: "title")]),
            .paragraph(AppModel.errorDescription(error)),
            .button(.label("Quit Tokenboard")) { [weak self] in self?.quit() }.aligned(GTK_ALIGN_START),
        ]).styled("page").sized(width: Int(Look.width)))
        window.on("destroy") { [weak self] in self?.quit() }
        failure = window
        gtk_window_present(tb_window(window))
    }
}

extension LinuxApp: SettingsCommandHost {
    func confirm(_ prompt: ConfirmationPrompt, then action: @escaping @MainActor () -> Void) {
        Task {
            let answer = await dialogs.ask(
                prompt.title, prompt.message, answers: ["Cancel", prompt.confirm],
                // Return must not delete anything.
                preferred: prompt.isDestructive ? 0 : 1
            )
            if answer == 1 { action() }
        }
    }

    func showProblem(title: String, message: String) { dialogs.tell(title, message) }

    /// Dialogs stand over the window here, so it stays.
    func closePopover() {}

    func toggleLaunchAtLogin() throws { try autostart.setEnabled(!autostart.isEnabled) }

    /// Linux asks no permission, so the menu never offers this.
    func openNotificationSettings() {}

    func openReleasePage(for version: ReleaseVersion) { FileRevealer.open(PublishedRelease.page(for: version)) }

    func showAbout() { dialogs.showAbout(version: installation.about?.version ?? "Development build") }
}
