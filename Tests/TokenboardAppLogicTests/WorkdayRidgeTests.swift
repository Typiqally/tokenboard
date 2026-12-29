import XCTest
@testable import TokenboardAppLogic
import TokenboardCore

final class WorkdayRidgeTests: XCTestCase {
    private let width = 310.0

    func testEachLevelStandsHigherThanTheOneBelowAndPeakReachesTheTop() {
        let heights = WorkDensityTier.allCases.map { WorkdayRidge.height($0) }
        XCTAssertEqual(heights, heights.sorted())
        XCTAssertEqual(Set(heights).count, heights.count)
        XCTAssertEqual(heights.last, 1)
        XCTAssertGreaterThan(heights[0], 0)
    }

    func testARidgeStartsAndEndsOnTheLineAndFollowsThePaceBetween() {
        let ridge = WorkdayRidge(block: block(0.2, 0.8, [(0.5, .trickle), (1, .peak)]), width: width)
        XCTAssertEqual(ridge.start, 62, accuracy: 0.001)
        XCTAssertEqual(ridge.end, 248, accuracy: 0.001)
        XCTAssertEqual(ridge.points.first?.height, 0)
        XCTAssertEqual(ridge.points.last?.height, 0)
        XCTAssertEqual(height(ridge, at: 0.25), WorkdayRidge.height(.trickle), accuracy: 0.001)
        XCTAssertEqual(height(ridge, at: 0.75), 1, accuracy: 0.001)
        let middle = ridge.points.dropFirst(8).dropLast(8).map(\.height)
        XCTAssertLessThan(zip(middle, middle.dropFirst()).map { abs($0 - $1) }.max() ?? 1, 0.15, "no cliff between levels")
    }

    func testAFewMinutesStayVisibleAndInsideTheDay() {
        for (start, end) in [(0.0, 0.001), (0.5, 0.501), (0.999, 1.0)] {
            let ridge = WorkdayRidge(block: block(start, end, [(1, .trickle)]), width: width)
            XCTAssertEqual(ridge.end - ridge.start, WorkdayRidge.minimumWidth, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(ridge.start, 0)
            XCTAssertLessThanOrEqual(ridge.end, width + 0.001)
            XCTAssertGreaterThan(ridge.points.map(\.height).max() ?? 0, 0.15)
        }
    }

    func testABlockWithoutGradesClaimsNeitherASlowNorAFastPace() {
        let ridge = WorkdayRidge(block: block(0.2, 0.8, []), width: width)
        XCTAssertEqual(height(ridge, at: 0.5), WorkdayRidge.height(.steady), accuracy: 0.001)
    }

    private func height(_ ridge: WorkdayRidge, at fraction: Double) -> Double {
        ridge.points[Int(Double(ridge.points.count - 1) * fraction)].height
    }

    private func block(_ start: Double, _ end: Double, _ levels: [(end: Double, tier: WorkDensityTier)]) -> WorkdayTimelineBlock {
        var from = 0.0
        let density = levels.map { level in
            defer { from = level.end }
            return WorkdayDensityRun(startFraction: from, endFraction: level.end, tier: level.tier)
        }
        return WorkdayTimelineBlock(startFraction: start, endFraction: end, title: "", projectIndex: nil, density: density)
    }
}
