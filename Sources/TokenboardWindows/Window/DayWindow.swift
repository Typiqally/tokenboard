import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore
import TokenboardWindowsSystem

/// The day beside the tray icon: the front page, or one of its pages in its place. It exists only while it is open, so
/// a closed one costs nothing.
@MainActor
final class DayWindow {
    static let width = Look.width
    /// How often the clock moves the now marker and the minutes.
    private static let clockMilliseconds: UInt32 = 30_000

    var onShow: (@MainActor () -> Void)?
    /// Just before another window takes the keyboard and this one closes.
    var onLostFocus: (@MainActor () -> Void)?
    var openMenu: (@MainActor (_ window: OpaquePointer, _ beside: Rect) -> Void)?

    private let model: AppModel
    private let theme: Theme
    private let now: @MainActor () -> Date
    private(set) var surface: Surface?
    private var clock: MainLoop.Timer?
    private var dayOffset = 0
    /// `nil` on the front page, which every opening starts with.
    private(set) var page: PopoverPage?
    private var isRefreshPending = false
    private var shown: Shown?
    /// A menu or a dialog of the window has the keyboard.
    private var staysOpen = false

    var isShown: Bool { surface != nil }

    /// Everything the window shows; views are built again only when it changes.
    private struct Shown: Equatable {
        let presentation: WorkdayPopoverPresentation
        let workload: WorkloadPresentation?
        let page: PopoverPage?
        let refresh: RefreshPresentation
        let palette: Palette
        let scheme: DensityColorScheme
    }

    init(model: AppModel, theme: Theme, now: @escaping @MainActor () -> Date = { Date() }) {
        self.model = model
        self.theme = theme
        self.now = now
    }

    // MARK: Showing

    func show(_ page: PopoverPage? = nil) {
        let isNew = surface == nil
        if isNew {
            guard let surface = Surface(.popover, title: "Tokenboard", width: Self.width, theme: theme) else { return }
            surface.onKey = { [weak self] in self?.pressed($0, $1) ?? false }
            surface.onClose = { [weak self] in self?.close() }
            surface.onActivation = { [weak self] isActive in
                guard let self, !isActive, !staysOpen, let surface = self.surface else { return }
                onLostFocus?()
                // Once Windows is done changing windows; a window that goes in the middle of that can take the next
                // one's place with it.
                MainLoop.post { [weak self, weak surface] in
                    guard let self, let surface, surface === self.surface, tbw_window_is_active(surface.window) == 0 else {
                        return
                    }
                    close()
                }
            }
            self.surface = surface
            model.historyPresentationDidAppear()
            clock = MainLoop.Timer(milliseconds: Self.clockMilliseconds, tolerance: 1_000) { [weak self] in self?.update() }
        }
        if isNew || page != nil { dayOffset = 0 }
        self.page = page
        update()
        surface?.show()
        onShow?()
    }

    func close() {
        guard surface != nil else { return }
        clock?.stop()
        clock = nil
        surface?.retire()
        surface = nil
        shown = nil
        page = nil
        dayOffset = 0
        model.historyPresentationDidDisappear()
    }

    func useTheme() {
        surface?.useTheme()
        update()
        surface?.layout()
    }

    /// Shows what the model has now. Cheap when nothing changed, and nothing at all while the window is closed.
    func update() {
        guard let surface else { return }
        let date = now()
        theme.densityColors = model.state.densityColorScheme
        let presentation = WorkdayPopoverPresentation.make(
            state: model.state, dayOffset: dayOffset, now: date, calendar: model.calendar
        )
        let selectedDay = WorkdayPopoverPresentation.dayStart(offset: dayOffset, now: date, calendar: model.calendar)
        // A page needs a day; without one the front page says why.
        var hasDay = false
        if case .ready = presentation.content { hasDay = true }
        let next = Shown(
            presentation: presentation, workload: model.workload.presentation(selectedDay: selectedDay, now: date),
            page: hasDay ? page : nil,
            refresh: RefreshPresentation.make(
                lastUpdated: model.state.lastUpdated, relativeTo: date, isRefreshPending: isRefreshPending,
                isImporting: model.state.isImporting
            ),
            palette: theme.palette, scheme: theme.densityColors
        )
        guard next != shown else { return }
        shown = next
        surface.show(view(next))
    }

    private func view(_ shown: Shown) -> View {
        let parts = Parts(theme), charts = Charts(theme)
        let content: View
        switch shown.presentation.content {
        case let .ready(day):
            if let page = shown.page {
                content = Pages(
                    parts: parts, charts: charts, selectDay: { [weak self] in self?.select(dayOffset: $0) },
                    trackProjects: { [model] in Task { await model.setProjectTracking(true) } }
                ).view(page, day, shown.presentation, shown.workload)
            } else {
                content = FrontPage(
                    parts: parts, charts: charts, open: { [weak self] in self?.open($0) },
                    performNudge: { [model] kind in Task { await model.workload.performAction(for: kind) } }
                ).view(day, shown.presentation.week, shown.presentation.insights?.note, shown.workload)
            }
        case let .loading(title, detail):
            content = Self.notice([parts.spinner(18), parts.heading(title, .stat)], parts.message(detail), nil)
        // A damaged ledger has a window of its own.
        case let .failed(message, _):
            let action = parts.pill("retry", "Try Again") { [weak self] in self?.refresh() }
            content = Self.notice(
                [Symbol(.warning, parts.palette.warningMark, size: 18), parts.heading("Usage unavailable", .stat)],
                parts.message(message), action
            )
        }
        let bar = shown.page.map { pageBar($0, shown.presentation, parts) } ?? dayBar(shown, parts)
        return Column([bar, Scroller("page.\(shown.page?.rawValue ?? "front")", thumb: parts.palette.faintText, content)])
    }

    private static func notice(_ title: [View], _ message: View, _ action: View?) -> View {
        Column(spacing: 8, padding: Edges(top: 8, left: Look.inset, bottom: 20, right: Look.inset), [Row(spacing: 10, title + [Spacer()]), message]
            + (action.map { [Column(padding: Edges(top: 8), [$0.placed(.start)])] } ?? []))
    }

    private static let headerPadding = Edges(top: 12, left: 12, bottom: 8, right: 12)

    /// ‹ Today ›, refresh and the menu.
    private func dayBar(_ shown: Shown, _ parts: Parts) -> View {
        let presentation = shown.presentation, refresh = shown.refresh
        let refreshButton: View = refresh.isInProgress
            ? Row(padding: Edges(5), [parts.spinner(16)]).named(refresh.accessibilityTitle).helped(refresh.helpTitle)
            : parts.iconButton("refresh", .refresh, name: refresh.accessibilityTitle, size: 16) { [weak self] in self?.refresh() }
                .helped(refresh.helpTitle)
        return Row(padding: Self.headerPadding, height: Look.headerHeight, [
            parts.iconButton("previous", .back, name: "Previous day", isEnabled: presentation.canSelectPreviousDay) {
                [weak self] in self?.move(by: 1)
            },
            parts.heading(presentation.dayTitle),
            parts.iconButton("next", .forward, name: "Next day", isEnabled: presentation.canSelectNextDay) {
                [weak self] in self?.move(by: -1)
            },
            Spacer(),
            Row(spacing: 2, [
                refreshButton,
                parts.iconButton("menu", .settings, name: "Settings", size: 16, opensMenu: true) {
                    [weak self] in self?.showMenu()
                },
            ]),
        ])
    }

    /// ‹ Usage, and the day it is about.
    private func pageBar(_ page: PopoverPage, _ presentation: WorkdayPopoverPresentation, _ parts: Parts) -> View {
        var views: [View] = [
            parts.iconButton("back", .back, name: "Back") { [weak self] in self?.goBack() },
            parts.heading(page.title), Spacer(),
        ]
        // The week is the same from every day.
        if page != .week { views.append(Column(padding: Edges(right: 8), [parts.quiet(presentation.dayTitle)])) }
        return Row(padding: Self.headerPadding, height: Look.headerHeight, views)
    }

    // MARK: Moving

    func open(_ page: PopoverPage) {
        self.page = page
        update()
        surface?.focus("back")
    }

    private func goBack() {
        guard let left = page else { return }
        page = nil
        update()
        surface?.focus(FrontPage.key(left))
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

    private func showMenu() {
        guard let surface, let button = surface.frame(of: "menu") else { return }
        staysOpen = true
        openMenu?(surface.window, button)
        staysOpen = false
        // The user may have gone to another program from the menu.
        if self.surface === surface, tbw_window_is_active(surface.window) == 0 { close() }
    }

    /// Escape goes back, then closes; Alt and Left, the mark of going back everywhere, only goes back.
    private func pressed(_ key: Int32, _ modifiers: Int32) -> Bool {
        let control = Int32(tbw_modifier_control.rawValue), alt = Int32(tbw_modifier_alt.rawValue)
        let shift = Int32(tbw_modifier_shift.rawValue)
        switch (key, modifiers) {
        case (Keys.escape, 0):
            if page != nil { goBack() } else { close() }
        case (Keys.left, alt) where page != nil:
            goBack()
        case (Keys.r, control), (Keys.f5, 0):
            refresh()
        case (Keys.w, control):
            close()
        case (Keys.menu, 0), (Keys.f10, shift):
            if page != nil { goBack() }
            showMenu()
        default:
            return false
        }
        return true
    }
}
