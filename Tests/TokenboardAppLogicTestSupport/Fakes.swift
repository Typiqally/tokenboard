import Foundation
import TokenboardAppLogic
import TokenboardCore

/// Notifications as the app sees them, without the system.
@MainActor
package final class FakeNotifier: Notifying {
    package var grants = true
    package var accepts = true
    package var currentPermission: NotificationPermission = .allowed
    package var authorizationRequests = 0
    package var delivered: [NotificationContent] = []
    package var responseHandler: (@MainActor (NotificationResponse) -> Void)?

    package init() {}

    package func requestAuthorization() async -> Bool {
        authorizationRequests += 1
        currentPermission = grants ? .allowed : .denied
        return grants
    }

    package func permission() async -> NotificationPermission { currentPermission }

    package func setResponseHandler(_ handler: @escaping @MainActor (NotificationResponse) -> Void) {
        responseHandler = handler
    }

    package func deliver(_ content: NotificationContent) async -> Bool {
        delivered.append(content)
        return accepts
    }
}

/// GitHub as the app sees it, without a network.
package final class FakeGitHub: OnlineCheckFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var _failsPrices = false
    private var _hangs = false
    private var _release = ReleaseVersion("0.11.0")!

    package init() {}

    package var requests: [String] { lock.withLock { log } }
    package var failsPrices: Bool { get { lock.withLock { _failsPrices } } set { lock.withLock { _failsPrices = newValue } } }
    package var hangs: Bool { get { lock.withLock { _hangs } } set { lock.withLock { _hangs = newValue } } }
    package var release: ReleaseVersion { get { lock.withLock { _release } } set { lock.withLock { _release = newValue } } }

    package func pricingCatalog() async throws -> Data {
        lock.withLock { log.append("prices") }
        if hangs { try await Task.sleep(for: .seconds(60)) }
        if failsPrices { throw URLError(.badServerResponse) }
        return Data("list".utf8)
    }

    package func latestRelease() async throws -> ReleaseVersion {
        lock.withLock { log.append("release") }
        return release
    }
}
