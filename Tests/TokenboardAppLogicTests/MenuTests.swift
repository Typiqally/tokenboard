import TokenboardAppLogicTestSupport
import TokenboardCore
import XCTest

@testable import TokenboardAppLogic

final class MenuTests: XCTestCase {
    // MARK: Settings

    func testTheMenuKeepsItsOrderAndOnlyTheSystemsOwnWordsDiffer() {
        let mac = SettingsMenu.entries(settings(), wording: .macOS, statusValue: SystemWording.macOS.statusValue)
        let linux = SettingsMenu.entries(settings(), wording: .linux, statusValue: SystemWording.linux.statusValue)
        XCTAssertEqual(mac.compactMap(\.title), [
            "Menu Bar Shows", "Headline", "Tokens", "Currency", "Density Colors", "Pricing", "Online Checks", "Log Folders",
            "Workload", "Notifications", "Launch at Login", "Track projects", "Delete project detail…",
            "Count lines from git", "Share Activity on Discord", "About Tokenboard", "Quit Tokenboard",
        ])
        XCTAssertEqual(linux.compactMap(\.title), [
            "Tray Shows", "Headline", "Tokens", "Currency", "Density Colors", "Pricing", "Online Checks", "Log Folders",
            "Workload", "Notifications", "Start at Login", "Track Projects", "Delete Project Detail…",
            "Count Lines from Git", "Share Activity on Discord", "About Tokenboard", "Quit Tokenboard",
        ])
        XCTAssertEqual(commands(mac), commands(linux), "the same choices behind the words")

        let windows = SettingsMenu.entries(settings(), wording: .windows, statusValue: SystemWording.windows.statusValue)
        XCTAssertEqual(windows.compactMap(\.title), [
            "Tooltip Shows", "Headline", "Tokens", "Currency", "Density Colors", "Pricing", "Online Checks", "Log Folders",
            "Workload", "Notifications", "Start with Windows", "Track Projects", "Delete Project Detail…",
            "Count Lines from Git", "Share Activity on Discord", "About Tokenboard", "Quit Tokenboard",
        ])
        XCTAssertEqual(commands(mac), commands(windows), "the same choices behind the words")
    }

    func testTheStatusValueIsLeftOutWithoutAPlaceForIt() {
        let entries = SettingsMenu.entries(settings(), wording: .linux, statusValue: nil)
        XCTAssertEqual(entries.first?.title, "Headline")
        XCTAssertFalse(commands(entries).contains { if case .menuBarValue = $0 { true } else { false } })
    }

    func testTheTraysDialIsEmptyAndFullOnlyWhenTheDayIs() throws {
        XCTAssertEqual([0, 0.001, 0.5, 0.999, 1].map(TrayGlyph.step), [0, 1, 12, 23, 24])
        let icons = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/Linux/icons/hicolor/scalable/status").standardizedFileURL
        let names = (0...TrayGlyph.steps).map(TrayGlyph.dial) + [TrayGlyph.unavailable]
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: icons.path)), Set(names.map { "\($0).svg" })
        )
        XCTAssertEqual(TrayGlyph.name(.dial(progress: 0.3)), "tokenboard-dial-07-symbolic")
        XCTAssertEqual(TrayGlyph.name(.system("exclamationmark.triangle")), TrayGlyph.unavailable)
        XCTAssertEqual(TrayGlyph.name(.system("hourglass")), TrayGlyph.dial(0))
    }

    func testOtherSystemsWordsNameNothingFromTheMac() {
        for wording in [SystemWording.linux, .windows] {
            let text = String(describing: SettingsMenu.entries(settings(denied: true), wording: wording, statusValue: wording.statusValue))
            for word in ["macOS", "Finder", "System Settings", "Menu Bar", "⌘"] + (wording == .linux ? ["⚙︎"] : []) {
                XCTAssertFalse(text.contains(word), "\(word) in \(wording.statusValue)")
            }
        }
    }

    func testARefusalIsExplainedOnlyWhereTheSystemTellsIt() throws {
        let state = settings(denied: true).notifications
        for wording in [SystemWording.macOS, .windows] {
            XCTAssertTrue(commands([SettingsMenu.notifications(state, wording: wording)]).contains(.openNotificationSettings))
            let allowed = SettingsMenu.notifications(settings().notifications, wording: wording)
            XCTAssertFalse(commands([allowed]).contains(.openNotificationSettings))
        }
        XCTAssertFalse(commands([SettingsMenu.notifications(state, wording: .linux)]).contains(.openNotificationSettings))
    }

    func testChecksAndActionsAreTold() throws {
        let entries = SettingsMenu.entries(settings(), wording: .linux, statusValue: nil)
        XCTAssertEqual(try choice("Start at Login", in: entries).isChecked, true)
        XCTAssertEqual(try choice("Track Projects", in: entries).isChecked, false)
        XCTAssertNil(try choice("About Tokenboard", in: entries).isChecked, "an action carries no checkmark")
    }

    // MARK: Tray

    func testTheTrayMenuAnswersInWordsAndOpensEachPage() throws {
        let entries = TrayMenu.entries(try presentation(WorkdayFixtures.projectState()), workload: nil)
        XCTAssertEqual(entries.first?.title, "2h 40m estimated focus")
        XCTAssertEqual(Array(entries.compactMap(\.title).suffix(3)), ["Open Tokenboard", "Refresh", "Quit Tokenboard"])
        XCTAssertTrue(entries.contains { $0.title?.hasPrefix("Usage: 413M, ≈ $98.40") == true })
        let projects = try XCTUnwrap(entries.first { $0.title?.hasPrefix("Projects: ") == true })
        guard case let .submenu(_, _, rows) = projects else { return XCTFail("projects are listed") }
        XCTAssertEqual(rows.last, .item("Open Projects", .open(.projects)))
        XCTAssertGreaterThan(rows.count, 2)
        for page in PopoverPage.allCases where page != .pace {
            XCTAssertTrue(commands(entries).contains(.open(page)), page.title)
        }
    }

    func testTheTrayMenuStillOpensAndQuitsBeforeTheFirstImport() throws {
        let entries = TrayMenu.entries(try presentation(.initial()), workload: nil)
        XCTAssertEqual(commands(entries), [.open(nil), .open(nil), .refresh, .quit])
    }

    func testTheToolTipLeadsWithTheChosenValue() throws {
        let ready = try presentation(WorkdayFixtures.projectState())
        XCTAssertEqual(
            TrayToolTip.make(ready, value: .focusTime),
            TrayToolTip(title: "2h 40m estimated focus", body: "413M tokens, ≈ $98.40")
        )
        XCTAssertEqual(TrayToolTip.make(ready, value: .tokens).title, "413M tokens")
        XCTAssertEqual(TrayToolTip.make(ready, value: .apiValue).body, "2h 40m estimated focus, 413M tokens")
    }

    // MARK: Helpers

    private func presentation(_ state: AppPublishedState) throws -> WorkdayPopoverPresentation {
        .make(state: state, dayOffset: 0, now: WorkdayFixtures.now, calendar: WorkdayFixtures.calendar)
    }

    private func settings(denied: Bool = false) -> SettingsMenuState {
        SettingsMenuState(
            menuBarValue: .focusTime,
            tokenScope: .all,
            currencies: DisplayCurrency.allCases.map {
                .init(currency: $0, title: $0.rawValue, isSelected: $0 == .usd, isAvailable: true)
            },
            pricingStatus: "Active catalog: synthetic",
            unpricedModels: [],
            sources: Provider.allCases.map {
                .init(provider: $0, title: $0.displayName, detail: "Not granted", canRevoke: false, isInUse: false)
            },
            canChangeSources: true,
            launchAtLogin: true,
            projectTracking: false,
            discordEnabled: false,
            discordAvailable: true,
            discordStatus: nil,
            offersDiscordRetry: false,
            needsDatabaseRecovery: false,
            isLocked: false,
            notifications: NotificationsMenuState(
                workloadReminders: true, alerts: .default, available: true, denied: denied, currency: .usd
            )
        )
    }

    private func commands<Command>(_ entries: [MenuEntry<Command>]) -> [Command] {
        entries.flatMap { entry -> [Command] in
            switch entry {
            case let .choice(choice): [choice.command]
            case let .submenu(_, _, entries): commands(entries)
            case .info, .separator: []
            }
        }
    }

    private func choice<Command>(_ title: String, in entries: [MenuEntry<Command>]) throws -> MenuChoice<Command> {
        try XCTUnwrap(entries.lazy.compactMap { entry -> MenuChoice<Command>? in
            if case let .choice(choice) = entry, choice.title == title { choice } else { nil }
        }.first)
    }
}
