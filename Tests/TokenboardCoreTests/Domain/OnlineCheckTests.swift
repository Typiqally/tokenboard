import Foundation
import XCTest
@testable import TokenboardCore

final class OnlineCheckTests: XCTestCase {
    func testVersionsCompareByNumberAndRefuseAnythingElse() throws {
        let version = try XCTUnwrap(ReleaseVersion("v0.11.0"))
        XCTAssertEqual(version, ReleaseVersion("0.11.0"))
        XCTAssertEqual(version.description, "0.11.0")
        XCTAssertGreaterThan(version, try XCTUnwrap(ReleaseVersion("0.9.12")))
        XCTAssertLessThan(version, try XCTUnwrap(ReleaseVersion("1.0.0")))
        for text in ["", "v", "0.11", "0.11.0.1", "0.11.0-beta", "vv0.11.0", "0.11.x", "0..1", "-1.0.0", "+1.0.0",
                     "0.11.0/../..", "٠.١.٢", "1234567.0.0", " 0.11.0"] {
            XCTAssertNil(ReleaseVersion(text), text)
        }
    }

    func testChecksRunOnceADayAndBackOffAfterFailures() {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        var record = OnlineCheckRecord()
        XCTAssertEqual(record.nextDue(now: now), now, "never checked")

        record.lastAttempt = now
        XCTAssertEqual(record.nextDue(now: now), now.addingTimeInterval(24 * 3600))
        for (failures, hours) in [(1, 1), (2, 2), (3, 4), (4, 8), (5, 16), (6, 24), (5_000, 24)] {
            record.failures = failures
            XCTAssertEqual(record.nextDue(now: now), now.addingTimeInterval(Double(hours) * 3600), "\(failures) failures")
        }
    }

    func testAClockSetBackDoesNotStopTheChecks() {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        var record = OnlineCheckRecord()
        record.lastAttempt = now.addingTimeInterval(400 * 24 * 3600)
        XCTAssertEqual(record.nextDue(now: now), now)
    }

    func testEachNewVersionIsReportedOnce() throws {
        var memory = AlertMemory()
        let eleven = try XCTUnwrap(ReleaseVersion("0.11.0"))
        let twelve = try XCTUnwrap(ReleaseVersion("0.12.0"))
        XCTAssertEqual(AlertPolicy.newVersion(eleven, memory: &memory), .newVersion(eleven))
        XCTAssertNil(AlertPolicy.newVersion(eleven, memory: &memory))
        XCTAssertEqual(AlertPolicy.newVersion(twelve, memory: &memory), .newVersion(twelve))
        XCTAssertNil(AlertPolicy.newVersion(twelve, memory: &memory))
        XCTAssertNotNil(AlertPolicy.newVersion(eleven, memory: &memory), "a withdrawn mistake does not silence the next one")
    }

    func testStoredChoicesFromBeforeKeepWorking() throws {
        let settings = try JSONDecoder().decode(AlertSettings.self, from: Data(#"{"weeklyInsights":false}"#.utf8))
        XCTAssertTrue(settings.newVersions)
        let memory = try JSONDecoder().decode(
            AlertMemory.self, from: Data(#"{"tracking":{},"knownUnpriced":["a"],"unpricedSeeded":true}"#.utf8)
        )
        XCTAssertNil(memory.announcedVersion)
        XCTAssertEqual(memory.knownUnpriced, ["a"])
    }
}
