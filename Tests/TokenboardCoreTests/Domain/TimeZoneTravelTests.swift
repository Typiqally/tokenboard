import Foundation
import XCTest
@testable import TokenboardCore

/// Usage is recorded as instants and every day or hour is cut in the zone the viewer is in now, wherever the
/// usage was ingested. These tests never depend on the host's zone.
final class TimeZoneTravelTests: XCTestCase {
    func testUsageIngestedWestIsReCutIntoTheDayAndHourOfAZoneEast() async throws {
        let (ledger, directory) = try await makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 18:30 on 5 August in New York is 07:30 on 6 August in Tokyo.
        try await commit(ledger, [usage(at: "2026-08-05T22:30:00Z", quantity: 40)], ingestedIn: "America/New_York")

        let tokyo = calendar("Asia/Tokyo")
        let service = UsageQueryService(ledger: ledger)
        let now = instant("2026-08-06T03:00:00Z")
        let today = try await service.summary(period: .today, now: now, calendar: tokyo)
        XCTAssertEqual(today.tokenTotal, 40)

        let history = try await service.history(range: .today, now: now, calendar: tokyo)
        let hourly = history.points.filter { $0.tokenTotal > 0 }
        XCTAssertEqual(hourly.map { tokyo.component(.hour, from: $0.hourStart!) }, [7])
        XCTAssertEqual(hourly.map(\.localDay.value), ["2026-08-06"])
        XCTAssertEqual(hourly.map(\.localDay.timeZoneIdentifier), ["Asia/Tokyo"])
    }

    func testUsageIngestedEastIsReCutIntoTheDayOfAZoneWest() async throws {
        let (ledger, directory) = try await makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 07:30 on 6 August in Tokyo is 15:30 on 5 August in Los Angeles.
        try await commit(ledger, [usage(at: "2026-08-05T22:30:00Z", quantity: 40)], ingestedIn: "Asia/Tokyo")

        let losAngeles = calendar("America/Los_Angeles")
        let service = UsageQueryService(ledger: ledger)
        let week = try await service.history(range: .sevenDays, now: instant("2026-08-06T01:00:00Z"), calendar: losAngeles)
        XCTAssertEqual(week.points.filter { $0.tokenTotal > 0 }.map(\.localDay.value), ["2026-08-05"])
        let rows = try await ledger.usageRows(in: nil, calendar: losAngeles)
        XCTAssertEqual(rows.map(\.localDay), [LocalDay(date: instant("2026-08-05T22:30:00Z"), calendar: losAngeles)])
    }

    func testOffGridZonesPlaceUsageInTheirOwnLocalHour() async throws {
        let (ledger, directory) = try await makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let moment = instant("2026-08-05T10:10:00Z")
        try await commit(ledger, [usage(at: "2026-08-05T10:10:00Z", quantity: 25)], ingestedIn: "UTC")

        let service = UsageQueryService(ledger: ledger)
        for zone in ["Asia/Kolkata", "Asia/Kathmandu", "Pacific/Chatham", "Australia/Eucla", "Pacific/Marquesas"] {
            let local = calendar(zone)
            let history = try await service.history(range: .today, now: moment, calendar: local)
            let used = history.points.filter { $0.tokenTotal > 0 }
            XCTAssertEqual(used.count, 1, zone)
            XCTAssertEqual(used.first?.hourStart, local.dateInterval(of: .hour, for: moment)?.start, zone)
            XCTAssertEqual(history.breakdown.tokenTotal, 25, zone)
        }
    }

    func testEveryKnownZoneKeepsChartsAndTotalsEqualToTheUsageInsideItsOwnDays() async throws {
        let (ledger, directory) = try await makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Irregular instants over the days before each "now", so every zone sees usage cross its midnight, and
        // the windows hold the northern spring-forward, the southern fall-back (Sydney, Lord Howe, Santiago),
        // the European fall-back and the North American fall-back.
        let windows = [
            (start: "2026-03-27T00:07:00Z", now: "2026-03-29T13:00:00Z"),
            (start: "2026-04-02T00:07:00Z", now: "2026-04-05T09:00:00Z"),
            (start: "2026-10-22T00:07:00Z", now: "2026-10-25T13:00:00Z"),
            (start: "2026-10-29T00:07:00Z", now: "2026-11-01T13:00:00Z")
        ]
        var usages: [NormalizedUsage] = []
        for (window, bounds) in windows.enumerated() {
            let start = instant(bounds.start)
            for index in 0..<40 {
                usages.append(try usage(
                    at: start.addingTimeInterval(TimeInterval(index) * (2 * 3_600 + 23 * 60)),
                    quantity: Int64(index + 1),
                    session: "window-\(window)"
                ))
            }
        }
        try await commit(ledger, usages, ingestedIn: "Europe/Amsterdam")
        let service = UsageQueryService(ledger: ledger)

        for now in windows.map({ instant($0.now) }) {
        // Zones whose offsets and transitions agree across the queried fortnight give identical answers, so one
        // per behaviour keeps the run fast while still covering every distinct rule in the database.
        for identifier in Self.distinctlyBehavingZones(around: now) {
            let local = calendar(identifier)
            let snapshots = try await service.history(ranges: [.today, .sevenDays], now: now, calendar: local)
            let today = try XCTUnwrap(snapshots[.today], identifier)
            let week = try XCTUnwrap(snapshots[.sevenDays], identifier)
            let todayInterval = try XCTUnwrap(local.dateInterval(of: .day, for: now))

            let expectedToday = usages
                .filter { todayInterval.contains($0.timestamp) && $0.timestamp < todayInterval.end }
                .reduce(Int64(0)) { $0 + $1.tokenTotal }
            let expectedWeek = usages
                .filter { $0.timestamp >= week.currentInterval.start && $0.timestamp < week.currentInterval.end }
                .reduce(Int64(0)) { $0 + $1.tokenTotal }

            XCTAssertEqual(today.breakdown.tokenTotal, expectedToday, identifier)
            XCTAssertEqual(today.points.reduce(0) { $0 + $1.tokenTotal }, expectedToday, identifier)
            XCTAssertEqual(week.breakdown.tokenTotal, expectedWeek, identifier)
            XCTAssertEqual(week.points.reduce(0) { $0 + $1.tokenTotal }, expectedWeek, identifier)
            let summary = try await service.summary(period: .today, now: now, calendar: local)
            XCTAssertEqual(summary.tokenTotal, expectedToday, identifier)
        }
        }
    }

    func testDaylightSavingDaysAndSkippedMidnightsKeepEveryHour() async throws {
        // Lord Howe shifts by 30 minutes, so one of its periods is a half hour; its counts are not fixed here.
        let cases: [(zone: String, day: String, hours: Int?)] = [
            ("Europe/Amsterdam", "2026-03-29T10:00:00Z", 23),
            ("Europe/Amsterdam", "2026-10-25T10:00:00Z", 25),
            ("America/Santiago", "2026-09-06T15:00:00Z", 23),
            ("America/Santiago", "2026-04-04T15:00:00Z", 25),
            ("Australia/Sydney", "2026-04-05T03:00:00Z", 25),
            ("Australia/Lord_Howe", "2026-04-05T03:00:00Z", nil),
            ("Australia/Lord_Howe", "2026-10-04T03:00:00Z", nil),
            ("America/Havana", "2026-03-08T15:00:00Z", 23)
        ]
        for testCase in cases {
            let label = "\(testCase.zone) \(testCase.day)"
            let (ledger, directory) = try await makeLedger()
            defer { try? FileManager.default.removeItem(at: directory) }
            let local = calendar(testCase.zone)
            let day = try XCTUnwrap(local.dateInterval(of: .day, for: instant(testCase.day)))
            // One token at the first and two at the last minute of the local day.
            try await commit(ledger, [
                try usage(at: day.start, quantity: 1, session: "start"),
                try usage(at: day.end.addingTimeInterval(-60), quantity: 2, session: "end")
            ], ingestedIn: "UTC")

            let history = try await UsageQueryService(ledger: ledger)
                .history(range: .today, now: instant(testCase.day), calendar: local)
            if let hours = testCase.hours {
                XCTAssertEqual(history.points.count, hours, label)
            }
            let starts = history.points.compactMap(\.hourStart)
            XCTAssertEqual(starts.first, day.start, label)
            XCTAssertEqual(starts, starts.sorted(), label)
            XCTAssertEqual(Set(starts).count, starts.count, label)
            XCTAssertEqual(history.breakdown.tokenTotal, 3, label)
            XCTAssertEqual(history.points.reduce(0) { $0 + $1.tokenTotal }, 3, label)
            XCTAssertEqual(history.points.first?.tokenTotal, 1, label)
            XCTAssertEqual(history.points.last?.tokenTotal, 2, label)
        }
    }

    func testDateLineZonesSeeTheSameInstantOnDifferentDays() async throws {
        let (ledger, directory) = try await makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await commit(ledger, [usage(at: "2026-08-05T11:30:00Z", quantity: 9)], ingestedIn: "Europe/Amsterdam")
        let kiritimati = try await ledger.usageRows(in: nil, calendar: calendar("Pacific/Kiritimati"))
        let pagoPago = try await ledger.usageRows(in: nil, calendar: calendar("Pacific/Pago_Pago"))
        XCTAssertEqual(kiritimati.map(\.localDay.value), ["2026-08-06"])
        XCTAssertEqual(pagoPago.map(\.localDay.value), ["2026-08-05"])
    }

    func testAgentActivityFollowsTheViewingZone() async throws {
        let (ledger, directory) = try await makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let moment = instant("2026-08-05T23:30:00Z")
        try await ledger.commit(
            [try usage(at: moment, quantity: 10)],
            agentActivity: [AgentActivityObservation(
                provider: .codex, observedModelID: "gpt-test", timestamp: moment,
                delta: AgentActivityDelta(tasks: 2, toolCalls: 5)
            )],
            skipped: [],
            checkpoint: checkpoint()
        )
        let tokyoRows = try await ledger.agentActivityRows(in: nil, calendar: calendar("Asia/Tokyo"))
        XCTAssertEqual(Set(tokyoRows.map(\.localDay.value)), ["2026-08-06"])
        XCTAssertEqual(tokyoRows.first { $0.counter == .tasks }?.quantity, 2)
        let tokyoDay = try XCTUnwrap(calendar("Asia/Tokyo").dateInterval(of: .day, for: moment))
        let rangeRows = try await ledger.agentActivityRows(in: tokyoDay, calendar: calendar("Asia/Tokyo"))
        XCTAssertEqual(rangeRows.first { $0.counter == .toolCalls }?.quantity, 5)
    }

    func testWorkPatternsCountFocusInTheViewingZone() async throws {
        let (ledger, directory) = try await makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 23:10 and 23:20 UTC: late evening in London, early morning in Kolkata.
        try await commit(
            ledger,
            [try usage(at: "2026-08-05T23:10:00Z", quantity: 3, session: "a"),
             try usage(at: "2026-08-05T23:20:00Z", quantity: 4, session: "b")],
            ingestedIn: "Europe/London"
        )
        let kolkata = calendar("Asia/Kolkata")
        let history = try await UsageQueryService(ledger: ledger).history(
            range: .today, now: instant("2026-08-06T06:00:00Z"), calendar: kolkata
        )
        let patterns = try XCTUnwrap(history.workPatterns)
        XCTAssertEqual(patterns.totalFocusMinutes, 15)
        XCTAssertEqual(patterns.volumePeakHour?.hour, 4)
        XCTAssertEqual(patterns.days.map(\.localDay.value), ["2026-08-06"])
    }

    // MARK: - Helpers

    private static func distinctlyBehavingZones(around now: Date) -> [String] {
        var seen: Set<[Int]> = []
        var result: [String] = []
        let from = now.addingTimeInterval(-15 * 86_400)
        for identifier in TimeZone.knownTimeZoneIdentifiers.sorted() {
            guard let zone = TimeZone(identifier: identifier) else { continue }
            var signature = stride(from: 0, through: 16 * 86_400, by: 900).map {
                zone.secondsFromGMT(for: from.addingTimeInterval(TimeInterval($0)))
            }
            signature.append(Int(zone.nextDaylightSavingTimeTransition(after: from)?.timeIntervalSince1970 ?? 0))
            if seen.insert(signature).inserted { result.append(identifier) }
        }
        return result
    }

    private func makeLedger() async throws -> (SQLiteLedger, URL) {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups")
        )
        try await ledger.migrate()
        return (ledger, directory)
    }

    /// Writing takes no zone at all; the process zone is switched anyway to prove nothing reads it.
    private func commit(_ ledger: SQLiteLedger, _ usage: [NormalizedUsage], ingestedIn zone: String) async throws {
        let original = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: zone)!
        defer { NSTimeZone.default = original }
        try await ledger.commit(usage, skipped: [], checkpoint: checkpoint())
    }

    private func calendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 2
        return calendar
    }

    private func instant(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func usage(at value: String, quantity: Int64, session: String = "session") throws -> NormalizedUsage {
        try usage(at: instant(value), quantity: quantity, session: session)
    }

    private func usage(at timestamp: Date, quantity: Int64, session: String = "session") throws -> NormalizedUsage {
        try NormalizedUsage(
            provider: .codex,
            observedModelID: "gpt-test",
            timestamp: timestamp,
            metrics: [.inputUncached: quantity],
            stableSourceID: session,
            stableUsageID: "\(session)-\(timestamp.timeIntervalSince1970)"
        )
    }

    private func checkpoint() -> SourceCheckpoint {
        SourceCheckpoint(
            fingerprint: String(repeating: "a", count: 64),
            provider: .codex,
            parserVersion: 1,
            byteOffset: 120,
            fileSize: 120,
            modificationTime: nil,
            lastUsageIdentityHash: nil,
            lastCommittedLineHash: String(repeating: "d", count: 64),
            cumulativeMetrics: [:],
            adapterState: [:]
        )
    }
}
