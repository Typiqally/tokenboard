import CGtk
import Foundation
import TokenboardAppLogicTestSupport
import TokenboardCore
import XCTest

@testable import TokenboardAppLogic
@testable import TokenboardLinux
@testable import TokenboardLinuxSystem

/// The real window with a made-up week. Needs a display, such as `xvfb-run`; without one these are skipped.
@MainActor
final class WindowTests: XCTestCase {
    private var folder: URL!
    private var application: UnsafeMutablePointer<GtkApplication>!
    private var model: AppModel!
    private var window: MainWindow!
    private var home: URL!
    private var firstRun: FirstRun!
    private var recoveryActions: [DatabaseRecoveryPresentation.Action] = []

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["DISPLAY"] != nil || environment["WAYLAND_DISPLAY"] != nil else { throw XCTSkip("no display") }
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL
        Fonts.load(from: repository.appending(path: "Resources/Fonts"))
        gtk_init_check()
        _ = try XCTUnwrap(gdk_display_get_default(), "a display is named but does not answer")
        folder = FileManager.default.temporaryDirectory.appending(path: "tokenboard-\(UUID().uuidString)")
        gtk_icon_theme_add_search_path(
            gtk_icon_theme_get_for_display(gdk_display_get_default()),
            repository.appending(path: "Resources/Linux/icons").path
        )
        let services = try AppServices(
            paths: ApplicationPaths(root: folder),
            bundledCatalog: repository.appending(path: "Resources/tokenboard-pricing.json")
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WindowTests.\(UUID().uuidString)"))
        let now = ReadmeScreenshotFixture.now
        model = AppModel(
            ledger: services.ledger, queryService: services.queryService, coordinator: services.coordinator,
            pricingInbox: services.pricingInbox,
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: PathAccess()),
            preferences: AppPreferences(defaults: defaults), bundledCatalogData: services.bundledCatalogData,
            applicationPaths: services.paths, notifications: NotificationHub(makeNotifier: { nil }),
            screenLock: SessionLockMonitor(bus: nil), onlineChecks: FakeGitHub(), now: { now },
            calendar: ReadmeScreenshotFixture.calendar, sourcePicker: Dialogs(), pasteboard: DisplayClipboard(),
            localDataRevealer: FileRevealer(bus: nil)
        )
        model.commitState(try ReadmeScreenshotFixture.state())
        await model.workload.historyDidLoad(
            try ReadmeScreenshotFixture.workloadHistory(), calendar: ReadmeScreenshotFixture.calendar
        ).value
        application = gtk_application_new("com.tokenboard.test", G_APPLICATION_NON_UNIQUE)
        g_application_register(tb_application(application), nil, nil)
        home = folder.appending(path: "home")
        firstRun = FirstRun(model: model, home: home)
        window = MainWindow(
            application: application, model: model, placement: TrayPlacement(desktop: Desktop(current: "KDE")),
            firstRun: firstRun, now: { now },
            recover: { [unowned self] in recoveryActions.append($0) }
        ) { [model] in
            SettingsPopover(SettingsMenu.entries(
                .make(model: model!, launchAtLogin: true), wording: .linux, statusValue: "Tray Shows"
            )) { _ in }
        }
    }

    override func tearDown() async throws {
        if let window { gtk_window_destroy(tb_window(window.widget)) }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testEveryPageOpensAndEscapeGoesBackThenCloses() async throws {
        window.show()
        await settle()
        XCTAssertEqual(width, MainWindow.width)
        let front = height
        for (index, page) in ["Pace", "Usage", "Projects", "Output", "This week"].enumerated() {
            let rows = buttons("day") + buttons("line")
            XCTAssertEqual(rows.count, 5)
            click(rows[index])
            await settle()
            XCTAssertTrue(texts().contains(page), page)
            XCTAssertNotEqual(height, front, "\(page) takes the front page's place")
            XCTAssertEqual(width, MainWindow.width, page)
            press(GDK_KEY_Escape)
            await settle()
            XCTAssertEqual(height, front, page)
            XCTAssertEqual(gtk_window_get_focus(tb_window(window.widget)), rows[index], "the keyboard stays on \(page)")
        }
        XCTAssertTrue(window.isShown)
        press(GDK_KEY_Escape)
        await settle()
        XCTAssertFalse(window.isShown)
    }

    /// Whatever was shown before, on any day: as wide as the design, and no taller than what it shows.
    func testTheWindowFitsEveryDayAndPage() async throws {
        window.show()
        for day in [0, 1, 6] {
            window.select(dayOffset: day)
            for page in [nil] + PopoverPage.allCases.map(Optional.some) {
                if let page { window.open(page) }
                await settle(milliseconds: 100)
                var least: gint = 0
                gtk_widget_measure(gtk_window_get_child(tb_window(window.widget)), GTK_ORIENTATION_VERTICAL, gint(MainWindow.width), &least, nil, nil, nil)
                XCTAssertEqual(width, MainWindow.width, "day \(day), \(String(describing: page))")
                let content = gtk_widget_get_height(gtk_window_get_child(tb_window(window.widget)))
                XCTAssertEqual(content, least, "day \(day), \(String(describing: page))")
            }
        }
    }

    /// Two changes a few milliseconds apart, as while an import runs: GTK drops the second on X11.
    func testTheWindowFitsAfterChangesInQuickSuccession() async throws {
        let content = try XCTUnwrap(gtk_window_get_child(tb_window(window.widget)))
        window.show()
        for gap in [0, 1, 2, 4, 8, 16] {
            await settle(milliseconds: 150)
            let before = gtk_widget_get_height(content)
            let added = [28, 60].map { height -> Widget in
                let row = Widget.row()
                gtk_widget_set_size_request(row, -1, gint(height))
                return row
            }
            gtk_box_append(tb_box(content), added[0])
            await settle(milliseconds: gap)
            gtk_box_append(tb_box(content), added[1])
            await settle(milliseconds: 250)
            XCTAssertEqual(gtk_widget_get_height(content), before + 88, "\(gap) ms apart")
            added.forEach { gtk_box_remove(tb_box(content), $0) }
        }
    }

    func testADayOfTheWeekOpensThatDayAndClosingReturnsToToday() async throws {
        window.show(.week)
        await settle()
        let days = buttons("weekday")
        XCTAssertEqual(days.count, 7)
        click(days[5])
        await settle()
        XCTAssertTrue(texts().contains("Yesterday"), "\(texts())")
        window.close()
        await settle()
        window.show()
        await settle()
        XCTAssertTrue(texts().contains("Today"))
    }

    func testOnlyWhatChangedIsBuiltAgain() async throws {
        window.show()
        await settle()
        let rows = buttons("line")
        gtk_widget_grab_focus(rows[0])
        let label = labels().first { text($0) == "Usage" }
        window.update()
        XCTAssertEqual(labels().first { text($0) == "Usage" }, label, "nothing changed")
        model.commitState(try WorkdayFixtures.readyState())
        window.update()
        XCTAssertEqual(buttons("line"), rows)
        XCTAssertEqual(gtk_window_get_focus(tb_window(window.widget)), rows[0], "new numbers leave the keyboard's place")
    }

    func testEveryIconTheAppNamesExists() throws {
        let theme = gtk_icon_theme_get_for_display(gdk_display_get_default())
        let names = (0...TrayGlyph.steps).map(TrayGlyph.dial) + [TrayGlyph.unavailable, BuildInfo.bundleIdentifier]
        for name in names { XCTAssertNotEqual(gtk_icon_theme_has_icon(theme, name), 0, name) }
    }

    /// GTK draws nothing for a path it cannot read.
    func testGTKReadsEveryIcon() {
        for icon in LookIcon.allCases {
            for shape in icon.shapes {
                let data = switch shape {
                case let .line(data), let .filled(data), let .dots(data, _): data
                }
                let path = gsk_path_parse(data)
                XCTAssertNotNil(path, "\(icon)")
                if let path { gsk_path_unref(path) }
            }
        }
    }

    /// Another font would do, but the window would not look like the design.
    func testTheTextsUseTheFontsThatComeWithTheApp() throws {
        window.show()
        for (style, family) in [("hero", LookFonts.displayFamily), ("title", LookFonts.textFamily)] {
            let label = try XCTUnwrap(all(window.widget).first { gtk_widget_has_css_class($0, style) != 0 }, style)
            let context = gtk_widget_get_pango_context(label)
            let font = try XCTUnwrap(pango_context_load_font(context, pango_context_get_font_description(context)))
            defer { g_object_unref(gpointer(font)) }
            let description = pango_font_describe(font)
            defer { pango_font_description_free(description) }
            XCTAssertEqual(String(cString: pango_font_description_get_family(description)), family)
            XCTAssertEqual(pango_font_description_get_weight(description), PANGO_WEIGHT_SEMIBOLD, style)
        }
    }

    func testLargerTextOfTheDesktopMakesTheWindowsTextLarger() async throws {
        window.show()
        await settle()
        let settings = gtk_settings_get_default()
        defer { tb_use_font(settings, "Cantarell 11") }
        tb_use_font(settings, "Cantarell 11")
        await settle()
        let usual = height
        XCTAssertEqual(window.theme.textScale, 1, accuracy: 0.01)
        tb_use_font(settings, "Cantarell 8")
        XCTAssertEqual(window.theme.textScale, 1, "never smaller than the design")
        tb_use_font(settings, "Cantarell 14")
        await settle()
        XCTAssertEqual(window.theme.textScale, 14.0 / 11, accuracy: 0.01)
        XCTAssertGreaterThan(height, usual)
    }

    func testTheHeaderIsAsHighAsInTheDesign() async throws {
        window.show()
        for page in [nil, PopoverPage.pace] {
            window.show(page)
            await settle()
            let header = try XCTUnwrap(gtk_window_get_titlebar(tb_window(window.widget)))
            // What each part asks for, with the space the style sheet puts around it.
            let parts = all(header).map { part in
                var natural: gint = 0
                gtk_widget_measure(part, GTK_ORIENTATION_VERTICAL, gtk_widget_get_width(part), nil, &natural, nil, nil)
                return "\(String(cString: gtk_widget_get_css_name(part))) \(gtk_widget_get_height(part)) of \(natural)"
            }
            XCTAssertEqual(
                Double(gtk_widget_get_height(header)), Look.headerHeight, parts.joined(separator: ", ")
            )
        }
    }

    func testADestroyedWindowNoLongerUpdates() async throws {
        window.show()
        await settle()
        XCTAssertTrue(window.isShown)
        gtk_window_destroy(tb_window(window.widget))
        XCTAssertFalse(window.isShown)
        window = nil
    }

    // MARK: Popover

    func testWithATrayItOpensInTheCornerAndGrowsFromThere() async throws {
        try XCTSkipUnless(TrayPlacement.isPossible, "needs X11")
        window.hasTray = { true }
        window.show()
        await settle()
        XCTAssertTrue(window.isPopover)
        XCTAssertTrue(all(window.widget).allSatisfy { String(cString: gtk_widget_get_css_name($0)) != "windowcontrols" })
        let place = try XCTUnwrap(TrayPlacement(desktop: Desktop(current: "KDE")).find())
        XCTAssertEqual(TrayPlacement.position(of: window.widget), place.origin(width: width, height: height))
        let front = height
        window.open(.pace)
        await settle()
        XCTAssertNotEqual(height, front)
        XCTAssertEqual(TrayPlacement.position(of: window.widget), place.origin(width: width, height: height))
        XCTAssertEqual(width, MainWindow.width)
    }

    func testAPopoverClosesWhenTheUserGoesElsewhereButNotForADialog() async throws {
        try XCTSkipUnless(TrayPlacement.isPossible, "needs X11")
        window.hasTray = { true }
        var hasDialog = true
        window.isHeldOpen = { hasDialog }
        window.show()
        await eventually("the focus") { gtk_window_is_active(tb_window(window.widget)) != 0 }
        let other = gtk_window_new()!
        defer { gtk_window_destroy(tb_window(other)) }
        gtk_window_present(tb_window(other))
        await eventually("the other window") { gtk_window_is_active(tb_window(window.widget)) == 0 }
        await settle()
        XCTAssertTrue(window.isShown, "a dialog is open")

        hasDialog = false
        gtk_window_present(tb_window(window.widget))
        await eventually("the focus again") { gtk_window_is_active(tb_window(window.widget)) != 0 }
        gtk_window_present(tb_window(other))
        await eventually("closing") { !window.isShown }
        XCTAssertTrue(window.hasJustLeft, "a click on the tray that caused it does not open it again")
    }

    /// Right after the start it is not known yet that the first run is due.
    func testAPopoverBecomesAWindowWhenTheFirstRunTakesTheDaysPlace() async throws {
        try XCTSkipUnless(TrayPlacement.isPossible, "needs X11")
        window.hasTray = { true }
        window.show()
        await settle()
        XCTAssertTrue(window.isPopover)
        requireFirstRun()
        XCTAssertFalse(window.isPopover)
        await settle()
        try assertInTheMiddle("from the corner it could grow off the screen")
        XCTAssertTrue(all(window.widget).contains { String(cString: gtk_widget_get_css_name($0)) == "windowcontrols" })
    }

    func testTheFirstRunADamagedLedgerAndNoTrayGetAnOrdinaryWindow() async throws {
        window.show()
        XCTAssertFalse(window.isPopover, "no tray")
        window.close()
        window.hasTray = { true }
        requireFirstRun()
        window.show()
        XCTAssertFalse(window.isPopover, "the first run")
        if TrayPlacement.isPossible {
            await settle()
            try assertInTheMiddle("wherever the desktop would put it")
        }
        window.close()
        damageLedger()
        window.show()
        XCTAssertFalse(window.isPopover, "a damaged ledger")
        await settle()
        XCTAssertTrue(all(window.widget).contains { String(cString: gtk_widget_get_css_name($0)) == "windowcontrols" })
    }

    // MARK: First run

    func testTheFirstRunListsToolsKeepsASwitchInUseAndGivesWayToTheDay() async throws {
        try addFolders(["claude/projects", "codex/sessions"])
        window.show()
        requireFirstRun()
        await settle()
        XCTAssertEqual(width, MainWindow.width)
        XCTAssertTrue(texts().contains("Welcome") && texts().contains("Found 2 tools"), "\(texts())")
        XCTAssertTrue(texts().contains("~/.claude/projects"))
        XCTAssertFalse(texts().contains("Today"), "the day waits")
        let start = try XCTUnwrap(buttons("go").first)
        XCTAssertEqual(gtk_window_get_focus(tb_window(window.widget)), start, "Return starts")
        window.close()
        await settle()
        window.show()
        await settle()
        XCTAssertEqual(gtk_window_get_focus(tb_window(window.widget)), start, "and does after opening it again")

        let switches = all(window.widget).filter { String(cString: gtk_widget_get_css_name($0)) == "switch" }
        XCTAssertEqual(switches.count, 3, "two tools and the online checks")
        for logo in all(window.widget).filter({ String(cString: gtk_widget_get_css_name($0)) == "drawingarea" }) {
            XCTAssertGreaterThan(gtk_widget_get_height(logo), 0)
        }
        let names = labels().filter { ["Claude Code", "Codex", FirstRunCopy.online].contains(text($0)) }
        XCTAssertEqual(Set(names.map(leftEdge)).count, 1, "the names line up")
        gtk_widget_grab_focus(switches[1])
        gtk_switch_set_active(tb_switch(switches[1]), 0)
        await settle()
        XCTAssertEqual(firstRun.tools.map(\.isOn), [true, false])
        XCTAssertEqual(gtk_window_get_focus(tb_window(window.widget)), switches[1], "the switch in use stays")
        gtk_switch_set_active(tb_switch(switches[0]), 0)
        await settle()
        XCTAssertFalse(start.isEnabled, "nothing to read")

        var next = model.state
        next.onboardingRequired = false
        model.commitState(next)
        window.update()
        await settle()
        XCTAssertTrue(texts().contains("Today"))
        XCTAssertTrue(buttons("go").isEmpty)
    }

    func testAToolUsedSinceShowsUpAndALongListScrolls() async throws {
        window.show()
        requireFirstRun()
        await settle()
        XCTAssertTrue(texts().contains("No logs found yet"), "\(texts())")
        let empty = height
        try addFolders(["claude/projects", "codex/sessions", "gemini/tmp", "qwen/projects", "kimi/sessions",
                        "grok/sessions", "copilot/session-state", "openclaw/agents"])
        firstRun.look()
        await settle()
        XCTAssertTrue(texts().contains("Found 8 tools"), "\(texts())")
        XCTAssertGreaterThan(height, empty)
        XCTAssertLessThan(height, 660, "it fits a small laptop's screen")
        XCTAssertEqual(width, MainWindow.width)
    }

    func testDamagedDataTakesTheDaysPlaceAndOffersTheNextStep() async throws {
        window.show()
        await settle()
        damageLedger()
        await settle()
        XCTAssertTrue(texts().contains("Database Recovery") && texts().contains("Your history needs repair"), "\(texts())")
        XCTAssertFalse(texts().contains("Today"))
        XCTAssertEqual(width, MainWindow.width)
        XCTAssertTrue(buttons("go").isEmpty, "nothing to restore yet")

        try await addBackup()
        await settle()
        XCTAssertTrue(texts().contains("Latest backup"), "\(texts())")
        click(try XCTUnwrap(buttons("go").first))
        await settle()
        let backup = try XCTUnwrap(model.settingsState.recoveryBackups.first)
        XCTAssertEqual(recoveryActions, [.restore(backup)], "asked about first; the page itself restores nothing")

        var settings = model.settingsState
        settings.databaseRecoveryDisposition = .requiresRelaunch
        settings.statusMessage = "Restored and verified"
        model.commitSettingsState(settings)
        await settle()
        XCTAssertTrue(texts().contains("Restored and verified."), "a change of the settings alone is drawn too")
        click(try XCTUnwrap(buttons("go").first))
        await settle()
        XCTAssertEqual(recoveryActions, [.restore(backup), .quit])
    }

    private func assertInTheMiddle(_ message: String, line: UInt = #line) throws {
        let screen = try XCTUnwrap(TrayPlacement(desktop: Desktop(current: "KDE")).find())
        let middle = screen.middle(width: width, height: height)
        let position = try XCTUnwrap(TrayPlacement.position(of: window.widget))
        // Without a compositor, as here, GTK draws a border of a few pixels that counts for the size it asks for.
        XCTAssertEqual(Double(position.x), Double(middle.x), accuracy: 8, message, line: line)
        XCTAssertEqual(Double(position.y), Double(middle.y), accuracy: 8, message, line: line)
    }

    private func requireFirstRun() {
        var next = model.state
        next.lifecycle = .ready
        next.onboardingRequired = true
        next.isImporting = false
        model.commitState(next)
        window.update()
    }

    private func damageLedger() {
        var next = model.state
        next.health = next.health.replacing(database: .recoveryRequired(message: "damaged"))
        model.commitState(next)
        window.update()
    }

    private func addBackup() async throws {
        try await model.ledger.migrate()
        try await model.ledger.shutdown()
        let backups = folder.appending(path: "Backups")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: folder.appending(path: "ledger.sqlite"), to: backups.appending(path: "ledger-v1-100.sqlite")
        )
        await model.loadRecoveryBackups()
    }

    private func addFolders(_ names: [String]) throws {
        for name in names {
            try FileManager.default.createDirectory(at: home.appending(path: ".\(name)"), withIntermediateDirectories: true)
        }
    }

    /// Opt-in: writes every page, light and dark, to `TOKENBOARD_WINDOW_SNAPSHOT_DIR` for comparison with the mockup.
    func testRenderWindowForDesignReview() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_WINDOW_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_WINDOW_SNAPSHOT_DIR to render the window")
        }
        let settings = gtk_settings_get_default()
        // GNOME's own font until 48; what a bare container has is much wider.
        tb_use_font(settings, "Cantarell 11")
        for isDark in [false, true] {
            window.use(isDark: isDark)
            for page in [nil] + PopoverPage.allCases.map(Optional.some) {
                window.show(page)
                await settle()
                let name = "\(page?.rawValue ?? "front")-\(isDark ? "dark" : "light").png"
                try save(window.widget, to: URL(fileURLWithPath: directory).appending(path: name))
            }
            window.openMenu()
            await settle()
            let menu = try XCTUnwrap(window.menu)
            let name = "menu-\(isDark ? "dark" : "light").png"
            try save(menu, to: URL(fileURLWithPath: directory).appending(path: name))
            gtk_popover_popdown(tb_popover(menu))
            await settle()
        }
        let day = model.state
        func render(_ name: String) async throws {
            for isDark in [false, true] {
                window.use(isDark: isDark)
                await settle()
                let file = "\(name)-\(isDark ? "dark" : "light").png"
                try save(window.widget, to: URL(fileURLWithPath: directory).appending(path: file))
            }
        }
        requireFirstRun()
        try await render("first-run-none")
        try addFolders(["claude/projects", "codex/sessions"])
        firstRun.look()
        try await render("first-run-two")
        try addFolders(["gemini/tmp", "qwen/projects", "kimi/sessions", "copilot/session-state", "local/share/goose/sessions"])
        firstRun.look()
        try await render("first-run-seven")
        model.commitState(day)
        damageLedger()
        try await addBackup()
        try await render("recovery")
    }

    // MARK: Helpers

    private var width: Int { Int(gtk_widget_get_width(window.widget)) }
    private var height: Int { Int(gtk_widget_get_height(window.widget)) }

    /// Long enough for tasks and the next layout, also on a busy machine.
    private func settle(milliseconds: Int = 400) async {
        let end = ContinuousClock.now.advanced(by: .milliseconds(milliseconds))
        while ContinuousClock.now < end {
            while g_main_context_iteration(nil, 0) != 0 {}
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func press(_ key: Int32) { XCTAssertTrue(window.pressed(key, GdkModifierType(rawValue: 0))) }

    private func click(_ button: Widget) { tb_click(button) }

    private func all(_ widget: Widget) -> [Widget] {
        var found = gtk_widget_get_visible(widget) != 0 ? [widget] : []
        guard !found.isEmpty else { return [] }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            found += all(current)
            child = gtk_widget_get_next_sibling(current)
        }
        return found
    }

    private func buttons(_ style: String) -> [Widget] {
        all(window.widget).filter { gtk_widget_has_css_class($0, style) != 0 }
    }

    private func labels() -> [Widget] {
        all(window.widget).filter { String(cString: gtk_widget_get_css_name($0)) == "label" }
    }

    private func leftEdge(_ widget: Widget) -> Float {
        var origin = graphene_point_t(x: 0, y: 0), point = graphene_point_t()
        _ = gtk_widget_compute_point(widget, window.widget, &origin, &point)
        return point.x
    }

    private func text(_ label: Widget) -> String { String(cString: gtk_label_get_text(tb_label(label))) }
    private func texts() -> [String] { labels().map(text) }

    private func save(_ widget: Widget, to file: URL) throws {
        let paintable = gtk_widget_paintable_new(widget)
        defer { g_object_unref(gpointer(paintable)) }
        let snapshot = gtk_snapshot_new()
        // With the window's frame, which its width and height leave out.
        gdk_paintable_snapshot(
            paintable, snapshot, Double(gdk_paintable_get_intrinsic_width(paintable)),
            Double(gdk_paintable_get_intrinsic_height(paintable))
        )
        let node = try XCTUnwrap(gtk_snapshot_free_to_node(snapshot))
        defer { gsk_render_node_unref(node) }
        let texture = try XCTUnwrap(
            gsk_renderer_render_texture(gtk_native_get_renderer(gtk_widget_get_native(widget)), node, nil)
        )
        defer { g_object_unref(gpointer(texture)) }
        XCTAssertNotEqual(gdk_texture_save_to_png(texture, file.path), 0)
    }
}
