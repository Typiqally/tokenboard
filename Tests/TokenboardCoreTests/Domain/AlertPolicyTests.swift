import Foundation
import XCTest
@testable import TokenboardCore

final class AlertPolicyTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        calendar.firstWeekday = 2
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, minute: Int = 0) -> Date {
        // December 2026: Monday the 7th starts a week.
        Self.calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    // MARK: Settings

    func testSettingsDefaultOnExceptSpendAndOlderStoredValuesKeepDefaults() throws {
        let settings = AlertSettings.default
        XCTAssertTrue(settings.isEnabled(.trackingStopped))
        XCTAssertTrue(settings.isEnabled(.unpricedModel))
        XCTAssertTrue(settings.isEnabled(.weeklyInsight))
        XCTAssertFalse(settings.isEnabled(.spendThreshold), "a threshold has to be chosen")
        XCTAssertTrue(settings.wantsNotifications)

        let decoded = try JSONDecoder().decode(AlertSettings.self, from: Data(#"{"weeklyInsights":false}"#.utf8))
        XCTAssertEqual(decoded, AlertSettings(weeklyInsights: false))

        var off = AlertSettings(trackingProblems: false, unpricedModels: false, weeklyInsights: false, newVersions: false)
        XCTAssertFalse(off.wantsNotifications)
        off.spendThreshold = SpendThreshold(amount: 0, currency: .usd)
        XCTAssertNil(off.validated().spendThreshold, "a zero threshold is off")
    }

    func testThresholdChoicesAreScaledPerCurrency() {
        XCTAssertEqual(SpendThreshold.choices(in: .usd).map(\.amount), [10, 25, 50, 100, 250, 500])
        XCTAssertEqual(SpendThreshold.choices(in: .jpy).first?.amount, 1_000)
        XCTAssertTrue(SpendThreshold.choices(in: .eur).allSatisfy { $0.currency == .eur })
    }

    // MARK: Tracking

    func testTrackingProblemsCountOnlyIssuesThatStopRecording() {
        let health = TokenboardHealth(
            sources: [
                .claudeCode: .warning(issue: .missingRoot, message: ""),
                .codex: .warning(issue: .applicationFailure, message: ""),
            ],
            database: .recoveryRequired(message: "broken"),
            lastSuccessfulScan: nil,
            skippedRecordCount: 0,
            unpricedTokens: 0
        )
        XCTAssertEqual(AlertPolicy.trackingProblems(health), [
            .provider(.claudeCode): .missingRoot,
            .database: .integrityFailure,
        ])
        let fine = health.replacing(sources: [.codex: .indexing(fileCount: 3)], database: .healthy)
        XCTAssertEqual(AlertPolicy.trackingProblems(fine), [:], "revoking access or indexing is not a problem")
        for perFile in [TokenboardHealthIssue.unknownFormats, .truncatedLog, .replacedLog, .oversizedRecord,
                        .unsafeSource, .missingStableIdentity] {
            let paused = fine.replacing(sources: [.codex: .warning(issue: perFile, message: "")])
            XCTAssertEqual(AlertPolicy.trackingProblems(paused), [:], "\(perFile): the other logs keep importing")
        }
    }

    func testTrackingFiresOnceOnTheChangeAndNotAgainOnRelaunch() throws {
        var memory = AlertMemory()
        let start = date(7, 10)
        let problem: [AlertTrackingSource: TokenboardHealthIssue] = [.provider(.codex): .staleBookmark]

        XCTAssertEqual(AlertPolicy.tracking(problem, now: start, memory: &memory), [
            .trackingStopped(.provider(.codex), .staleBookmark),
        ])
        XCTAssertEqual(AlertPolicy.tracking(problem, now: start.addingTimeInterval(60), memory: &memory), [])

        // A relaunch reads the stored memory: the same ongoing problem stays quiet, a day later too.
        let stored = try JSONDecoder().decode(AlertMemory.self, from: JSONEncoder().encode(memory))
        var relaunched = stored
        XCTAssertEqual(AlertPolicy.tracking(problem, now: start.addingTimeInterval(86_400), memory: &relaunched), [])

        // A different problem on the same source is news.
        XCTAssertEqual(
            AlertPolicy.tracking([.provider(.codex): .missingRoot], now: start.addingTimeInterval(120), memory: &memory),
            [.trackingStopped(.provider(.codex), .missingRoot)]
        )
    }

    func testTrackingFlappingWithinTheCooldownStaysQuietAndReturnsLaterFire() {
        var memory = AlertMemory()
        let start = date(7, 10)
        let problem: [AlertTrackingSource: TokenboardHealthIssue] = [.provider(.claudeCode): .importFailure]
        XCTAssertEqual(AlertPolicy.tracking(problem, now: start, memory: &memory).count, 1)

        XCTAssertEqual(AlertPolicy.tracking([:], now: start.addingTimeInterval(600), memory: &memory), [])
        XCTAssertEqual(AlertPolicy.tracking(problem, now: start.addingTimeInterval(1_200), memory: &memory), [],
                       "back within the cooldown")
        XCTAssertEqual(AlertPolicy.tracking([:], now: start.addingTimeInterval(1_800), memory: &memory), [])

        let later = start.addingTimeInterval(1_800 + AlertPolicy.trackingCooldown)
        XCTAssertEqual(AlertPolicy.tracking([:], now: later, memory: &memory), [])
        XCTAssertTrue(memory.tracking.isEmpty, "recovered sources are forgotten after the cooldown")
        XCTAssertEqual(AlertPolicy.tracking(problem, now: later, memory: &memory).count, 1)
    }

    func testOneHealthyBatchInALongOutageDoesNotReportItAgain() {
        var memory = AlertMemory()
        let start = date(7, 8)
        let problem: [AlertTrackingSource: TokenboardHealthIssue] = [.provider(.codex): .missingRoot]
        XCTAssertEqual(AlertPolicy.tracking(problem, now: start, memory: &memory).count, 1)
        let hoursLater = start.addingTimeInterval(AlertPolicy.trackingCooldown * 2)
        XCTAssertEqual(AlertPolicy.tracking(problem, now: hoursLater, memory: &memory), [])
        XCTAssertEqual(AlertPolicy.tracking([:], now: hoursLater.addingTimeInterval(60), memory: &memory), [])
        XCTAssertEqual(AlertPolicy.tracking(problem, now: hoursLater.addingTimeInterval(120), memory: &memory), [],
                       "the cooldown runs from the recovery, not from the first notification")
    }

    // MARK: Unpriced models

    func testUnpricedSeedsSilentlyThenReportsOnlyNewModelsTogether() {
        var memory = AlertMemory()
        let old = UnpricedModelKey(provider: .codex, modelID: "gpt-old")
        XCTAssertNil(AlertPolicy.unpriced([old], memory: &memory), "already listed under ⚙︎ → Pricing")
        XCTAssertNil(AlertPolicy.unpriced([old], memory: &memory))

        let new = UnpricedModelKey(provider: .claudeCode, modelID: "claude-new")
        let opaque = UnpricedModelKey(provider: .codex, modelID: nil)
        XCTAssertEqual(AlertPolicy.unpriced([old, new, opaque], memory: &memory), .unpricedModels([new, opaque]))
        XCTAssertNil(AlertPolicy.unpriced([new], memory: &memory), "never twice, even after it was priced and returned")
    }

    func testUnpricedMemoryIsBounded() {
        var memory = AlertMemory()
        _ = AlertPolicy.unpriced([], memory: &memory)
        let many = Set((0..<(AlertPolicy.knownUnpricedLimit + 20)).map {
            UnpricedModelKey(provider: .codex, modelID: "m\($0)")
        })
        _ = AlertPolicy.unpriced(many, memory: &memory)
        XCTAssertEqual(memory.knownUnpriced.count, AlertPolicy.knownUnpricedLimit)
    }

    // MARK: Weekly insight

    func testWeeklyInsightIsConsideredOncePerWeekAfterTheEarlyHours() throws {
        var memory = AlertMemory()
        XCTAssertNil(AlertPolicy.insightReportDay(now: date(7, 2), calendar: Self.calendar, memory: memory),
                     "not in the first hours of the week")
        let reportDay = try XCTUnwrap(AlertPolicy.insightReportDay(now: date(7, 9), calendar: Self.calendar, memory: memory))
        XCTAssertTrue(Self.calendar.isDate(reportDay, inSameDayAs: date(6, 12)), "the week that just finished")

        XCTAssertNil(AlertPolicy.recordInsight(nil, now: date(7, 9), calendar: Self.calendar, memory: &memory))
        XCTAssertNil(AlertPolicy.insightReportDay(now: date(9, 9), calendar: Self.calendar, memory: memory))
        XCTAssertNotNil(AlertPolicy.insightReportDay(now: date(14, 9), calendar: Self.calendar, memory: memory))

        var travelled = Self.calendar
        travelled.timeZone = TimeZone(identifier: "America/New_York")!
        XCTAssertNil(AlertPolicy.insightReportDay(now: date(7, 20), calendar: travelled, memory: memory),
                     "a zone change that moves the week's start does not send it twice")
    }

    func testWeeklyInsightCarriesOnlyANote() {
        var memory = AlertMemory()
        let insight = WorkInsight(stat: .deepStretches, current: 4, typical: 1, earlierWindowCount: 4, series: [1, 1, 1, 1, 4])
        let report = WorkInsightReport(
            window: DateInterval(start: date(1, 0), end: date(7, 0)),
            insights: [.deepStretches: insight],
            peak: nil,
            note: .unusual(insight)
        )
        XCTAssertEqual(AlertPolicy.recordInsight(report, now: date(7, 9), calendar: Self.calendar, memory: &memory),
                       .weeklyInsight(.unusual(insight)))
        XCTAssertEqual(memory.insightWeekStart, date(7, 0))
    }

    // MARK: Spend

    func testSpendFiresOncePerDayAndThresholdInTheThresholdsCurrency() {
        var memory = AlertMemory()
        let day = LocalDay(date: date(7, 15), calendar: Self.calendar)
        let euro = SpendThreshold(amount: 50, currency: .eur)
        let rates: [DisplayCurrency: Decimal] = [.usd: 1, .eur: Decimal(string: "0.9")!]

        XCTAssertNil(AlertPolicy.spend(day: day, knownUSD: 50, unpricedTokens: 0, rates: rates, threshold: euro, memory: &memory),
                     "$50 is €45")
        XCTAssertEqual(
            AlertPolicy.spend(day: day, knownUSD: 60, unpricedTokens: 10, rates: rates, threshold: euro, memory: &memory),
            .spendThreshold(euro, amount: 54, isPartial: true)
        )
        XCTAssertNil(AlertPolicy.spend(day: day, knownUSD: 90, unpricedTokens: 0, rates: rates, threshold: euro, memory: &memory))

        let higher = SpendThreshold(amount: 75, currency: .eur)
        XCTAssertNotNil(AlertPolicy.spend(day: day, knownUSD: 90, unpricedTokens: 0, rates: rates, threshold: higher, memory: &memory),
                        "a new threshold re-arms")

        let tomorrow = LocalDay(date: date(8, 15), calendar: Self.calendar)
        XCTAssertNotNil(AlertPolicy.spend(day: tomorrow, knownUSD: 90, unpricedTokens: 0, rates: rates, threshold: higher, memory: &memory))
    }

    func testSpendNeedsARateAndCanRecordSilently() {
        var memory = AlertMemory()
        let day = LocalDay(date: date(7, 15), calendar: Self.calendar)
        let yen = SpendThreshold(amount: 1_000, currency: .jpy)
        XCTAssertNil(AlertPolicy.spend(day: day, knownUSD: 500, unpricedTokens: 0, rates: [:], threshold: yen, memory: &memory),
                     "no rate, no guess")
        XCTAssertNil(memory.spendDay)

        let dollars = SpendThreshold(amount: 10, currency: .usd)
        XCTAssertNil(AlertPolicy.spend(
            day: day, knownUSD: 20, unpricedTokens: 0, rates: nil, threshold: dollars, announce: false, memory: &memory
        ), "just chosen while already past it")
        XCTAssertNil(AlertPolicy.spend(day: day, knownUSD: 30, unpricedTokens: 0, rates: nil, threshold: dollars, memory: &memory))
    }
}
