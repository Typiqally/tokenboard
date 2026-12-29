import AppKit
import Foundation
import XCTest
@testable import TokenboardApp
import TokenboardCore

/// When Tokenboard goes online: only after the notice, only for what is on, about once a day.
@MainActor
final class OnlineCheckControllerTests: XCTestCase {
    private var suites: [String] = []
    private let start = Date(timeIntervalSince1970: 1_798_000_000)

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    // MARK: The notice

    func testNothingIsRequestedBeforeTheNoticeIsAnswered() async {
        let setup = makeSetup(disclosed: false)
        setup.controller.start()
        await setup.controller.checkNow()
        await setup.controller.update(OnlineCheckSettings(updatesPrices: true, checksForNewVersions: false))
        await settle()

        XCTAssertTrue(setup.controller.needsDisclosure)
        XCTAssertEqual(setup.network.requests, [])
        await setup.controller.stop()
    }

    func testAllowingStartsTheFirstCheckAndIsRemembered() async {
        let setup = makeSetup(disclosed: false)
        setup.controller.start()
        setup.controller.acknowledgeDisclosure(.default)
        await eventually { setup.controller.record.lastSuccess != nil }

        XCTAssertEqual(setup.network.requests, ["prices", "release"])
        XCTAssertEqual(setup.installed.values, [Data("list".utf8)])
        XCTAssertFalse(setup.controller.needsDisclosure)
        XCTAssertGreaterThanOrEqual(setup.preferences.onlineCheckDisclosureVersion, 1)
        await setup.controller.stop()
    }

    func testStayingOfflineRequestsNothingEverAndIsRemembered() async {
        let setup = makeSetup(disclosed: false)
        setup.controller.start()
        setup.controller.acknowledgeDisclosure(.offline)
        await setup.controller.checkNow()
        await settle()

        XCTAssertEqual(setup.network.requests, [])
        XCTAssertFalse(setup.controller.needsDisclosure)
        XCTAssertEqual(setup.preferences.onlineCheckSettings, .offline)
        XCTAssertFalse(setup.controller.canCheck)
        await setup.controller.stop()
    }

    func testABuildWithoutANetworkClientNeverAsks() {
        let setup = makeSetup(disclosed: false, online: false)
        XCTAssertFalse(setup.controller.needsDisclosure)
        setup.controller.acknowledgeDisclosure(.default)
        XCTAssertEqual(setup.preferences.onlineCheckDisclosureVersion, 0, "a later build with one still asks")
        XCTAssertEqual(OnlineChecksMenuState.make(setup.controller, now: start, calendar: .current).status, "Unavailable in this build")
    }

    func testUnreadableStoredChoicesStayOffline() {
        let setup = makeSetup()
        XCTAssertEqual(setup.preferences.onlineCheckSettings, .default)
        setup.preferences.defaults.set(Data("nope".utf8), forKey: "onlineChecks.settings.v1")
        XCTAssertEqual(setup.preferences.onlineCheckSettings, .offline)
    }

    // MARK: Schedule

    func testRelaunchingWithinADayDoesNotAskAgain() async {
        let setup = makeSetup()
        var record = OnlineCheckRecord()
        record.lastAttempt = start.addingTimeInterval(-3600)
        setup.preferences.onlineCheckRecord = record
        let relaunched = makeController(setup)
        relaunched.start()
        await eventually { setup.clock.slept == [23 * 3600] }

        XCTAssertEqual(setup.network.requests, [])
        await relaunched.stop()
    }

    func testChecksRepeatDailyAndRetryAFailureSooner() async {
        let setup = makeSetup()
        setup.network.failsPrices = true
        setup.controller.start()
        await eventually { setup.clock.slept.count == 1 }
        XCTAssertEqual(setup.clock.slept, [3600], "a failure is tried again in an hour")
        XCTAssertEqual(setup.controller.record.failures, 1)
        XCTAssertNil(setup.controller.record.lastSuccess)
        XCTAssertEqual(setup.controller.record.latestRelease, ReleaseVersion("0.11.0"), "one failing does not stop the other")

        setup.network.failsPrices = false
        setup.time.advance(3600)
        setup.clock.wake()
        await eventually { setup.clock.slept.count == 2 }
        XCTAssertEqual(setup.clock.slept.last, 24 * 3600)
        XCTAssertEqual(setup.controller.record.failures, 0)
        XCTAssertEqual(setup.network.requests, ["prices", "release", "prices", "release"])
        await setup.controller.stop()
    }

    func testAFailedCheckNowIsRetriedWhenTheMenuSays() async {
        let setup = makeSetup()
        setup.controller.start()
        await eventually { setup.clock.slept == [24 * 3600] }
        setup.network.failsPrices = true
        setup.time.advance(3600)

        await setup.controller.checkOnRequest()

        await eventually { setup.clock.slept == [24 * 3600, 3600] }
        await setup.controller.stop()
    }

    func testStoppingEndsTheScheduleAndTheRequestOnItsWay() async {
        let setup = makeSetup()
        setup.network.hangs = true
        setup.controller.start()
        await eventually { setup.network.requests == ["prices"] }

        await setup.controller.stop()

        XCTAssertEqual(setup.installed.values, [])
        XCTAssertFalse(setup.controller.isChecking)
        XCTAssertNil(setup.controller.record.lastAttempt, "an interrupted check is still due")
        XCTAssertEqual(setup.controller.record.failures, 0)
        await setup.controller.checkNow()
        XCTAssertEqual(setup.network.requests, ["prices"], "nothing runs after stopping")
    }

    // MARK: Choices

    func testEachCheckRunsOnlyWhileItIsOn() async {
        let setup = makeSetup()
        setup.preferences.onlineCheckSettings = OnlineCheckSettings(updatesPrices: false, checksForNewVersions: true)
        let controller = makeController(setup)
        controller.start()
        await eventually { controller.record.lastSuccess != nil }
        XCTAssertEqual(setup.network.requests, ["release"])

        await controller.update(OnlineCheckSettings(updatesPrices: true, checksForNewVersions: false))
        XCTAssertEqual(setup.network.requests, ["release", "prices"], "turning one on checks right away")

        await controller.update(.offline)
        await controller.checkNow()
        XCTAssertEqual(setup.network.requests, ["release", "prices"])
        XCTAssertEqual(setup.preferences.onlineCheckSettings, .offline)
        await controller.stop()
    }

    func testTurningPricesOffDiscardsAListOnItsWay() async {
        let setup = makeSetup()
        setup.network.hangs = true
        setup.controller.start()
        await eventually { setup.network.requests == ["prices"] }
        setup.network.hangs = false

        await setup.controller.update(OnlineCheckSettings(updatesPrices: false, checksForNewVersions: true))

        XCTAssertEqual(setup.installed.values, [])
        XCTAssertEqual(setup.network.requests, ["prices", "release"], "the other check still runs")
        await setup.controller.stop()
    }

    // MARK: New versions

    func testOnlyANewerVersionIsOffered() async {
        for (latest, offered) in [("0.9.9", nil), ("0.10.0", nil), ("0.11.0", "0.11.0")] as [(String, String?)] {
            let setup = makeSetup()
            setup.network.release = ReleaseVersion(latest)!
            var reported: [String] = []
            setup.controller.onNewVersion = { reported.append($0.description) }
            setup.controller.start()
            await eventually { setup.controller.record.lastSuccess != nil }
            await setup.controller.stop()

            XCTAssertEqual(setup.controller.newVersion?.description, offered)
            XCTAssertEqual(reported, offered.map { [$0] } ?? [])
        }
    }

    func testANewVersionIsNotifiedOnceAndItsButtonOpensTheRelease() async throws {
        let setup = makeSetup()
        let notifier = FakeNotifier()
        let hub = NotificationHub(makeNotifier: { notifier })
        let alerts = AlertController(preferences: setup.preferences, notifications: hub)
        let version = try XCTUnwrap(ReleaseVersion("0.11.0"))
        alerts.reportNewVersion(version)
        XCTAssertNil(setup.preferences.alertMemory.announcedVersion, "not marked reported before macOS can deliver")

        await hub.prepare(requestingPermission: true)
        alerts.reportNewVersion(version)
        alerts.reportNewVersion(version)
        await eventually { !notifier.delivered.isEmpty }
        await settle()

        XCTAssertEqual(notifier.delivered.map(\.title), ["Tokenboard 0.11.0 is available"])
        var opened: [ReleaseVersion] = []
        alerts.onShowRelease = { opened.append($0) }
        await alerts.performAction(for: .newVersion)
        XCTAssertEqual(opened, [version])
    }

    // MARK: Menu

    func testMenuShowsTheChoicesAndSendsCommands() throws {
        var commands: [SettingsMenuCommand] = []
        let builder = SettingsMenuBuilder { commands.append($0) }
        let item = builder.onlineChecksSubmenu(OnlineChecksMenuState(
            settings: OnlineCheckSettings(updatesPrices: true, checksForNewVersions: false),
            canChange: true, canCheckNow: true, status: "Not checked yet"
        ))
        let menu = try XCTUnwrap(item.submenu)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), [
            "About once a day, from Tokenboard’s GitHub page", "Sends nothing about you or your usage",
            "Update Prices", "Check for New Versions", "Not checked yet", "Check Now",
        ])
        XCTAssertEqual(menu.item(withTitle: "Update Prices")?.state, .on)
        XCTAssertEqual(menu.item(withTitle: "Check for New Versions")?.state, .off)
        for title in ["Update Prices", "Check for New Versions", "Check Now"] {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        XCTAssertEqual(commands, [.online(.togglePrices), .online(.toggleNewVersions), .online(.checkNow)])
        withExtendedLifetime(builder) {}
    }

    func testMenuBeforeTheNoticeReadsAsOffAndCannotBeChanged() {
        let setup = makeSetup(disclosed: false)
        let state = OnlineChecksMenuState.make(setup.controller, now: start, calendar: .current)
        XCTAssertEqual(state.settings, .offline)
        XCTAssertFalse(state.canChange)
        XCTAssertFalse(state.canCheckNow)
        XCTAssertEqual(state.status, "Off until setup is finished")
    }

    func testStatusSaysWhenTheLastCheckWas() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func status(offline: Bool = false, checking: Bool = false, _ record: OnlineCheckRecord = OnlineCheckRecord()) -> String {
            OnlineChecksMenuState.status(
                isDisclosed: true, isOffline: offline, isChecking: checking, record: record, now: start, calendar: calendar
            )
        }
        XCTAssertEqual(status(offline: true), "Off, Tokenboard stays offline")
        XCTAssertEqual(status(checking: true), "Checking GitHub…")
        XCTAssertEqual(status(), "Not checked yet")
        var record = OnlineCheckRecord()
        record.lastAttempt = start
        record.lastSuccess = start
        XCTAssertTrue(status(record).hasPrefix("Last checked at "), status(record))
        record.lastSuccess = start.addingTimeInterval(-3 * 24 * 3600)
        XCTAssertTrue(status(record).hasPrefix("Last checked on "), status(record))
        record.failures = 1
        XCTAssertTrue(status(record).hasPrefix("Last check failed, next "), status(record))
    }

    // MARK: Fixtures

    private typealias Setup = (
        controller: OnlineCheckController, preferences: AppPreferences, network: FakeGitHub, clock: ManualClock,
        time: ManualTime, installed: Installed
    )

    private func makeSetup(disclosed: Bool = true, online: Bool = true) -> Setup {
        let suite = "OnlineCheckControllerTests.\(UUID().uuidString)"
        suites.append(suite)
        let preferences = AppPreferences(defaults: UserDefaults(suiteName: suite)!)
        if disclosed { preferences.onlineCheckDisclosureVersion = 1 }
        let network = FakeGitHub()
        let clock = ManualClock()
        let time = ManualTime(start)
        let installed = Installed()
        let controller = OnlineCheckController(
            preferences: preferences, fetcher: online ? network : nil, currentVersion: ReleaseVersion("0.10.0"),
            now: { time.now }, clock: clock
        ) { data, _ in
            installed.append(data)
            return .installed(catalogID: "published")
        }
        return (controller, preferences, network, clock, time, installed)
    }

    /// Another launch over the same preferences.
    private func makeController(_ setup: Setup) -> OnlineCheckController {
        OnlineCheckController(
            preferences: setup.preferences, fetcher: setup.network, currentVersion: ReleaseVersion("0.10.0"),
            now: { setup.time.now }, clock: setup.clock
        ) { data, _ in
            setup.installed.append(data)
            return .alreadyCurrent
        }
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    private func eventually(line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("never became true", line: line)
    }
}

/// GitHub as the app sees it, without a network.
final class FakeGitHub: OnlineCheckFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var _failsPrices = false
    private var _hangs = false
    private var _release = ReleaseVersion("0.11.0")!

    var requests: [String] { lock.withLock { log } }
    var failsPrices: Bool { get { lock.withLock { _failsPrices } } set { lock.withLock { _failsPrices = newValue } } }
    var hangs: Bool { get { lock.withLock { _hangs } } set { lock.withLock { _hangs = newValue } } }
    var release: ReleaseVersion { get { lock.withLock { _release } } set { lock.withLock { _release = newValue } } }

    func pricingCatalog() async throws -> Data {
        lock.withLock { log.append("prices") }
        if hangs { try await Task.sleep(for: .seconds(60)) }
        if failsPrices { throw GitHubClientError.unexpectedStatus(503) }
        return Data("list".utf8)
    }

    func latestRelease() async throws -> ReleaseVersion {
        lock.withLock { log.append("release") }
        return release
    }
}

private final class ManualTime: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

private final class Installed: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Data] = []
    var values: [Data] { lock.withLock { list } }
    func append(_ data: Data) { lock.withLock { list.append(data) } }
}

/// Sleeps until woken or cancelled, and remembers for how long it was asked to.
private final class ManualClock: IngestionClock, @unchecked Sendable {
    private let lock = NSLock()
    private var durations: [Int] = []
    private var wakes = 0

    var slept: [Int] { lock.withLock { durations } }
    func wake() { lock.withLock { wakes += 1 } }

    func sleep(for duration: Duration) async throws {
        let target = lock.withLock {
            durations.append(Int(duration.components.seconds))
            return durations.count
        }
        while lock.withLock({ wakes < target }) { try await Task.sleep(for: .milliseconds(5)) }
    }
}
