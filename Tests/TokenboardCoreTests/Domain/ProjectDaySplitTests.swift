import Foundation
import XCTest
@testable import TokenboardCore

final class ProjectDaySplitTests: XCTestCase {
    private let alpha = String(repeating: "a", count: 64)
    private let beta = String(repeating: "b", count: 64)
    private let day = DateInterval(start: date("2026-08-05T00:00:00Z"), end: date("2026-08-06T00:00:00Z"))

    func testActivityStepsFollowTheirQuarterHourAndBridgedStepsTheBlockMajority() {
        // 10:00–10:40: activity at 10:00, 10:05, 10:20, 10:35; 10:10, 10:15, 10:25, 10:30 are bridged.
        let block = focusBlock("2026-08-05T10:00:00Z", "2026-08-05T10:40:00Z",
                               slices: ["10:00", "10:05", "10:20", "10:35"])
        let usage = snapshot([
            bucket("2026-08-05T10:00:00Z", alpha, 900),
            bucket("2026-08-05T10:00:00Z", beta, 100),
            bucket("2026-08-05T10:15:00Z", beta, 50),
            bucket("2026-08-05T10:30:00Z", alpha, 10),
        ])

        let split = ProjectDaySplit.make(blocks: [block], usage: usage, day: day)

        // alpha: 10:00, 10:05, 10:35 plus the four bridged steps; beta: 10:20.
        XCTAssertEqual(split.projects.map(\.label), ["alpha", "beta"])
        XCTAssertEqual(split.projects.map(\.focusMinutes), [35, 5])
        XCTAssertEqual(split.projects.map(\.tokens), [910, 150])
        XCTAssertEqual(split.unattributedFocusMinutes, 0)
        XCTAssertEqual(split.blockProjectIDs, [alpha])
        XCTAssertEqual(split.projects.reduce(0) { $0 + $1.focusMinutes }, block.minuteCount)
    }

    func testProjectFocusIsWeightedByDensityAndAddsUpToTheGradedBlock() {
        let block = focusBlock(
            "2026-08-05T10:00:00Z", "2026-08-05T10:40:00Z",
            slices: ["10:00", "10:05", "10:20", "10:35"],
            density: [("10:00", "10:15", .dense), ("10:15", "10:40", .light)]
        )
        let usage = snapshot([
            bucket("2026-08-05T10:00:00Z", alpha, 900),
            bucket("2026-08-05T10:15:00Z", beta, 50),
            bucket("2026-08-05T10:30:00Z", alpha, 10),
        ])

        let split = ProjectDaySplit.make(blocks: [block], usage: usage, day: day)

        // alpha: three dense steps (15m) and four light ones (4 × 1.75m); beta: one light step (1.75m).
        XCTAssertEqual(split.projects.map(\.focusMinutes), [22, 2])
        XCTAssertEqual(split.projects.reduce(0) { $0 + $1.focusMinutes }, block.density.gradedMinutes())
    }

    func testRoundingHandsLeftoverMinutesToTheLargestRemainderSoRowsMatchTheGradedDay() {
        // Two steady steps, one per project: 3.25m each, 6.5m together, which the day rounds up to 7m.
        let block = focusBlock(
            "2026-08-05T10:10:00Z", "2026-08-05T10:20:00Z",
            slices: ["10:10", "10:15"],
            density: [("10:10", "10:20", .steady)]
        )
        let usage = snapshot([
            bucket("2026-08-05T10:00:00Z", alpha, 10),
            bucket("2026-08-05T10:15:00Z", beta, 10),
        ])

        let split = ProjectDaySplit.make(blocks: [block], usage: usage, day: day)

        XCTAssertEqual(split.projects.map(\.label), ["alpha", "beta"])
        XCTAssertEqual(split.projects.map(\.focusMinutes), [4, 3], "the tie goes to the smaller id")
        XCTAssertEqual(block.density.gradedMinutes(), 7)
    }

    func testStepsWithoutProjectTokensStayUnattributedSoTheSplitAddsUpToTheDay() {
        let attributed = focusBlock("2026-08-05T09:00:00Z", "2026-08-05T09:15:00Z", slices: ["09:00", "09:10"])
        let unknown = focusBlock("2026-08-05T13:00:00Z", "2026-08-05T13:20:00Z", slices: ["13:00", "13:15"])
        let usage = snapshot([bucket("2026-08-05T09:00:00Z", beta, 5)])

        let split = ProjectDaySplit.make(blocks: [attributed, unknown], usage: usage, day: day)

        XCTAssertEqual(split.projects.map(\.focusMinutes), [15])
        XCTAssertEqual(split.unattributedFocusMinutes, 20)
        XCTAssertEqual(split.blockProjectIDs, [beta, nil])
    }

    func testTiesResolveTheSameWayWhateverTheInputOrder() {
        let block = focusBlock("2026-08-05T10:00:00Z", "2026-08-05T10:20:00Z", slices: ["10:00", "10:15"])
        let buckets = [
            bucket("2026-08-05T10:00:00Z", beta, 40),
            bucket("2026-08-05T10:00:00Z", alpha, 40),
            bucket("2026-08-05T10:15:00Z", beta, 40),
        ]

        let forward = ProjectDaySplit.make(blocks: [block], usage: snapshot(buckets), day: day)
        let reversed = ProjectDaySplit.make(blocks: [block], usage: snapshot(buckets.reversed()), day: day)

        XCTAssertEqual(forward, reversed)
        // 10:00 is a token tie, won by the smaller id. Each project then has one vote with 40 tokens behind it, so
        // the majority also falls to the smaller id and takes the two bridged steps.
        XCTAssertEqual(forward.blockProjectIDs, [alpha])
        XCTAssertEqual(forward.projects.map(\.focusMinutes), [15, 5])
    }

    func testProjectsWithTokensButNoFocusAreListedAndOtherDaysAreIgnored() {
        let usage = snapshot([
            bucket("2026-08-05T23:45:00Z", alpha, 7),
            bucket("2026-08-06T00:00:00Z", alpha, 1_000),
        ])

        let split = ProjectDaySplit.make(blocks: [], usage: usage, day: day)

        XCTAssertEqual(split.projects, [.init(id: alpha, label: "alpha", focusMinutes: 0, tokens: 7)])
        XCTAssertEqual(split.unattributedFocusMinutes, 0)
    }

    func testAKathmanduDayIsCutAtItsQuarterHourMidnightRegardlessOfTheIngestZone() async throws {
        let fixture = try await ProjectDetailTests.Fixture()
        defer { fixture.cleanup() }
        // Kathmandu (UTC+5:45) starts 6 August at 18:15Z. Both projects share the UTC hour 18:00, which an hourly
        // key could only put on one of the two days.
        let file = try fixture.write("claude.jsonl", [
            ProjectDetailTests.claude(id: "a1", cwd: "/synthetic/work/alpha", at: "2026-08-05T18:05:00.000Z", input: 50, output: 5),
            ProjectDetailTests.claude(id: "a2", cwd: "/synthetic/work/alpha", at: "2026-08-05T18:10:00.000Z", input: 50, output: 5),
            ProjectDetailTests.claude(id: "b1", cwd: "/synthetic/work/beta", at: "2026-08-05T18:20:00.000Z", input: 10, output: 1),
            ProjectDetailTests.claude(id: "b2", cwd: "/synthetic/work/beta", at: "2026-08-05T18:25:00.000Z", input: 10, output: 1),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)
        let original = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Europe/Amsterdam")!
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        NSTimeZone.default = original

        let now = Self.date("2026-08-06T06:00:00Z")
        let kathmandu = calendar("Asia/Kathmandu")
        let fifth = try await split(fixture.ledger, dayOf: "2026-08-05T12:00:00Z", now: now, calendar: kathmandu)
        let sixth = try await split(fixture.ledger, dayOf: "2026-08-06T00:00:00Z", now: now, calendar: kathmandu)

        XCTAssertEqual(fifth.projects.map(\.label), ["alpha"])
        XCTAssertEqual(fifth.projects.map(\.focusMinutes), [10])
        XCTAssertEqual(fifth.projects.map(\.tokens), [110])
        XCTAssertEqual(sixth.projects.map(\.label), ["beta"])
        XCTAssertEqual(sixth.projects.map(\.focusMinutes), [10])
        XCTAssertEqual(sixth.projects.map(\.tokens), [22])

        // From Amsterdam the same work is one 25-minute block on the 5th. The projects tie on activity steps, alpha
        // has more tokens behind its steps, so it is the majority and takes the bridged 18:15 step.
        let amsterdam = try await split(fixture.ledger, dayOf: "2026-08-05T12:00:00Z", now: now,
                                        calendar: calendar("Europe/Amsterdam"))
        XCTAssertEqual(amsterdam.projects.map(\.label), ["alpha", "beta"])
        XCTAssertEqual(amsterdam.projects.map(\.focusMinutes), [15, 10])
        XCTAssertEqual(amsterdam.blockProjectIDs, [amsterdam.projects.first?.id])
    }

    // MARK: Helpers

    private func split(
        _ ledger: SQLiteLedger,
        dayOf instant: String,
        now: Date,
        calendar: Calendar
    ) async throws -> ProjectDaySplit {
        let week = try await UsageQueryService(ledger: ledger).history(range: .sevenDays, now: now, calendar: calendar)
        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: Self.date(instant)))
        let blocks = (week.workPatterns?.focusBlocks ?? []).filter { $0.start >= day.start && $0.end <= day.end }
        let usage = try await ledger.projectUsage(in: week.currentInterval, tokenScope: .all)
        return ProjectDaySplit.make(blocks: blocks, usage: usage, day: day)
    }

    private func focusBlock(
        _ start: String,
        _ end: String,
        slices: [String],
        density: [(String, String, WorkDensityTier)] = []
    ) -> WorkPatternFocusBlock {
        WorkPatternFocusBlock(
            start: Self.date(start),
            end: Self.date(end),
            providers: [.claudeCode],
            activitySliceStarts: slices.map { Self.date("2026-08-05T\($0):00Z") },
            densitySegments: density.map { segmentStart, segmentEnd, tier in
                WorkDensitySegment(
                    start: Self.date("2026-08-05T\(segmentStart):00Z"),
                    end: Self.date("2026-08-05T\(segmentEnd):00Z"),
                    tier: tier
                )
            }
        )
    }

    private func bucket(_ start: String, _ project: String, _ tokens: Int64) -> ProjectTokenBucket {
        ProjectTokenBucket(
            bucketStart: Int64(Self.date(start).timeIntervalSince1970),
            projectID: project,
            attributionTokens: tokens,
            scopedTokens: tokens
        )
    }

    private func snapshot(_ buckets: [ProjectTokenBucket]) -> ProjectUsageSnapshot {
        ProjectUsageSnapshot(
            interval: DateInterval(start: day.start, end: day.end.addingTimeInterval(86_400)),
            tokenScope: .all,
            buckets: buckets,
            labels: [alpha: "alpha", beta: "beta"]
        )
    }

    private func calendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private static func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}

private func date(_ value: String) -> Date {
    ISO8601DateFormatter().date(from: value)!
}
