import AppKit
import Foundation
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
import TokenboardAppLogicTestSupport
import TokenboardCore

/// Alerts in the app: delivery through the shared hub, copy, the ⚙︎ → Notifications submenu and stored choices.
@MainActor
final class AlertAppTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    /// Prepared like the app at launch, so macOS permission is known.
    private func makeController(
        notifier: FakeNotifier? = FakeNotifier()
    ) async -> (AlertController, AppPreferences, NotificationHub) {
        let suite = "AlertAppTests.\(UUID().uuidString)"
        suites.append(suite)
        let preferences = AppPreferences(defaults: UserDefaults(suiteName: suite)!)
        let hub = NotificationHub(makeNotifier: { notifier })
        let controller = AlertController(preferences: preferences, notifications: hub)
        await hub.prepare(requestingPermission: true)
        return (controller, preferences, hub)
    }

    private func observation(
        now: Date = Date(timeIntervalSince1970: 1_797_000_000),
        isReady: Bool = true,
        codex: SourceHealth = .healthy(fileCount: 1, lastUpdated: Date(timeIntervalSince1970: 0)),
        unpriced: [UnpricedUsageGroup]? = [],
        knownUSD: Decimal? = nil
    ) -> AlertObservation {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return AlertObservation(
            now: now,
            calendar: calendar,
            isReady: isReady,
            health: TokenboardHealth(
                sources: [.codex: codex],
                database: .healthy,
                lastSuccessfulScan: nil,
                skippedRecordCount: 0,
                unpricedTokens: 0
            ),
            unpriced: unpriced,
            today: knownUSD.map {
                AlertObservation.TodaySpend(
                    day: LocalDay(date: now, calendar: calendar),
                    knownUSD: $0,
                    unpricedTokens: 0,
                    rates: nil
                )
            },
            insightHistory: nil,
            gitLines: .off
        )
    }

    private func delivered(_ notifier: FakeNotifier, count: Int) async -> [NotificationContent] {
        for _ in 0..<100 where notifier.delivered.count < count { await Task.yield() }
        return notifier.delivered
    }

    private func unpriced(_ model: String) -> UnpricedUsageGroup {
        UnpricedUsageGroup(
            provider: .claudeCode,
            observedModelID: model,
            canonicalModelID: nil,
            reason: .missingRate,
            tokenCount: 10,
            firstObservedDay: "2026-12-06",
            lastObservedDay: "2026-12-06"
        )
    }

    // MARK: Delivery

    func testTrackingProblemIsDeliveredOnceAndRememberedAcrossLaunches() async throws {
        let notifier = FakeNotifier()
        let (controller, preferences, hub) = await makeController(notifier: notifier)
        controller.observe(observation(codex: .warning(issue: .missingRoot, message: "")))
        controller.observe(observation(codex: .warning(issue: .missingRoot, message: "")))
        let sent = await delivered(notifier, count: 1)
        XCTAssertEqual(sent.map(\.kind), [.alert(.trackingStopped)])
        XCTAssertEqual(sent.first?.title, "Codex usage is no longer tracked")
        XCTAssertEqual(
            sent.first?.body,
            "The selected source folder is unavailable. Choose the folder again in ⚙︎ → Log Folders."
        )

        let relaunched = AlertController(preferences: preferences, notifications: hub)
        relaunched.observe(observation(codex: .warning(issue: .missingRoot, message: "")))
        await Task.yield()
        XCTAssertEqual(notifier.delivered.count, 1, "the same problem is not reported again on launch")
    }

    func testNothingIsJudgedBeforeSourcesAreReadyOrWithoutTheAppBundle() async {
        let notifier = FakeNotifier()
        let (controller, preferences, _) = await makeController(notifier: notifier)
        controller.observe(observation(isReady: false, codex: .warning(issue: .missingRoot, message: "")))
        await Task.yield()
        XCTAssertEqual(notifier.delivered, [])

        let (bare, barePreferences, _) = await makeController(notifier: nil)
        bare.observe(observation(codex: .warning(issue: .missingRoot, message: ""), unpriced: [unpriced("x")]))
        XCTAssertEqual(barePreferences.alertMemory, AlertMemory(), "a bare binary remembers nothing it could not send")
        XCTAssertNotEqual(preferences.alertMemory, AlertMemory(), "unpriced models were seeded")
    }

    func testATurnedOffKindIsObservedSilentlySoTurningItOnDoesNotReplayIt() async {
        let notifier = FakeNotifier()
        let (controller, _, _) = await makeController(notifier: notifier)
        await controller.apply(.toggle(.unpricedModel))
        XCTAssertFalse(controller.settings.unpricedModels)
        controller.observe(observation(unpriced: []))
        controller.observe(observation(unpriced: [unpriced("claude-new")]))
        await controller.apply(.toggle(.unpricedModel))
        controller.observe(observation(unpriced: [unpriced("claude-new")]))
        await Task.yield()
        XCTAssertEqual(notifier.delivered, [])

        controller.observe(observation(unpriced: [unpriced("claude-new"), unpriced("claude-newer")]))
        let sent = await delivered(notifier, count: 1)
        XCTAssertEqual(sent.map(\.title), ["New model without a price"])
        XCTAssertEqual(sent.first?.body, "Claude Code claude-newer has no price yet, so API-equivalent estimates leave it out.")
    }

    func testChoosingAThresholdAlreadyPassedRecordsItAndDeniedPermissionKeepsItOff() async {
        let notifier = FakeNotifier()
        let (controller, _, hub) = await makeController(notifier: notifier)
        controller.observe(observation(knownUSD: 40))
        let threshold = SpendThreshold(amount: 25, currency: .usd)
        await controller.apply(.spendThreshold(threshold))
        XCTAssertEqual(controller.settings.spendThreshold, threshold)
        controller.observe(observation(knownUSD: 45))
        await Task.yield()
        XCTAssertEqual(notifier.delivered, [], "the user is looking at the menu; no notification for it")

        notifier.grants = false
        await controller.apply(.spendThreshold(SpendThreshold(amount: 50, currency: .usd)))
        XCTAssertEqual(controller.settings.spendThreshold, threshold, "macOS refused, so the choice is not taken")
        XCTAssertTrue(hub.denied)
    }

    func testSpendIsDeliveredWhenTodayPassesTheThreshold() async {
        let notifier = FakeNotifier()
        let (controller, _, _) = await makeController(notifier: notifier)
        await controller.apply(.spendThreshold(SpendThreshold(amount: 25, currency: .usd)))
        controller.observe(observation(knownUSD: 10))
        controller.observe(observation(knownUSD: 26.5))
        let sent = await delivered(notifier, count: 1)
        XCTAssertEqual(sent.map(\.title), ["API equivalent passed $25 today"])
        XCTAssertEqual(sent.first?.body, "Today's usage is ≈ $26.50 at API prices. An estimate, not a bill.")
    }

    // MARK: Hub

    func testNothingIsJudgedUntilMacOSAllowsDelivery() async {
        let notifier = FakeNotifier()
        notifier.currentPermission = .notDetermined
        let suite = "AlertAppTests.\(UUID().uuidString)"
        suites.append(suite)
        let preferences = AppPreferences(defaults: UserDefaults(suiteName: suite)!)
        let hub = NotificationHub(makeNotifier: { notifier })
        let controller = AlertController(preferences: preferences, notifications: hub)
        let failing = observation(codex: .warning(issue: .staleBookmark, message: ""))

        controller.observe(failing)
        XCTAssertEqual(preferences.alertMemory, AlertMemory(), "the permission prompt is still open")

        notifier.grants = false
        await hub.prepare(requestingPermission: true)
        controller.observe(failing)
        XCTAssertEqual(preferences.alertMemory, AlertMemory(), "denied: nothing is marked reported")

        notifier.currentPermission = .allowed
        let changed = await hub.refreshPermission()
        XCTAssertTrue(changed, "allowed in System Settings while running, picked up without a relaunch")
        XCTAssertFalse(hub.denied)
        controller.observe(failing)
        let sent = await delivered(notifier, count: 1)
        XCTAssertEqual(sent.map(\.title), ["Codex usage is no longer tracked"], "allowed later: still reported")

        notifier.accepts = false
        _ = await hub.deliver(AlertPresentation.content(.unpricedModels([])))
        notifier.currentPermission = .denied
        _ = await hub.deliver(AlertPresentation.content(.unpricedModels([])))
        XCTAssertFalse(hub.canDeliver, "a refused delivery re-reads permission")
    }

    func testKindsRoundTripAndAlertActionsRouteToTheirSender() async {
        for kind in NotificationKind.allCases {
            XCTAssertEqual(NotificationKind(rawValue: kind.rawValue), kind)
        }
        XCTAssertNil(NotificationKind(rawValue: "alert.unknown"))
        XCTAssertEqual(NotificationKind.alert(.unpricedModel).actionTitle, "Copy Pricing Prompt")
        XCTAssertNil(NotificationKind.alert(.trackingStopped).actionTitle)

        let (controller, _, hub) = await makeController()
        var copied = 0
        var opened = 0
        controller.onCopyPricingPrompt = { copied += 1 }
        hub.onOpen = { opened += 1 }
        await hub.route(.action(.alert(.unpricedModel)))
        await hub.route(.action(.alert(.spendThreshold)))
        XCTAssertEqual(copied, 1)
        XCTAssertEqual(opened, 1)
    }

    // MARK: Copy

    func testCopyStaysAnEstimateAndListsModelsCompactly() {
        let partial = AlertPresentation.text(.spendThreshold(
            SpendThreshold(amount: 5_000, currency: .jpy), amount: 5_400, isPartial: true
        ))
        XCTAssertEqual(partial.title, "API equivalent passed ¥5,000 today")
        XCTAssertEqual(
            partial.body,
            "Today's usage is at least ≈ ¥5,400 at API prices. An estimate, not a bill; some usage has no price."
        )
        let models = AlertPresentation.text(.unpricedModels([
            UnpricedModelKey(provider: .claudeCode, modelID: "a"),
            UnpricedModelKey(provider: .codex, modelID: nil),
            UnpricedModelKey(provider: .codex, modelID: "b"),
            UnpricedModelKey(provider: .codex, modelID: "c"),
        ]))
        XCTAssertEqual(models.title, "4 new models without a price")
        XCTAssertTrue(models.body.hasPrefix("Claude Code a, Codex unidentified model and 2 more have no price yet"))
        XCTAssertEqual(AlertPresentation.text(.trackingStopped(.database, .integrityFailure)).title,
                       "Tokenboard needs database recovery")
    }

    // MARK: Menu

    func testNotificationsSubmenuListsEveryKindAndSendsCommands() throws {
        var commands: [SettingsMenuCommand] = []
        let builder = SettingsMenuBuilder { commands.append($0) }
        var alerts = AlertSettings.default
        alerts.weeklyInsights = false
        alerts.spendThreshold = SpendThreshold(amount: 50, currency: .usd)
        let item = builder.makeItem(SettingsMenu.notifications(NotificationsMenuState(
            workloadReminders: true,
            alerts: alerts,
            available: true,
            denied: false,
            currency: .eur
        ), wording: .macOS))
        let menu = try XCTUnwrap(item.submenu)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), [
            "Break & Workload Reminders", "Tracking Problems", "New Unpriced Models", "Weekly Insight",
            "New Versions", "API Equivalent Above",
        ])
        XCTAssertEqual(menu.item(withTitle: "Break & Workload Reminders")?.state, .on)
        XCTAssertEqual(menu.item(withTitle: "Weekly Insight")?.state, .off)
        let thresholds = try XCTUnwrap(menu.item(withTitle: "API Equivalent Above")?.submenu)
        XCTAssertEqual(thresholds.items.map(\.title), ["Off", "€10", "€25", "€50", "€100", "€250", "€500", "$50"],
                       "presets in the shown currency; a dollar choice stays visible")
        XCTAssertEqual(thresholds.items.filter { $0.state == .on }.map(\.title), ["$50"])

        let euros = try XCTUnwrap(thresholds.item(withTitle: "€25"))
        _ = (euros.target as? NSObject)?.perform(euros.action, with: euros)
        let weekly = try XCTUnwrap(menu.item(withTitle: "Weekly Insight"))
        _ = (weekly.target as? NSObject)?.perform(weekly.action, with: weekly)
        XCTAssertEqual(commands, [
            .alerts(.spendThreshold(SpendThreshold(amount: 25, currency: .eur))),
            .alerts(.toggle(.weeklyInsight)),
        ])
        withExtendedLifetime(builder) {}
    }

    func testSettingsAreStoredVersionedAndFallBackWhenUnreadable() async {
        let (_, preferences, _) = await makeController()
        XCTAssertEqual(preferences.alertSettings, .default)
        preferences.alertSettings = AlertSettings(trackingProblems: false)
        XCTAssertFalse(preferences.alertSettings.trackingProblems)
        preferences.defaults.set(Data("nope".utf8), forKey: "alerts.settings.v1")
        XCTAssertEqual(preferences.alertSettings, .default)
    }
}
