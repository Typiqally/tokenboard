import CGtk
import CX11Window
import Foundation
import TokenboardAppLogic
import TokenboardCore
import TokenboardLinuxSystem

/// The day in one small window: the front page, or one of its pages in its place. With a tray icon it is a popover, as
/// on macOS: beside the icon, not in the taskbar, and gone when the user goes elsewhere. The first run, a damaged ledger
/// and a desktop without a tray get an ordinary window. Closing hides it, and a hidden window does no work.
@MainActor
final class MainWindow {
    static let width = Int(Look.width)
    /// How often the clock moves the now marker and the minutes.
    private static let clockSeconds: UInt32 = 30

    let widget: Widget
    let theme: Theme
    var onShow: (@MainActor () -> Void)?
    var hasTray: @MainActor () -> Bool = { false }
    /// While a dialog stands over it, a popover stays without the focus.
    var isHeldOpen: @MainActor () -> Bool = { false }
    /// Decided at each opening. It ends early only when the first run or a damaged ledger takes the day's place.
    private(set) var isPopover = false

    /// How long a loss of focus has to last, and for how long after it a click on the tray is the one that caused it.
    private static let focusLoss = Duration.milliseconds(100), leaving = Duration.milliseconds(400)

    private let placement: TrayPlacement
    private var place: PopoverPlacement?
    /// Where an ordinary window goes until it appears; after that the user may move it.
    private var middle: PopoverPlacement?
    private var placedSize: (width: Int, height: Int)?
    private var leftAt: ContinuousClock.Instant?
    private let closeButton = gtk_window_controls_new(GTK_PACK_END)!.aligned(nil, GTK_ALIGN_CENTER)
    private let model: AppModel
    private let now: @MainActor () -> Date
    private let front: FrontPage
    private let pages: Pages
    private let notice: Section<WorkdayPopoverPresentation.Content>
    private let firstRun: FirstRun
    private let firstRunPage: FirstRunPage
    private let recoveryPage: RecoveryPage
    /// Over a screen that is not a day.
    private let screenTitle = tb_heading_new()!.styled("title screen").aligned(GTK_ALIGN_START, GTK_ALIGN_CENTER)
    private let dayBar: DayBar
    private let pageBar: PageBar
    private let refreshButton: Widget
    private let refreshFace: Section<Bool>
    private let menuButton: Widget
    private var settings: SettingsPopover?
    private var clock: MainLoop.Timer?
    private var dayOffset = 0
    /// `nil` on the front page, which every opening starts with.
    private var page: PopoverPage?
    private var heightAskedAgain: gint?
    private var isRefreshPending = false
    private(set) var isShown = false

    init(
        application: UnsafeMutablePointer<GtkApplication>,
        model: AppModel,
        placement: TrayPlacement,
        firstRun: FirstRun,
        now: @escaping @MainActor () -> Date = { Date() },
        recover: @escaping @MainActor (DatabaseRecoveryPresentation.Action) -> Void,
        makeSettings: @escaping @MainActor () -> SettingsPopover
    ) {
        self.model = model
        self.placement = placement
        self.now = now
        self.firstRun = firstRun
        theme = Theme()
        widget = gtk_application_window_new(application)!.styled("tokenboard")
        let relay = Relay()
        front = FrontPage(
            theme: theme,
            open: { relay.window?.open($0) },
            performNudge: { kind in Task { await model.workload.performAction(for: kind) } }
        )
        pages = Pages(
            theme: theme,
            selectDay: { relay.window?.select(dayOffset: $0) },
            trackProjects: { Task { await model.setProjectTracking(true) } }
        )
        notice = Section(.column(spacing: 12, style: "page")) { Self.notice($0, model) }
        firstRunPage = FirstRunPage(theme: theme, firstRun: firstRun)
        recoveryPage = RecoveryPage(perform: recover) { model.revealLocalData() }
        dayBar = DayBar { relay.window?.move(by: $0) }
        pageBar = PageBar { relay.window?.goBack() }
        // With a paragraph in it, GTK would measure the whole header by its width, and make it 4 points higher.
        refreshFace = Section(
            .row().aligned(GTK_ALIGN_CENTER, GTK_ALIGN_CENTER), hasParagraphs: false
        ) { isInProgress in
            guard isInProgress else { return [.icon(.refresh)] }
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(tb_spinner(spinner))
            return [spinner]
        }
        refreshButton = .button(refreshFace.widget, style: "flat icon") { relay.window?.refresh() }
        menuButton = gtk_menu_button_new()!.named("Settings").tip("Settings")
        relay.window = self
        firstRun.onChange = { [weak self] in self?.update() }
        model.observeSettings { [weak self] in
            // The day does not show them.
            if self?.recoveryPage.widget.isShown == true { self?.update() }
        }
        build(makeSettings)
    }

    private final class Relay {
        weak var window: MainWindow?
    }

    private func build(_ makeSettings: @escaping @MainActor () -> SettingsPopover) {
        let window = tb_window(widget)
        gtk_window_set_title(window, "Tokenboard")
        gtk_window_set_icon_name(window, BuildInfo.bundleIdentifier)
        gtk_window_set_resizable(window, 0)

        gtk_menu_button_set_child(tb_menu_button(menuButton), .icon(.settings))
        gtk_menu_button_set_primary(tb_menu_button(menuButton), 1)
        // The settings are read when the menu opens; until then the button has an empty one.
        let handler: GtkMenuButtonCreatePopupFunc = { _, data in Callback.run(data) }
        gtk_menu_button_set_create_popup_func(tb_menu_button(menuButton), handler, Callback { [weak self] in
            guard let self else { return }
            let settings = makeSettings()
            settings.attach(to: menuButton)
            self.settings = settings
        }.retained, { Callback.release($0) })
        // Not GTK's header bar: it keeps its middle centred, which would make the window wider than its pages.
        gtk_window_controls_set_decoration_layout(OpaquePointer(closeButton), ":close")
        let bar = gtk_window_handle_new()!
        gtk_window_handle_set_child(OpaquePointer(bar), .row(spacing: 2, [
            screenTitle.filling(), dayBar.widget.filling(), pageBar.widget.filling(), refreshButton.aligned(nil, GTK_ALIGN_CENTER),
            menuButton.aligned(nil, GTK_ALIGN_CENTER), closeButton,
        ], style: "bar"))
        gtk_window_set_titlebar(window, bar)
        gtk_window_set_child(window, Widget.column([
            firstRunPage.widget, recoveryPage.widget, notice.widget, front.widget, pages.widget,
        ]).sized(width: Self.width))

        gtk_window_set_hide_on_close(window, 1)
        widget.on("realize") { [weak self] in
            self?.widget.onLayout {
                self?.checkHeight()
                self?.keepPlace()
            }
        }
        // Some window managers choose a place when a window appears, whatever it asked for.
        widget.on("map") { [weak self] in
            self?.takePlace()
            self?.standInMiddle()
        }
        widget.on("hide") { [weak self] in self?.didHide() }
        // GTK does not hide a window it destroys, and the clock would go on updating what is gone.
        widget.on("destroy") { [weak self] in self?.didHide() }
        // Someone who went away to use a tool finds it listed.
        widget.onNotify("is-active") { [weak self] in
            self?.lookForTools()
            self?.leaveIfUnused()
        }
        // The open menu held it.
        menuButton.onNotify("active") { [weak self] in self?.leaveIfUnused() }
        widget.onKey { [weak self] in self?.pressed($0, $1) == true }
    }

    // MARK: Showing

    /// - Parameter token: from the click that asked for the window; without one, some desktops keep it in the background.
    func show(_ page: PopoverPage? = nil, activationToken token: String? = nil) {
        let opens = !isShown
        if opens {
            isShown = true
            dayOffset = 0
            model.historyPresentationDidAppear()
            clock = MainLoop.Timer(everySeconds: Self.clockSeconds) { [weak self] in self?.update() }
        } else if page != nil {
            dayOffset = 0
        }
        self.page = page
        lookForTools()
        update()
        if opens {
            becomePopoverOrWindow()
            focusStart()
        }
        if let token { gtk_window_set_startup_id(tb_window(widget), token) }
        gtk_window_present(tb_window(widget))
        onShow?()
    }

    private func becomePopoverOrWindow() {
        isPopover = TrayPlacement.isPossible && hasTray() && !model.onboardingRequired
            && DatabaseRecoveryPresentation.make(model: model) == nil
        let found = placement.find()
        place = isPopover ? found : nil
        leftAt = nil
        gtk_widget_realize(widget)
        showWhatItIs()
        // Left to them, GNOME puts a window in a corner and KDE in the middle.
        middle = isPopover ? nil : found
        takePlace()
        standInMiddle()
    }

    private func showWhatItIs() {
        closeButton.isShown = !isPopover
        tb_x11_set_listed(widget, !isPopover)
    }

    /// The first run or a damaged ledger turned up while the window stood beside the icon, sized for something else.
    /// Growing from there could push it off the screen. Call once the new page is in it.
    private func becomeWindow() {
        guard isPopover else { return }
        isPopover = false
        showWhatItIs()
        middle = place
        place = nil
        standInMiddle()
    }

    private func standInMiddle() {
        guard let middle else { return }
        let size = naturalSize
        TrayPlacement.move(widget, to: middle.middle(width: size.width, height: size.height))
        if gtk_widget_get_mapped(widget) != 0 { self.middle = nil }
    }

    private func takePlace() {
        guard let place else { return }
        let size = self.size
        placedSize = size
        TrayPlacement.move(widget, to: place.origin(width: size.width, height: size.height))
    }

    /// A page of another height, or an import that fills the day, must not push it over the tray's bar.
    private func keepPlace() {
        guard place != nil, placedSize.map({ $0 != size }) ?? true else { return }
        takePlace()
    }

    private var size: (width: Int, height: Int) {
        let width = gtk_widget_get_width(widget), height = gtk_widget_get_height(widget)
        // Not laid out yet.
        return width > 0 && height > 0 ? (Int(width), Int(height)) : naturalSize
    }

    /// What it is about to be, whatever it still is.
    private var naturalSize: (width: Int, height: Int) {
        var natural = (width: gint(0), height: gint(0))
        gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural.width, nil, nil)
        gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, natural.width, nil, &natural.height, nil, nil)
        return (Int(natural.width), Int(natural.height))
    }

    /// Closes a popover whose user went elsewhere.
    private func leaveIfUnused() {
        guard isPopover, isShown, !isActive else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.focusLoss)
            guard let self, isPopover, isShown, !isActive, !isHeldOpen(), menu?.isShown != true else { return }
            leftAt = .now
            close()
        }
    }

    private var isActive: Bool { gtk_window_is_active(tb_window(widget)) != 0 }
    /// Whether it closed by itself a moment ago.
    var hasJustLeft: Bool { leftAt.map { ContinuousClock.now - $0 < Self.leaving } ?? false }

    private func lookForTools() {
        guard isShown, model.onboardingRequired, isActive || firstRun.tools.isEmpty else {
            return
        }
        firstRun.look()
    }

    /// The front page has its button.
    func openMenu() {
        if page != nil { goBack() }
        gtk_menu_button_popup(tb_menu_button(menuButton))
    }
    /// What the button opened, if it has.
    var menu: Widget? {
        let popover: UnsafeMutablePointer<GtkPopover>? = gtk_menu_button_get_popover(tb_menu_button(menuButton))
        return popover.flatMap { tb_as_widget($0) }
    }

    func close() { gtk_window_close(tb_window(widget)) }

    private func didHide() {
        guard isShown else { return }
        isShown = false
        clock?.stop()
        clock = nil
        page = nil
        dayOffset = 0
        isPopover = false
        place = nil
        middle = nil
        placedSize = nil
        model.historyPresentationDidDisappear()
    }

    func use(isDark: Bool) {
        theme.apply(isDark: isDark)
        widget.redraw()
    }

    /// Shows what the model has now. Cheap when nothing changed, and nothing at all while the window is hidden.
    func update() {
        guard isShown else { return }
        let date = now()
        if theme.densityColors != model.state.densityColorScheme {
            theme.densityColors = model.state.densityColorScheme
            widget.redraw()
        }
        let presentation = WorkdayPopoverPresentation.make(
            state: model.state, dayOffset: dayOffset, now: date, calendar: model.calendar
        )
        let selectedDay = WorkdayPopoverPresentation.dayStart(offset: dayOffset, now: date, calendar: model.calendar)
        let workload = model.workload.presentation(selectedDay: selectedDay, now: date)
        var day: WorkdayDayPresentation?
        if case let .ready(ready) = presentation.content { day = ready }

        let recovery = DatabaseRecoveryPresentation.make(model: model)
        let isFirstRun = recovery == nil && model.onboardingRequired
        let hasDay = recovery == nil && !isFirstRun
        if !hasDay { day = nil }
        recoveryPage.show(recovery)
        showFirstRun(isFirstRun)

        // A page needs a day; without one the front page says why.
        let page = day == nil ? nil : page
        notice.show(hasDay && day == nil ? presentation.content : nil)
        front.widget.isShown = day != nil && page == nil
        pages.widget.isShown = page != nil
        if let day {
            if let page {
                pages.show(page, day, presentation, workload: workload)
            } else {
                front.show(day, presentation, workload: workload)
            }
        }
        screenTitle.isShown = !hasDay
        gtk_label_set_text(
            tb_label(screenTitle), isFirstRun ? FirstRunCopy.title : DatabaseRecoveryPresentation.windowTitle
        )
        refreshButton.isShown = hasDay && page == nil
        menuButton.isShown = hasDay && page == nil
        dayBar.widget.isShown = hasDay && page == nil
        pageBar.widget.isShown = page != nil
        dayBar.show(presentation)
        // The week is the same from every day.
        if let page { pageBar.show(page.title, day: page == .week ? nil : presentation.dayTitle) }
        showRefresh(at: date)
        if !hasDay { becomeWindow() }
    }

    private func showFirstRun(_ isFirstRun: Bool) {
        let appears = isFirstRun && !firstRunPage.widget.isShown
        firstRunPage.widget.isShown = isFirstRun
        guard isFirstRun else { return }
        firstRunPage.show()
        if appears {
            lookForTools()
            focusStart()
        }
    }

    /// Return starts, also when the window was closed and opened again.
    private func focusStart() {
        guard firstRunPage.widget.isShown else { return }
        gtk_widget_grab_focus(firstRunPage.start)
    }

    private func showRefresh(at date: Date) {
        let refresh = RefreshPresentation.make(
            lastUpdated: model.state.lastUpdated, relativeTo: date,
            isRefreshPending: isRefreshPending, isImporting: model.state.isImporting
        )
        refreshFace.show(refresh.isInProgress)
        refreshButton.isEnabled = !refresh.isInProgress
        refreshButton.named(refresh.accessibilityTitle).tip(refresh.helpTitle)
    }

    /// On X11, GTK 4 drops a size it asks for within the few milliseconds the server takes to grant the one before, as
    /// happens while an import fills the day. The window would keep the older height and cut off the last row.
    private func checkHeight() {
        guard let content = gtk_window_get_child(tb_window(widget)) else { return }
        var needed: gint = 0
        gtk_widget_measure(content, GTK_ORIENTATION_VERTICAL, gtk_widget_get_width(content), &needed, nil, nil, nil)
        guard gtk_widget_get_height(content) != needed else {
            heightAskedAgain = nil
            return
        }
        // Once per height: a desktop that has no room for it answers the same every time.
        guard heightAskedAgain != needed else { return }
        heightAskedAgain = needed
        // Not from within the layout, which would drop it too.
        Task { gtk_widget_queue_resize(widget) }
    }

    // MARK: Moving

    func open(_ page: PopoverPage) {
        self.page = page
        update()
        gtk_widget_grab_focus(pageBar.back)
    }

    private func goBack() {
        guard let left = page else { return }
        page = nil
        update()
        front.focus(left)
    }

    func select(dayOffset offset: Int) {
        dayOffset = offset
        page = nil
        update()
    }

    private func move(by days: Int) {
        dayOffset += days
        update()
    }

    func refresh() {
        guard !isRefreshPending else { return }
        isRefreshPending = true
        update()
        Task {
            await model.refresh()
            isRefreshPending = false
            update()
        }
    }

    /// Escape goes back, then closes; Alt and Left, the mark of going back everywhere, only goes back.
    func pressed(_ key: Int32, _ modifiers: GdkModifierType) -> Bool {
        let held = modifiers.rawValue & (GDK_ALT_MASK.rawValue | GDK_CONTROL_MASK.rawValue)
        switch (key, held) {
        case (GDK_KEY_Escape, 0):
            if page != nil { goBack() } else { close() }
        case (GDK_KEY_Left, GDK_ALT_MASK.rawValue) where page != nil:
            goBack()
        case (GDK_KEY_r, GDK_CONTROL_MASK.rawValue):
            refresh()
        case (GDK_KEY_F10, 0) where page != nil:
            openMenu()
        case (GDK_KEY_w, GDK_CONTROL_MASK.rawValue):
            close()
        default:
            return false
        }
        return true
    }

    // MARK: Without a day

    private static func notice(_ content: WorkdayPopoverPresentation.Content, _ model: AppModel) -> [Widget] {
        switch content {
        case .ready:
            return []
        case let .loading(title, detail):
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(tb_spinner(spinner))
            return [.row(spacing: 8, [spinner, .label(title, style: "title")]), .paragraph(detail, style: "quiet")]
        // A damaged ledger has a page of its own.
        case let .failed(message, _):
            let action = Widget.button(.label("Try Again"), style: "pill") { Task { await model.refresh() } }
            return [
                .row(spacing: 8, [.icon(.warning, style: "mark"), .label("Usage unavailable", style: "title")]),
                .paragraph(message, style: "quiet"),
                action.aligned(GTK_ALIGN_START),
            ]
        }
    }
}

/// ‹ Today ›
@MainActor
private final class DayBar {
    let widget: Widget
    private let previous: Widget
    private let next: Widget
    private let title = tb_heading_new()!.styled("title")

    init(move: @escaping @MainActor (Int) -> Void) {
        previous = .iconButton(.back, name: "Previous day") { move(1) }
        next = .iconButton(.forward, name: "Next day") { move(-1) }
        widget = .row([previous, title, next]).aligned(nil, GTK_ALIGN_CENTER)
    }

    func show(_ presentation: WorkdayPopoverPresentation) {
        gtk_label_set_text(tb_label(title), presentation.dayTitle)
        previous.isEnabled = presentation.canSelectPreviousDay
        next.isEnabled = presentation.canSelectNextDay
    }
}

/// ‹ Usage, and the day it is about.
@MainActor
private final class PageBar {
    let widget: Widget
    let back: Widget
    private let title = tb_heading_new()!.styled("title")
    /// Gives way when a long day would widen the window.
    private let day = Widget.flexibleLabel("", style: "quiet", xalign: 1)

    init(goBack: @escaping @MainActor () -> Void) {
        back = .iconButton(.back, name: "Back", goBack)
        widget = .row([back, title, day]).aligned(nil, GTK_ALIGN_CENTER)
        gtk_label_set_max_width_chars(tb_label(day), 1)
    }

    func show(_ title: String, day: String?) {
        gtk_label_set_text(tb_label(self.title), title)
        gtk_label_set_text(tb_label(self.day), day ?? "")
        self.day.isShown = day != nil
    }
}

@MainActor
extension Widget {
    /// Keys nothing else in the window took.
    func onKey(_ handle: @escaping @MainActor (Int32, GdkModifierType) -> Bool) {
        let controller = gtk_event_controller_key_new()!
        let handler: @convention(c) (gpointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean = {
            _, key, _, modifiers, data in
            guard let data else { return 0 }
            let box = Unmanaged<KeyBox>.fromOpaque(data).takeUnretainedValue()
            return MainActor.assumeIsolated { box.handle(Int32(bitPattern: key), modifiers) ? 1 : 0 }
        }
        tb_connect(
            UnsafeMutableRawPointer(controller), "key-pressed", unsafeBitCast(handler, to: GCallback.self),
            Unmanaged.passRetained(KeyBox(handle)).toOpaque()
        ) { data, _ in Unmanaged<KeyBox>.fromOpaque(data!).release() }
        gtk_widget_add_controller(self, controller)
    }
}

private final class KeyBox: Sendable {
    let handle: @MainActor (Int32, GdkModifierType) -> Bool

    init(_ handle: @escaping @MainActor (Int32, GdkModifierType) -> Bool) {
        self.handle = handle
    }
}
