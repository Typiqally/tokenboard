import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore
import TokenboardWindowsSystem

/// Owns everything the app is made of, from its start to its end: the model, the tray icon and the windows.
@MainActor
final class WindowsApp {
    private static let logger = CoreLogger(subsystem: BuildInfo.bundleIdentifier, category: "app")

    private let installation: Installation
    private let events: SystemEvents
    private let theme = Theme()
    private let desktop = Desktop()
    private let startup: StartupEntry
    private let dialogs: Dialogs
    private let startsInBackground: Bool
    private var running: Running?
    private var trayShown: TrayFace?
    /// A click on the icon takes the keyboard from the popover, which closes it before the click arrives.
    private var closedByIcon: ContinuousClock.Instant?
    private var isQuitting = false
    private var isAskingAboutOnlineChecks = false

    /// What exists once the ledger is open.
    private struct Running {
        let model: AppModel
        let day: DayWindow
        let setup: SetupWindow
    }

    /// What the tray icon shows; it is drawn again only when this changes.
    private struct TrayFace: Equatable {
        let glyph: String
        let toolTip: String
        let isDark: Bool
        let size: Int32
    }

    /// - Parameter inBackground: starts with the tray icon alone, as with Windows.
    init(installation: Installation, events: SystemEvents, inBackground: Bool) {
        self.installation = installation
        self.events = events
        startsInBackground = inBackground
        startup = StartupEntry(executable: installation.executable)
        dialogs = Dialogs(theme: theme)
    }

    // MARK: Starting

    func start() {
        events.onEnding = { [weak self] in self?.quit() }
        do {
            running = try makeRunning()
        } catch {
            Self.logger.error("Startup failed: \(String(describing: error), privacy: .public)")
            Task {
                _ = await dialogs.ask(
                    "Tokenboard couldn't start", AppModel.errorDescription(error), answers: ["Quit Tokenboard"], preferred: 0
                )
                quit()
            }
            return
        }
        guard let model = running?.model else { return }
        startup.refresh()
        showTray()
        connect(model)
        Task { await model.prepareNotifications() }
        Task {
            await model.start()
            // A first start says hello, also when Windows was what started it.
            if !startsInBackground || model.onboardingRequired { open() }
        }
    }

    private func makeRunning() throws -> Running {
        let services = try AppServices(
            paths: ApplicationPaths(root: UserDirectories.tokenboard()), bundledCatalog: installation.pricingCatalog
        )
        // Named, or the settings would follow the program's file name.
        let defaults = SavedDefaults(suiteName: BuildInfo.bundleIdentifier) ?? .standard
        let about = installation.about, picture = installation.picture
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
            // Windows keeps the app's name and picture for them, which only an installed copy should leave behind.
            notifications: NotificationHub(makeNotifier: { about == nil ? nil : ToastNotifier(picture: picture) }),
            screenLock: events.screenLock,
            gitLines: services.gitLines,
            onlineChecks: Self.onlineChecks,
            currentVersion: about.flatMap { ReleaseVersion($0.version) },
            sourcePicker: dialogs,
            pasteboard: Clipboard(),
            localDataRevealer: desktop
        )
        let firstRun = FirstRun(model: model, home: FileManager.default.homeDirectoryForCurrentUser)
        return Running(
            model: model, day: DayWindow(model: model, theme: theme),
            setup: SetupWindow(model: model, firstRun: firstRun, theme: theme) { [weak self] in self?.recover($0) }
        )
    }

    private static var onlineChecks: (any OnlineCheckFetching)? {
        #if os(Windows)
        CurlChecks.system
        #else
        nil
        #endif
    }

    private func connect(_ model: AppModel) {
        guard let running else { return }
        let day = running.day, setup = running.setup
        dialogs.parent = { setup.surface }
        day.onShow = { [weak self] in self?.dayDidShow() }
        day.openMenu = { [weak self] window, button in self?.showSettings(in: window, beside: button) }
        day.onLostFocus = { [weak self] in
            if tbw_tray_is_pointed_at() != 0 { self?.closedByIcon = .now }
        }
        model.onOpenDatabaseRecovery = { [weak self] in self?.open() }
        model.observeState { [weak self] _ in self?.stateChanged() }
        // The dial fills against the daily limit, so it follows the workload settings too.
        model.workload.observeSettings { [weak self] _ in self?.stateChanged() }
        model.observeSettings { [weak self] in self?.watchForDiscord() }
        model.notifications.onOpen = { [weak self] in self?.open() }
        model.alerts.onShowRelease = { [desktop] in desktop.open(PublishedRelease.page(for: $0)) }

        events.onCalendarChange = { Task { await model.refreshForCalendarChange(ViewingCalendar.current()) } }
        events.onWake = { Task { await model.retryDiscordPresence() } }
        events.onAppearanceChange = { [weak self] in self?.appearanceChanged() }
        events.onOpenedAgain = { [weak self] in self?.open() }
        events.onTrayClick = { [weak self] in self?.iconClicked() }
        events.onTrayMenu = { [weak self] in self?.showTrayMenu(x: $0, y: $1) }
        events.onProgramStart = {
            Task {
                // Its connection appears a moment after its window.
                try? await Task.sleep(for: .seconds(5))
                await model.retryDiscordPresence()
            }
        }
        events.onProgramEnd = { Task { await model.discordBecameUnavailable() } }
        watchForDiscord()
        // Taking away the last folder ends the day too.
        model.observeChanges(of: { $0.onboardingRequired }) { [weak self] isRequired in if isRequired { self?.open() } }
    }

    /// Only for someone who shares there; otherwise other programs' windows are none of the app's business.
    private func watchForDiscord() {
        events.watch(for: running?.model.discordPresenceEnabled == true ? "Discord" : nil)
    }

    // MARK: Windows

    /// The day, or what comes before it.
    private func open(_ page: PopoverPage? = nil) {
        guard let running, !isQuitting else { return }
        if running.setup.isNeeded {
            running.day.close()
            running.setup.show()
        } else {
            running.day.show(page)
        }
    }

    private func stateChanged() {
        guard let running, !isQuitting else { return }
        showTray()
        // A ledger that turns out damaged, say.
        if running.day.isShown, running.setup.isNeeded { return open() }
        running.day.update()
        guard running.setup.surface != nil else { return }
        if running.setup.isNeeded {
            running.setup.update()
        } else {
            // What the window was for is done; the day takes its place.
            if let surface = running.setup.surface { dialogs.close(over: surface) }
            running.setup.close()
            open()
        }
    }

    private func appearanceChanged() {
        theme.reload()
        showTray()
        running?.day.useTheme()
        running?.setup.useTheme()
        dialogs.useTheme()
    }

    private func dayDidShow() {
        guard let model = running?.model else { return }
        Task { await model.refreshNotificationPermission() }
        guard model.needsOnlineCheckNotice, !isAskingAboutOnlineChecks else { return }
        isAskingAboutOnlineChecks = true
        Task {
            let answer = await dialogs.ask(
                OnlineCheckDisclosure.title, OnlineCheckDisclosure.message,
                answers: [OnlineCheckDisclosure.allow, OnlineCheckDisclosure.stayOffline], preferred: 0
            )
            isAskingAboutOnlineChecks = false
            switch answer {
            // A check already turned off stays off.
            case 0: model.online.acknowledgeDisclosure(model.online.settings.isOffline ? .default : nil)
            case 1: model.online.acknowledgeDisclosure(.offline)
            // Closed unanswered; asked again next time.
            default: return
            }
            // The question took the keyboard from the day, which closed it.
            open()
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

    // MARK: Tray

    private func showTray() {
        guard let model = running?.model else { return }
        let now = Date()
        let status = StatusItemPresentation.make(
            state: model.state, now: now, dailyLimitMinutes: model.workload.settings.dailyLimitMinutes
        )
        let day = WorkdayPopoverPresentation.make(state: model.state, dayOffset: 0, now: now, calendar: model.calendar)
        let tip = TrayToolTip.make(day, value: model.state.menuBarValue)
        let face = TrayFace(
            glyph: TrayGlyph.name(status.symbol), toolTip: "\(tip.title)\n\(tip.body)", isDark: theme.isTaskbarDark,
            size: tbw_tray_icon_size()
        )
        guard face != trayShown else { return }
        let pixels = DialPicture.pixels(for: status.symbol, size: Int(face.size), isDark: face.isDark)
        guard tbw_tray_show(pixels, face.size, face.toolTip) == 0 else {
            // The app still opens from the Start menu, and the next change tries again.
            return Self.logger.error("Windows did not take the tray icon")
        }
        trayShown = face
    }

    private func iconClicked() {
        defer { closedByIcon = nil }
        guard let day = running?.day else { return }
        if day.isShown { return day.close() }
        if let closedByIcon, closedByIcon.duration(to: .now) < .seconds(1) { return }
        open()
    }

    private func showTrayMenu(x: Double, y: Double) {
        guard let running, !isQuitting else { return }
        let entries = TrayCommand.entries(settingsEntries(running.model))
        switch Menus.choose(entries, in: nil, beside: Rect(x: x, y: y, width: 0, height: 0)) {
        case let .tray(.open(page)): open(page)
        case .tray(.refresh): Task { await running.model.refresh() }
        case .tray(.quit): quit()
        case let .settings(command): perform(command, running.model)
        case nil: break
        }
    }

    // MARK: Settings

    private func settingsEntries(_ model: AppModel) -> [SettingsMenu.Entry] {
        Task { await model.refreshSettings() }
        return SettingsMenu.entries(
            .make(model: model, launchAtLogin: startup.isEnabled), wording: .windows,
            statusValue: SystemWording.windows.statusValue
        )
    }

    private func showSettings(in window: OpaquePointer, beside button: Rect) {
        guard let model = running?.model,
              let command = Menus.choose(settingsEntries(model), in: window, beside: button) else { return }
        perform(command, model)
    }

    private func perform(_ command: SettingsMenuCommand, _ model: AppModel) {
        SettingsCommandRouter(model: model, host: self).perform(command)
    }

    // MARK: Ending

    /// Finishes what is being written, then ends. Not while the only copy of a damaged ledger is held by this program:
    /// its window says so and offers to try again.
    func quit() {
        guard !isQuitting else { return }
        if running?.model.databaseRecoveryPreservationRetryRequired == true { return open() }
        isQuitting = true
        running?.day.close()
        // An open picker holds up a change of folder, which the model waits for.
        dialogs.cancelAll()
        Task {
            if let model = running?.model, await !model.shutdown() {
                if model.databaseRecoveryPreservationRetryRequired {
                    isQuitting = false
                    dialogs.goOn()
                    return open()
                }
                // The ledger's own journal keeps it whole.
                Self.logger.error("Quitting although the ledger did not close cleanly")
            }
            // Not before the dialogs that stand on it are gone.
            running?.setup.close()
            tbw_quit(0)
        }
    }
}

extension WindowsApp: SettingsCommandHost {
    func confirm(_ prompt: ConfirmationPrompt, then action: @escaping @MainActor () -> Void) {
        Task {
            // Return must not delete anything.
            let answer = await dialogs.ask(
                prompt.title, prompt.message, answers: [prompt.confirm, "Cancel"], preferred: prompt.isDestructive ? 1 : 0
            )
            if answer == 0 { action() }
        }
    }

    func showProblem(title: String, message: String) { dialogs.tell(title, message) }
    func closePopover() { running?.day.close() }
    func toggleLaunchAtLogin() throws { try startup.setEnabled(!startup.isEnabled) }
    func openNotificationSettings() { desktop.openNotificationSettings() }
    func openReleasePage(for version: ReleaseVersion) { desktop.open(PublishedRelease.page(for: version)) }

    func showAbout() {
        Task {
            let answer = await dialogs.ask(
                "Tokenboard \(installation.about?.version ?? "Development build")",
                "Your AI coding day, read from the logs on this computer.\n\n© 2026 Tokenboard contributors",
                answers: ["Tokenboard on GitHub", "OK"], preferred: 1
            )
            if answer == 0 { desktop.open(URL(string: "https://github.com/Typiqally/tokenboard")!) }
        }
    }
}
