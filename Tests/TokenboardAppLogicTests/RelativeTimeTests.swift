import Foundation
import XCTest
@testable import TokenboardAppLogic

final class RelativeTimeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_786_000_000)

    func testEnglishWordsRoundDownToTheLargestWholeUnit() {
        let expected: [(seconds: TimeInterval, short: String, full: String)] = [
            (0, "in 0s", "in 0 seconds"),
            (-1, "1s ago", "1 second ago"),
            (-59, "59s ago", "59 seconds ago"),
            (-90, "1m ago", "1 minute ago"),
            (-3_599, "59m ago", "59 minutes ago"),
            (-7_300, "2h ago", "2 hours ago"),
            (-200_000, "2d ago", "2 days ago"),
            (-1_300_000, "2w ago", "2 weeks ago"),
            (-5_400_000, "2mo ago", "2 months ago"),
            (-80_000_000, "2y ago", "2 years ago"),
            (30, "in 30s", "in 30 seconds"),
        ]
        for (seconds, short, full) in expected {
            let date = now.addingTimeInterval(seconds)
            XCTAssertEqual(RelativeTime.english(date, relativeTo: now, style: .abbreviated), short)
            XCTAssertEqual(RelativeTime.english(date, relativeTo: now, style: .full), full)
        }
    }

    #if canImport(Darwin)
    func testEnglishWordsAreTheOnesMacOSUses() {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.unitsStyle = .full
        for seconds in [0, -1, -59, -90, -3_599, -7_300, -200_000, -1_300_000, 30] as [TimeInterval] {
            let date = now.addingTimeInterval(seconds)
            XCTAssertEqual(
                RelativeTime.english(date, relativeTo: now, style: .full),
                formatter.localizedString(for: date, relativeTo: now)
            )
        }
    }
    #endif
}
