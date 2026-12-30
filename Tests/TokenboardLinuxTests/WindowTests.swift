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

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["DISPLAY"] != nil || environment["WAYLAND_DISPLAY"] != nil else { throw XCTSkip("no display") }
        gtk_init_check()
        _ = try XCTUnwrap(gdk_display_get_default(), "a display is named but does not answer")
        folder = FileManager.default.temporaryDirectory.appending(path: "tokenboard-\(UUID().uuidString)")
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..")
        gtk_icon_theme_add_search_path(
            gtk_icon_theme_get_for_display(gdk_display_get_default()),
            repository.standardizedFileURL.appending(path: "Resources/Linux/icons").path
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
            screenLock: SessionLockMonitor(bus: nil), now: { now },
            calendar: ReadmeScreenshotFixture.calendar, sourcePicker: Dialogs(), pasteboard: DisplayClipboard(),
            localDataRevealer: FileRevealer(bus: nil)
        )
        model.commitState(try ReadmeScreenshotFixture.state())
        await model.workload.historyDidLoad(
            try ReadmeScreenshotFixture.workloadHistory(), calendar: ReadmeScreenshotFixture.calendar
        )
        application = gtk_application_new("com.tokenboard.test", G_APPLICATION_NON_UNIQUE)
        g_application_register(tb_application(application), nil, nil)
        window = MainWindow(application: application, model: model, now: { now }) { [model] in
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
        XCTAssertEqual(width, 360)
        let front = height
        for (index, page) in ["Pace", "Usage", "Projects", "Output", "This week"].enumerated() {
            let rows = buttons("day") + buttons("line")
            XCTAssertEqual(rows.count, 5)
            click(rows[index])
            await settle()
            XCTAssertTrue(texts().contains(page), page)
            XCTAssertNotEqual(height, front, "\(page) takes the front page's place")
            XCTAssertEqual(width, 360, page)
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
                gtk_widget_measure(gtk_window_get_child(tb_window(window.widget)), GTK_ORIENTATION_VERTICAL, 360, &least, nil, nil, nil)
                XCTAssertEqual(width, 360, "day \(day), \(String(describing: page))")
                let content = gtk_widget_get_height(gtk_window_get_child(tb_window(window.widget)))
                XCTAssertEqual(content, least, "day \(day), \(String(describing: page))")
            }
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
        let names = Array(Icons.names.values) + (0...TrayGlyph.steps).map(TrayGlyph.dial) + [
            TrayGlyph.unavailable, BuildInfo.bundleIdentifier, "alarm-symbolic", "checkbox-checked-symbolic",
            "dialog-information-symbolic", "dialog-warning-symbolic", "folder-symbolic", "go-next-symbolic",
            "go-previous-symbolic", "open-menu-symbolic", "view-refresh-symbolic", "x-office-calendar-symbolic",
        ]
        for name in names { XCTAssertNotEqual(gtk_icon_theme_has_icon(theme, name), 0, name) }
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
    }

    // MARK: Helpers

    private var width: Int { Int(gtk_widget_get_width(window.widget)) }
    private var height: Int { Int(gtk_widget_get_height(window.widget)) }

    /// Long enough for a button, which shows itself pressed for a quarter second before it counts as clicked.
    private func settle(milliseconds: Int = 400) async {
        let end = ContinuousClock.now.advanced(by: .milliseconds(milliseconds))
        while ContinuousClock.now < end {
            while g_main_context_iteration(nil, 0) != 0 {}
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func press(_ key: Int32) { XCTAssertTrue(window.pressed(key, GdkModifierType(rawValue: 0))) }

    private func click(_ button: Widget) { gtk_widget_activate(button) }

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

    private func text(_ label: Widget) -> String { String(cString: gtk_label_get_text(tb_label(label))) }
    private func texts() -> [String] { labels().map(text) }

    private func save(_ widget: Widget, to file: URL) throws {
        let paintable = gtk_widget_paintable_new(widget)
        defer { g_object_unref(gpointer(paintable)) }
        let snapshot = gtk_snapshot_new()
        gdk_paintable_snapshot(
            paintable, snapshot, Double(gtk_widget_get_width(widget)), Double(gtk_widget_get_height(widget))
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
