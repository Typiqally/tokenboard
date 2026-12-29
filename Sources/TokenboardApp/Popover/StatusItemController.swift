import AppKit
import SwiftUI
import TokenboardAppLogic

@MainActor
final class GlobalMouseDownMonitor {
    typealias Installer = (
        NSEvent.EventTypeMask,
        @escaping () -> Void
    ) -> Any?

    private static let mouseDownMask: NSEvent.EventTypeMask = [
        .leftMouseDown,
        .rightMouseDown,
    ]

    private let install: Installer
    private let remove: (Any) -> Void
    private var token: Any?

    init(
        install: @escaping Installer = { mask, click in
            NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in click() }
        },
        remove: @escaping (Any) -> Void = { NSEvent.removeMonitor($0) }
    ) {
        self.install = install
        self.remove = remove
    }

    func start(click: @escaping () -> Void) {
        guard token == nil else { return }
        token = install(Self.mouseDownMask, click)
    }

    func stop() {
        guard let token else { return }
        remove(token)
        self.token = nil
    }
}

@MainActor
final class PopoverClickAwayDismissal {
    private let monitor: GlobalMouseDownMonitor
    private let dismiss: () -> Void

    init(monitor: GlobalMouseDownMonitor, dismiss: @escaping () -> Void) {
        self.monitor = monitor
        self.dismiss = dismiss
    }

    func popoverDidShow() {
        monitor.start(click: dismiss)
    }

    func popoverDidClose() {
        monitor.stop()
    }
}

@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private static let statusButtonActionMask: NSEvent.EventTypeMask = .leftMouseDown

    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let visibility = PopoverVisibility()
    private let model: AppModel?
    private let activateApplication: () -> Void
    private let launchAtLogin: LaunchAtLoginController
    private var isShowingOnlineCheckNotice = false
    private lazy var menuBuilder = SettingsMenuBuilder { [weak self] command in
        self?.perform(command)
    }
    private lazy var clickAwayDismissal = PopoverClickAwayDismissal(
        monitor: GlobalMouseDownMonitor(),
        dismiss: { [weak self] in self?.popover.performClose(nil) }
    )

    var renderedPopoverAnimates: Bool { popover.animates }
    var renderedPopoverBehavior: NSPopover.Behavior { popover.behavior }
    var renderedSizingOptions: NSHostingSizingOptions? {
        (popover.contentViewController as? NSHostingController<AnyView>)?.sizingOptions
    }
    var renderedStatusTitle: String? { statusItem.button?.title }
    var renderedStatusImage: NSImage? { statusItem.button?.image }
    var renderedStatusButtonActionMask: NSEvent.EventTypeMask { Self.statusButtonActionMask }

    init(
        model: AppModel,
        launchAtLogin: LaunchAtLoginController = LaunchAtLoginController(),
        activateApplication: @escaping () -> Void = { NSApplication.shared.activate() }
    ) {
        self.model = model
        self.launchAtLogin = launchAtLogin
        self.activateApplication = activateApplication
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureStatusButton()
        configurePopover(rootView: AnyView(WorkdayPopoverView(
            model: model,
            visibility: visibility,
            showSettingsMenu: { [weak self] anchor in self?.showSettingsMenu(from: anchor) }
        )))
        // The dial fills against the daily limit, so it follows the workload settings too.
        model.observeState { [weak self] _ in self?.updateStatus() }
        model.workload.observeSettings { [weak self] _ in self?.updateStatus() }
        model.notifications.onOpen = { [weak self] in self?.showPopover() }
        model.alerts.onShowRelease = { NSWorkspace.shared.open(GitHubClient.releasePage(for: $0)) }
        Task { await model.prepareNotifications() }
    }

    init(startupError: Error) {
        model = nil
        launchAtLogin = LaunchAtLoginController()
        activateApplication = { NSApplication.shared.activate() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureStatusButton()
        let message = "Startup paused: \(String(describing: startupError))"
        configurePopover(rootView: AnyView(StartupFailurePopoverView(message: message)))
        apply(StatusItemPresentation(
            title: "Unavailable",
            symbol: .system("exclamationmark.triangle"),
            accessibilityLabel: "Tokenboard is unavailable"
        ))
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(togglePopover)
        button.sendAction(on: Self.statusButtonActionMask)
    }

    private func configurePopover(rootView: AnyView) {
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        let controller = NSHostingController(rootView: rootView)
        // The SwiftUI layout is the popover's single source of truth for its size.
        controller.sizingOptions = .preferredContentSize
        popover.contentViewController = controller
    }

    func popoverDidShow(_ notification: Notification) {
        visibility.isPresented = true
        model?.historyPresentationDidAppear()
        clickAwayDismissal.popoverDidShow()
        // One permission read per open: the cheapest moment that follows a visit to System Settings.
        if let model { Task { await model.refreshNotificationPermission() } }
        if let model, model.needsOnlineCheckNotice {
            // Once the popover is up, and not from a task: a modal inside one would hold up every other task.
            perform(#selector(showOnlineCheckNotice), with: nil, afterDelay: 0)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        visibility.isPresented = false
        model?.historyPresentationDidDisappear()
        clickAwayDismissal.popoverDidClose()
    }

    private func updateStatus() {
        guard let model else { return }
        apply(StatusItemPresentation.make(
            state: model.state,
            now: Date(),
            dailyLimitMinutes: model.workload.settings.dailyLimitMinutes
        ))
    }

    private func apply(_ presentation: StatusItemPresentation) {
        guard let button = statusItem.button else { return }
        let image: NSImage?
        switch presentation.symbol {
        case let .dial(progress):
            image = TokenboardMark.menuBarImage(progress: progress)
        case let .system(name):
            image = NSImage(systemSymbolName: name, accessibilityDescription: presentation.accessibilityLabel)
            image?.isTemplate = true
        }
        button.title = presentation.title
        button.image = image
        button.imagePosition = presentation.title.isEmpty ? .imageOnly : .imageLeading
        button.toolTip = presentation.toolTip
        button.setAccessibilityLabel(presentation.accessibilityLabel)
    }

    // MARK: Settings menu

    private func showSettingsMenu(from anchor: NSView) {
        guard let model else { return }
        launchAtLogin.refreshStatus()
        let menu = menuBuilder.makeMenu(SettingsMenuState.make(
            model: model,
            launchAtLogin: launchAtLogin.isEnabled
        ))
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: anchor.bounds.maxY + 4),
            in: anchor
        )
        Task { await model.refreshSettings() }
    }

    private func perform(_ command: SettingsMenuCommand) {
        guard let model else { return }
        switch command {
        case let .menuBarValue(value):
            model.select(menuBarValue: value)
        case let .tokenScope(scope):
            Task { await model.select(tokenScope: scope) }
        case let .currency(currency):
            model.select(displayCurrency: currency)
        case let .densityColors(scheme):
            model.select(densityColorScheme: scheme)
        case .copyPricingPrompt:
            Task { await model.copyAgentPrompt() }
        case let .changeSource(provider):
            popover.performClose(nil)
            Task { await model.changeSource(provider) }
        case let .revokeSource(provider):
            Task { await model.revokeSource(provider) }
        case .revealLocalData:
            model.revealLocalData()
        case .toggleLaunchAtLogin:
            try? launchAtLogin.setEnabled(!launchAtLogin.isEnabled)
            if let message = launchAtLogin.errorMessage {
                showError(title: "Couldn't change Launch at Login", message: message)
            }
        case .toggleProjectTracking:
            let enabled = !model.projectTrackingEnabled
            Task { await model.setProjectTracking(enabled) }
        case .deleteProjectDetail:
            confirmProjectDetailDeletion(model)
        case .toggleGitLineCounting:
            let enabled = !model.gitLineCountingEnabled
            Task { await model.setGitLineCounting(enabled) }
        case .toggleDiscord:
            toggleDiscord(model)
        case .retryDiscord:
            Task { await model.retryDiscordPresence() }
        case .openDatabaseRecovery:
            popover.performClose(nil)
            model.openDatabaseRecovery()
        case let .workload(command):
            Task { await model.workload.apply(command) }
        case let .alerts(command):
            Task { await model.alerts.apply(command) }
        case .openNotificationSettings:
            popover.performClose(nil)
            NSWorkspace.shared.open(NotificationHub.systemSettingsURL)
        case let .online(command):
            perform(command, model)
        case .about:
            popover.performClose(nil)
            NSApplication.shared.activate()
            NSApplication.shared.orderFrontStandardAboutPanel(nil)
        case .quit:
            NSApplication.shared.terminate(nil)
        }
    }

    private func perform(_ command: OnlineCheckMenuCommand, _ model: AppModel) {
        var settings = model.online.settings
        switch command {
        case .togglePrices: settings.updatesPrices.toggle()
        case .toggleNewVersions: settings.checksForNewVersions.toggle()
        case .checkNow:
            Task { await model.online.checkOnRequest() }
            return
        case let .showRelease(version):
            popover.performClose(nil)
            NSWorkspace.shared.open(GitHubClient.releasePage(for: version))
            return
        }
        Task { await model.online.update(settings) }
    }

    /// Asks once before anything goes online. Someone new reads the same words in the first-run window; this is for
    /// people who set Tokenboard up when it never went online. Shown when they open the popover, so it never
    /// interrupts other work and is never left waiting on an unattended Mac.
    @objc private func showOnlineCheckNotice() {
        guard let model, model.needsOnlineCheckNotice, !isShowingOnlineCheckNotice else { return }
        isShowingOnlineCheckNotice = true
        defer { isShowingOnlineCheckNotice = false }
        let alert = NSAlert()
        alert.messageText = OnlineCheckDisclosure.title
        alert.informativeText = OnlineCheckDisclosure.message
        alert.icon = TokenboardMark.tileImage(pixels: 128)
        alert.addButton(withTitle: OnlineCheckDisclosure.allow)
        alert.addButton(withTitle: OnlineCheckDisclosure.stayOffline)
        NSApplication.shared.activate()
        switch alert.runModal() {
        // A check already turned off, in the first-run window or before the notice changed, stays off.
        case .alertFirstButtonReturn:
            model.online.acknowledgeDisclosure(model.online.settings.isOffline ? .default : nil)
        case .alertSecondButtonReturn: model.online.acknowledgeDisclosure(.offline)
        default: return
        }
        // The notice may have taken the popover's place.
        showPopover()
    }

    private func toggleDiscord(_ model: AppModel) {
        guard !model.discordPresenceEnabled else {
            Task { await model.setDiscordPresenceEnabled(false) }
            return
        }
        guard model.discordPresenceRequiresConsent else {
            Task { await model.setDiscordPresenceEnabled(true) }
            return
        }
        let preview = model.discordPresencePreview
        let alert = NSAlert()
        alert.messageText = "Share your activity on Discord?"
        alert.informativeText = """
        Playing Tokenboard
        \(preview.details)
        \(preview.state)

        \(DiscordPresencePresentation.disclosure)
        """
        alert.icon = TokenboardMark.tileImage(pixels: 128)
        alert.addButton(withTitle: "Share")
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await model.confirmAndEnableDiscordPresence() }
    }

    private func confirmProjectDetailDeletion(_ model: AppModel) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ProjectDetailDeletionPrompt.title
        alert.informativeText = ProjectDetailDeletionPrompt.message
        alert.addButton(withTitle: ProjectDetailDeletionPrompt.confirm)
        alert.buttons.first?.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            guard await !model.deleteProjectDetail() else { return }
            showError(
                title: "Couldn't delete project detail",
                message: "Try again once Tokenboard has finished importing."
            )
        }
    }

    private func showError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    /// Opens the popover, as clicking a delivered notification does; a popover already shown stays as it is.
    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        activateApplication()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            activateApplication()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}
