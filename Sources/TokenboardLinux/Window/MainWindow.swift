import CGtk
import Foundation
import TokenboardAppLogic
import TokenboardCore
import TokenboardLinuxSystem

/// The day in one small window: the front page, or one of its pages in its place. Closing hides it, and a hidden
/// window does no work.
@MainActor
final class MainWindow {
    private static let width = 360
    /// How often the clock moves the now marker and the minutes.
    private static let clockSeconds: UInt32 = 30

    let widget: Widget
    let theme: Theme
    var onShow: (@MainActor () -> Void)?

    private let model: AppModel
    private let now: @MainActor () -> Date
    private let front: FrontPage
    private let pages: Pages
    private let notice: Section<WorkdayPopoverPresentation.Content>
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
    private var isRefreshPending = false
    private(set) var isShown = false

    init(
        application: UnsafeMutablePointer<GtkApplication>,
        model: AppModel,
        now: @escaping @MainActor () -> Date = { Date() },
        makeSettings: @escaping @MainActor () -> SettingsPopover
    ) {
        self.model = model
        self.now = now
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
        dayBar = DayBar { relay.window?.move(by: $0) }
        pageBar = PageBar { relay.window?.goBack() }
        refreshFace = Section(.row().aligned(GTK_ALIGN_CENTER, GTK_ALIGN_CENTER)) { isInProgress in
            guard isInProgress else { return [.icon("view-refresh-symbolic")] }
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(tb_spinner(spinner))
            return [spinner]
        }
        refreshButton = .button(refreshFace.widget, style: "flat icon") { relay.window?.refresh() }
        menuButton = gtk_menu_button_new()!.named("Main menu").tip("Main menu")
        relay.window = self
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

        gtk_menu_button_set_icon_name(tb_menu_button(menuButton), "open-menu-symbolic")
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
        let close = gtk_window_controls_new(GTK_PACK_END)!.aligned(nil, GTK_ALIGN_CENTER)
        gtk_window_controls_set_decoration_layout(OpaquePointer(close), ":close")
        let bar = gtk_window_handle_new()!
        gtk_window_handle_set_child(OpaquePointer(bar), .row(spacing: 3, [
            dayBar.widget.filling(), pageBar.widget.filling(), refreshButton.aligned(nil, GTK_ALIGN_CENTER),
            menuButton.aligned(nil, GTK_ALIGN_CENTER), close,
        ], style: "bar"))
        gtk_window_set_titlebar(window, bar)
        gtk_window_set_child(window, Widget.column([notice.widget, front.widget, pages.widget]).sized(width: Self.width))

        gtk_window_set_hide_on_close(window, 1)
        widget.on("hide") { [weak self] in self?.didHide() }
        widget.onKey { [weak self] in self?.pressed($0, $1) == true }
    }

    // MARK: Showing

    /// - Parameter token: from the click that asked for the window; without one, some desktops keep it in the background.
    func show(_ page: PopoverPage? = nil, activationToken token: String? = nil) {
        if !isShown {
            isShown = true
            dayOffset = 0
            model.historyPresentationDidAppear()
            clock = MainLoop.Timer(everySeconds: Self.clockSeconds) { [weak self] in self?.update() }
        } else if page != nil {
            dayOffset = 0
        }
        self.page = page
        update()
        if let token { gtk_window_set_startup_id(tb_window(widget), token) }
        gtk_window_present(tb_window(widget))
        onShow?()
    }

    func openMenu() { gtk_menu_button_popup(tb_menu_button(menuButton)) }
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

        // A page needs a day; without one the front page says why.
        let page = day == nil ? nil : page
        notice.show(day == nil ? presentation.content : nil)
        front.widget.isShown = day != nil && page == nil
        pages.widget.isShown = page != nil
        if let day {
            if let page {
                pages.show(page, day, presentation, workload: workload)
            } else {
                front.show(day, presentation, workload: workload)
            }
        }
        dayBar.widget.isShown = page == nil
        pageBar.widget.isShown = page != nil
        dayBar.show(presentation)
        // The week is the same from every day.
        if let page { pageBar.show(page.title, day: page == .week ? nil : presentation.dayTitle) }
        showRefresh(at: date)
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
        case let .failed(message, offersRecovery):
            let action: Widget = offersRecovery
                ? .button(.label("Database Recovery…"), style: "pill") { model.openDatabaseRecovery() }
                : .button(.label("Try Again"), style: "pill") { Task { await model.refresh() } }
            return [
                .row(spacing: 8, [.icon("dialog-warning-symbolic"), .label("Usage unavailable", style: "title")]),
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
        previous = .iconButton("go-previous-symbolic", name: "Previous day") { move(1) }
        next = .iconButton("go-next-symbolic", name: "Next day") { move(-1) }
        widget = .row(spacing: 3, [previous, title, next]).aligned(nil, GTK_ALIGN_CENTER)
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
    private let day = Widget.flexibleLabel("", style: "quiet")

    init(goBack: @escaping @MainActor () -> Void) {
        back = .iconButton("go-previous-symbolic", name: "Back", goBack)
        widget = .row(spacing: 6, [back, title, day]).aligned(nil, GTK_ALIGN_CENTER)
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
