import Foundation
import TokenboardCore
import XCTest

@testable import TokenboardAppLogic

final class CurlChecksTests: XCTestCase {
    /// Any file that can be run; the runner never does.
    private let program = Bundle(for: CurlChecksTests.self).executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])

    func testTheChecksAskFixedAddressesAndRefuseEverythingButAPlainAnswer() async throws {
        let runner = FakeRunner()
        let checks = try XCTUnwrap(CurlChecks(
            curl: program, runner: runner,
            environment: ["USERPROFILE": "C:/Users/someone", "HTTPS_PROXY": "http://proxy", "SystemRoot": "C:/Windows"]
        ))
        runner.outcome = .exited(status: 0, output: Data(#"{"tag_name":"v0.11.0"}200"#.utf8))
        let release = try await checks.latestRelease()
        XCTAssertEqual(release, ReleaseVersion("0.11.0"))
        let request = try XCTUnwrap(runner.requests.last)
        XCTAssertEqual(request.arguments.first, "--disable", "the user's own curl settings stay out of it")
        XCTAssertEqual(request.arguments.suffix(2), ["--url", PublishedRelease.url.absoluteString])
        XCTAssertFalse(request.arguments.contains("--location"))
        XCTAssertEqual(request.environment, ["HTTPS_PROXY": "http://proxy", "SystemRoot": "C:/Windows"])

        runner.outcome = .exited(status: 0, output: Data("prices200".utf8))
        let prices = try await checks.pricingCatalog()
        XCTAssertEqual(prices, Data("prices".utf8))
        XCTAssertEqual(runner.requests.last?.arguments.last, PublishedPricingCatalog.url.absoluteString)

        for (outcome, error) in [
            (ProcessOutcome.exited(status: 0, output: Data("moved301".utf8)), CurlCheckError.unexpectedStatus(301)),
            (.exited(status: 6, output: Data("000".utf8)), .unexpectedStatus(0)),
            (.exited(status: 63, output: Data("200".utf8)), .tooLarge),
            (.outputLimitExceeded, .tooLarge),
            (.timedOut, .unexpectedStatus(nil)),
            (.exited(status: 0, output: Data("not json200".utf8)), .unreadableRelease),
        ] {
            runner.outcome = outcome
            do {
                _ = try await checks.latestRelease()
                XCTFail("expected \(error)")
            } catch let thrown {
                XCTAssertEqual(thrown as? CurlCheckError, error)
            }
        }
    }

    func testTheChecksAreUnavailableWithoutCurl() {
        XCTAssertNil(CurlChecks(curl: FileManager.default.temporaryDirectory.appending(path: "no-curl-\(UUID().uuidString)")))
    }
}

private final class FakeRunner: ProcessRunning, @unchecked Sendable {
    var outcome = ProcessOutcome.launchFailed
    private(set) var requests: [ProcessRequest] = []

    func run(_ request: ProcessRequest) async -> ProcessOutcome {
        requests.append(request)
        return outcome
    }
}
