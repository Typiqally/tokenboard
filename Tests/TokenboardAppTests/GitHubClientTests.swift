import Foundation
import XCTest
@testable import TokenboardApp
import TokenboardAppLogic
import TokenboardCore

/// The one piece of code that uses the internet, against a stand-in for the network.
final class GitHubClientTests: XCTestCase {
    private let client = GitHubClient(protocolClasses: [StubNetwork.self])

    override func setUp() {
        super.setUp()
        StubNetwork.reset()
    }

    func testRequestsGoToTheTwoFixedAddressesAndCarryNothingAboutTheUser() async throws {
        StubNetwork.respond = { url in
            url == PublishedRelease.url ? .init(body: Data(#"{"tag_name":"v0.11.0"}"#.utf8)) : .init(body: Data("list".utf8))
        }
        let list = try await client.pricingCatalog()
        let version = try await client.latestRelease()

        XCTAssertEqual(list, Data("list".utf8))
        XCTAssertEqual(version, ReleaseVersion("0.11.0"))
        let requests = StubNetwork.requests
        XCTAssertEqual(requests.map { $0.url?.absoluteString }, [
            "https://raw.githubusercontent.com/Typiqally/tokenboard/main/Resources/tokenboard-pricing.json",
            "https://api.github.com/repos/Typiqally/tokenboard/releases/latest",
        ])
        for request in requests {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            let headers = request.allHTTPHeaderFields ?? [:]
            XCTAssertEqual(headers["User-Agent"], "Tokenboard")
            XCTAssertEqual(headers["Accept-Language"], "en")
            XCTAssertTrue(
                Set(headers.keys).isSubset(of: ["User-Agent", "Accept", "Accept-Language", "Accept-Encoding"]),
                "\(headers.keys)"
            )
        }
    }

    func testTheSessionKeepsNothingBetweenRequests() {
        let configuration = client.configuration()
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertNil(configuration.urlCache)
        XCTAssertFalse(configuration.allowsConstrainedNetworkAccess)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 60)
    }

    func testAnythingButAPlainAnswerFails() async {
        for status in [204, 301, 403, 404, 429, 500] {
            StubNetwork.respond = { _ in .init(status: status, body: Data("{}".utf8)) }
            await assertThrows(.unexpectedStatus(status)) { _ = try await self.client.pricingCatalog() }
        }
    }

    func testAnAnswerIsCappedWhetherOrNotItSaysHowLargeItIs() async throws {
        let limit = GitHubClient.maximumBytes
        StubNetwork.respond = { _ in .init(body: Data(repeating: 0x20, count: limit)) }
        let largest = try await client.pricingCatalog()
        XCTAssertEqual(largest.count, limit)

        for headers in [[:], ["Content-Length": "\(limit + 1)"]] {
            StubNetwork.respond = { _ in .init(headers: headers, body: Data(repeating: 0x20, count: limit + 1)) }
            await assertThrows(.tooLarge) { _ = try await self.client.pricingCatalog() }
        }
    }

    func testAReleaseThatIsNotAPlainVersionIsRefused() async {
        for body in ["", "[]", "{}", #"{"tag_name":7}"#, #"{"tag_name":"v1.0.0-beta"}"#, #"{"tag_name":"../../evil"}"#] {
            StubNetwork.respond = { _ in .init(body: Data(body.utf8)) }
            await assertThrows(.unreadableRelease) { _ = try await self.client.latestRelease() }
        }
    }

    func testRedirectsAreFollowedOnlyOnTheSameHostOverHTTPS() {
        let original = PublishedRelease.url
        XCTAssertTrue(SameHostRedirects.allows(URL(string: "https://api.github.com/repositories/1/releases/latest"), from: original))
        for next in [
            "http://api.github.com/x", "https://github.com/x", "https://api.github.com.evil.example/x",
            "https://api.github.com:8443/x", "https://user@api.github.com/x", "file:///etc/passwd",
        ] {
            XCTAssertFalse(SameHostRedirects.allows(URL(string: next), from: original), next)
        }
        XCTAssertFalse(SameHostRedirects.allows(nil, from: original))
        XCTAssertFalse(SameHostRedirects.allows(original, from: nil))
    }

    func testTheReleasePageComesFromTheVersionAlone() throws {
        XCTAssertEqual(
            PublishedRelease.page(for: try XCTUnwrap(ReleaseVersion("0.11.0"))).absoluteString,
            "https://github.com/Typiqally/tokenboard/releases/tag/v0.11.0"
        )
    }

    private func assertThrows(
        _ expected: GitHubClientError,
        line: UInt = #line,
        _ work: () async throws -> Void
    ) async {
        do {
            try await work()
            XCTFail("expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? GitHubClientError, expected, line: line)
        }
    }
}

/// Answers every request itself, so no test reaches the network.
private final class StubNetwork: URLProtocol, @unchecked Sendable {
    struct Answer {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answer: @Sendable (URL) -> Answer = { _ in Answer() }
    nonisolated(unsafe) private static var seen: [URLRequest] = []

    static var respond: @Sendable (URL) -> Answer {
        get { lock.withLock { answer } }
        set { lock.withLock { answer = newValue } }
    }
    static var requests: [URLRequest] { lock.withLock { seen } }
    static func reset() {
        lock.withLock {
            answer = { _ in Answer() }
            seen = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self.seen.append(request) }
        let answer = Self.respond(request.url!)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
