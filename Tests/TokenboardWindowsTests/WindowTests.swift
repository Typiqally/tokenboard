import CWindowsUI
import Foundation
import TokenboardAppLogicTestSupport
import TokenboardCore
import XCTest

@testable import TokenboardAppLogic
@testable import TokenboardWindows
@testable import TokenboardWindowsSystem

/// The real windows with a made-up week.
@MainActor
final class WindowTests: XCTestCase {
    private var folder: URL!
    private var home: URL!
    private var model: AppModel!
    private var theme: Theme!
    private var day: DayWindow!
    private var firstRun: FirstRun!
    private var setup: SetupWindow!
    private var recoveryActions: [DatabaseRecoveryPresentation.Action] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "tokenboard-\(UUID().uuidString)")
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..")
        Fonts.load(from: repository.standardizedFileURL.appending(path: "Resources/Fonts"))
        let services = try AppServices(
            paths: ApplicationPaths(root: folder),
            bundledCatalog: repository.standardizedFileURL.appending(path: "Resources/tokenboard-pricing.json")
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WindowTests.\(UUID().uuidString)"))
        let now = ReadmeScreenshotFixture.now
        theme = Theme()
        model = AppModel(
            ledger: services.ledger, queryService: services.queryService, coordinator: services.coordinator,
            pricingInbox: services.pricingInbox,
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: PathAccess()),
            preferences: AppPreferences(defaults: defaults), bundledCatalogData: services.bundledCatalogData,
            applicationPaths: services.paths, notifications: NotificationHub(makeNotifier: { nil }),
            screenLock: ScreenLock(), onlineChecks: FakeGitHub(), now: { now },
            calendar: ReadmeScreenshotFixture.calendar, sourcePicker: Dialogs(theme: theme), pasteboard: Clipboard(),
            localDataRevealer: Desktop()
        )
        model.commitState(try ReadmeScreenshotFixture.state())
        await model.workload.historyDidLoad(
            try ReadmeScreenshotFixture.workloadHistory(), calendar: ReadmeScreenshotFixture.calendar
        ).value
        home = folder.appending(path: "home")
        firstRun = FirstRun(model: model, home: home)
        day = DayWindow(model: model, theme: theme, now: { now })
        setup = SetupWindow(model: model, firstRun: firstRun, theme: theme) { [unowned self] in recoveryActions.append($0) }
    }

    override func tearDown() async throws {
        day?.close()
        setup?.close()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: The day

    func testEveryPageOpensAndEscapeGoesBackThenCloses() throws {
        day.show()
        let surface = try XCTUnwrap(day.surface)
        let front = surface.root.frame.height
        XCTAssertEqual(surface.root.frame.width, DayWindow.width)
        for page in PopoverPage.allCases {
            try click(FrontPage.key(page), in: surface)
            XCTAssertTrue(texts(surface).contains(page.title), "\(page)")
            XCTAssertNotEqual(surface.root.frame.height, front, "\(page) takes the front page's place")
            XCTAssertTrue(surface.pressed(Keys.escape, 0))
            XCTAssertEqual(surface.root.frame.height, front, "\(page)")
            XCTAssertEqual(surface.focused, FrontPage.key(page), "the keyboard stays on \(page)")
        }
        XCTAssertTrue(day.isShown)
        XCTAssertTrue(surface.pressed(Keys.escape, 0))
        XCTAssertFalse(day.isShown)
    }

    /// Whatever is shown, on any day: everything inside the window and nothing on top of something else.
    func testEveryDayAndPageFitsItsWindow() throws {
        day.show()
        let surface = try XCTUnwrap(day.surface)
        for offset in 0...6 {
            for page in [nil] + PopoverPage.allCases.map(Optional.some) {
                day.select(dayOffset: offset)
                if let page { day.open(page) }
                assertFits(surface, "day \(offset), \(page?.rawValue ?? "front")")
            }
        }
    }

    func testADayOfTheWeekOpensThatDayAndClosingReturnsToToday() throws {
        day.show(.week)
        let surface = try XCTUnwrap(day.surface)
        XCTAssertEqual(surface.buttons.filter { $0.key.hasPrefix("day.") }.count, 7)
        try click("day.1", in: surface)
        XCTAssertTrue(texts(surface).contains("Yesterday"), "\(texts(surface))")
        day.close()
        day.show()
        XCTAssertTrue(texts(try XCTUnwrap(day.surface)).contains("Today"))
    }

    func testOnlyAChangeBuildsTheViewsAgainAndTheKeyboardStays() throws {
        day.show()
        let surface = try XCTUnwrap(day.surface)
        surface.focus(FrontPage.key(.usage), visibly: true)
        let root = surface.root
        day.update()
        XCTAssertTrue(surface.root === root, "nothing changed")
        model.commitState(try WorkdayFixtures.readyState())
        day.update()
        XCTAssertFalse(surface.root === root)
        XCTAssertEqual(surface.focused, FrontPage.key(.usage), "new numbers leave the keyboard's place")
    }

    func testTheKeyboardReachesEveryButtonAndPressesIt() throws {
        day.show()
        let surface = try XCTUnwrap(day.surface)
        var reached: [String] = []
        for _ in surface.buttons {
            XCTAssertTrue(surface.pressed(Keys.tab, 0))
            reached.append(try XCTUnwrap(surface.focused))
        }
        XCTAssertEqual(reached, surface.buttons.map(\.key))
        surface.focus(FrontPage.key(.usage))
        XCTAssertTrue(surface.pressed(Keys.down, 0))
        XCTAssertEqual(surface.focused, FrontPage.key(.projects))
        XCTAssertTrue(surface.pressed(Keys.enter, 0))
        XCTAssertEqual(day.page, .projects)
    }

    /// Another font would do, but the window would not look like the design.
    func testTheTextsUseTheFontsThatComeWithTheApp() {
        day.show()
        for family in [LookFonts.textFamily, LookFonts.displayFamily] { XCTAssertEqual(tbw_has_font(family), 1, family) }
    }

    func testEveryIconCanBeRead() {
        for icon in LookIcon.allCases {
            for shape in icon.shapes {
                let data = switch shape {
                case let .line(data), let .filled(data), let .dots(data, _): data
                }
                // The last command of the path is there too, so reading did not stop halfway.
                let commands = data.filter { "MLHVCAZ".contains($0) }.count
                XCTAssertEqual(PathData(data).segments.count, commands, "\(icon)")
            }
        }
    }

    // MARK: First run

    func testTheFirstRunListsToolsAndKeepsASwitchInUse() throws {
        try addFolders(["claude/projects", "codex/sessions"])
        requireFirstRun()
        XCTAssertTrue(setup.isNeeded)
        setup.show()
        let surface = try XCTUnwrap(setup.surface)
        XCTAssertTrue(texts(surface).contains("Found 2 tools"), "\(texts(surface))")
        XCTAssertTrue(names(surface).contains { $0.contains("~/.claude/projects") }, "\(names(surface))")
        assertFits(surface, "two tools")
        let switches = surface.buttons.filter { $0.key.hasPrefix("tool.") }
        XCTAssertEqual(switches.map(\.isOn), [true, true])

        surface.focus(switches[0].key)
        try click(switches[0].key, in: surface)
        XCTAssertEqual(surface.buttons.first { $0.key == switches[0].key }?.isOn, false)
        XCTAssertEqual(surface.focused, switches[0].key, "the switch keeps the keyboard")
        XCTAssertNotNil(surface.buttons.first { $0.key == "start" })
        try click(switches[1].key, in: surface)
        XCTAssertNil(surface.buttons.first { $0.key == "start" }, "nothing to read")

        var next = model.state
        next.onboardingRequired = false
        model.commitState(next)
        XCTAssertFalse(setup.isNeeded)
    }

    func testALongListOfToolsScrolls() throws {
        requireFirstRun()
        setup.show()
        let surface = try XCTUnwrap(setup.surface)
        XCTAssertTrue(texts(surface).contains("No logs found yet"), "\(texts(surface))")
        try addFolders(["claude/projects", "codex/sessions", "gemini/tmp", "qwen/projects", "kimi/sessions",
                        "grok/sessions", "copilot/session-state", "openclaw/agents"])
        firstRun.look()
        XCTAssertTrue(texts(surface).contains("Found 8 tools"), "\(texts(surface))")
        XCTAssertLessThan(surface.root.frame.height, 660, "it fits a small laptop's screen")
        let list = try XCTUnwrap(scroller("tools", in: surface))
        XCTAssertGreaterThan(list.range, 0)
        let last = try XCTUnwrap(surface.buttons.last { $0.key.hasPrefix("tool.") })
        surface.focus(last.key)
        XCTAssertLessThanOrEqual(last.frame.maxY, list.frame.maxY, "the keyboard brings it into sight")
    }

    // MARK: Recovery

    func testDamagedDataOffersTheNextStep() async throws {
        damageLedger()
        XCTAssertTrue(setup.isNeeded)
        setup.show()
        let surface = try XCTUnwrap(setup.surface)
        XCTAssertTrue(texts(surface).contains("Your history needs repair"), "\(texts(surface))")
        XCTAssertNil(surface.buttons.first { $0.key == "next" }, "nothing to restore yet")

        try await addBackup()
        setup.update()
        assertFits(surface, "a backup")
        try click("next", in: surface)
        let backup = try XCTUnwrap(model.settingsState.recoveryBackups.first)
        XCTAssertEqual(recoveryActions, [.restore(backup)], "asked about first; the window itself restores nothing")

        var settings = model.settingsState
        settings.databaseRecoveryDisposition = .requiresRelaunch
        settings.statusMessage = "Restored and verified"
        model.commitSettingsState(settings)
        XCTAssertTrue(texts(surface).contains("Restored and verified."), "a change of the settings alone is drawn too")
        try click("next", in: surface)
        XCTAssertEqual(recoveryActions, [.restore(backup), .quit])
    }

    // MARK: Dialogs

    func testReturnNeverDeletesAndEscapeAnswersNothing() async throws {
        let dialogs = Dialogs(theme: theme)
        for (key, expected) in [(Keys.enter, Optional(1)), (Keys.escape, nil)] {
            let answer = Task { await dialogs.ask("Reset?", "It cannot be undone.", answers: ["Reset", "Cancel"], preferred: 1) }
            while dialogs.surfaces.isEmpty { await Task.yield() }
            let surface = try XCTUnwrap(dialogs.surfaces.first)
            assertFits(surface, "a question")
            XCTAssertTrue(surface.pressed(key, 0))
            let given = await answer.value
            XCTAssertEqual(given, expected)
            XCTAssertTrue(dialogs.surfaces.isEmpty)
        }
    }

    // MARK: Pictures

    /// Opt-in: writes every page, light and dark, to `TOKENBOARD_WINDOW_SNAPSHOT_DIR` for comparison with the mockup.
    func testRenderWindowForDesignReview() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_WINDOW_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_WINDOW_SNAPSHOT_DIR to render the windows")
        }
        func save(_ surface: Surface?, _ name: String) throws {
            let surface = try XCTUnwrap(surface, name)
            for isDark in [false, true] {
                theme.use(isDark: isDark)
                day.useTheme()
                setup.useTheme()
                let file = URL(fileURLWithPath: directory).appending(path: "\(name)-\(isDark ? "dark" : "light").png")
                XCTAssertEqual(tbw_window_save_picture(surface.window, file.nativePath), 0, name)
            }
        }
        for page in [nil] + PopoverPage.allCases.map(Optional.some) {
            day.show(page)
            try save(day.surface, page?.rawValue ?? "front")
        }
        day.show()
        day.surface?.focus(FrontPage.key(.usage), visibly: true)
        try save(day.surface, "focus")
        day.close()

        let ready = model.state
        requireFirstRun()
        setup.show()
        try save(setup.surface, "first-run-none")
        try addFolders(["claude/projects", "codex/sessions"])
        firstRun.look()
        try save(setup.surface, "first-run-two")
        try addFolders(["gemini/tmp", "qwen/projects", "kimi/sessions", "copilot/session-state", "grok/sessions"])
        firstRun.look()
        try save(setup.surface, "first-run-seven")
        model.commitState(ready)
        damageLedger()
        try await addBackup()
        setup.show()
        try save(setup.surface, "recovery")

        let dialogs = Dialogs(theme: theme)
        let notice = Task { await dialogs.ask(
            OnlineCheckDisclosure.title, OnlineCheckDisclosure.message,
            answers: [OnlineCheckDisclosure.allow, OnlineCheckDisclosure.stayOffline], preferred: 0
        ) }
        while dialogs.surfaces.isEmpty { await Task.yield() }
        for isDark in [false, true] {
            theme.use(isDark: isDark)
            dialogs.useTheme()
            let file = URL(fileURLWithPath: directory).appending(path: "online-\(isDark ? "dark" : "light").png")
            tbw_window_save_picture(try XCTUnwrap(dialogs.surfaces.first).window, file.nativePath)
        }
        dialogs.cancelAll()
        _ = await notice.value
    }

    // MARK: Helpers

    private func click(_ key: String, in surface: Surface, file: StaticString = #filePath, line: UInt = #line) throws {
        try XCTUnwrap(surface.buttons.first { $0.key == key }, key, file: file, line: line).action()
    }

    private func texts(_ surface: Surface) -> [String] {
        var texts: [String] = []
        surface.root.visit { if let label = $0 as? Label { texts.append(label.text) } }
        return texts
    }

    private func names(_ surface: Surface) -> [String] {
        var names: [String] = []
        surface.root.visit { if let name = $0.name { names.append(name) } }
        return names
    }

    private func scroller(_ key: String, in surface: Surface) -> Scroller? {
        var found: Scroller?
        surface.root.visit { if let scroller = $0 as? Scroller, scroller.key == key { found = scroller } }
        return found
    }

    /// Everything stays within what it is in, and no text is cut that has room to go on.
    private func assertFits(_ surface: Surface, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(surface.root.frame.width, surface.width, context, file: file, line: line)
        surface.root.visit { view in
            let frame = view.frame
            XCTAssertTrue(
                frame.x >= 0 && frame.maxX <= surface.width + 0.5, "\(context): \(type(of: view)) \(frame)", file: file, line: line
            )
            if let label = view as? Label {
                XCTAssertFalse(label.isCut, "\(context): \(label.text)", file: file, line: line)
            }
            if view is Row, let last = view.children.last {
                XCTAssertLessThanOrEqual(last.frame.maxX, frame.maxX + 0.5, context, file: file, line: line)
            }
        }
    }

    private func requireFirstRun() {
        var next = model.state
        next.lifecycle = .ready
        next.onboardingRequired = true
        next.isImporting = false
        model.commitState(next)
        setup.update()
    }

    private func damageLedger() {
        var next = model.state
        next.health = next.health.replacing(database: .recoveryRequired(message: "damaged"))
        model.commitState(next)
        setup.update()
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
}
