import Foundation
import TokenboardAppLogic
import TokenboardCore

enum GitHubClientError: Error, Equatable {
    case unexpectedStatus(Int)
    case tooLarge
    case unreadableRelease
}

/// The only code in Tokenboard that uses the internet; `Scripts/test-tooling-contracts.sh` checks that.
///
/// It asks two fixed public addresses on GitHub and sends nothing about the user: no cookies, credentials, stored
/// identifiers, usage data, app version or language. Answers are capped in size and time and are never run or
/// installed; a redirect is followed only on the same host over HTTPS.
struct GitHubClient: OnlineCheckFetching {
    static let maximumBytes = PublishedRelease.maximumBytes

    private let protocolClasses: [AnyClass]?

    /// - Parameter protocolClasses: stands in for the network in tests.
    init(protocolClasses: [AnyClass]? = nil) {
        self.protocolClasses = protocolClasses
    }

    func pricingCatalog() async throws -> Data {
        try await get(PublishedPricingCatalog.url, accept: "text/plain")
    }

    func latestRelease() async throws -> ReleaseVersion {
        let answer = try await get(PublishedRelease.url, accept: "application/vnd.github+json")
        guard let version = PublishedRelease.version(in: answer) else { throw GitHubClientError.unreadableRelease }
        return version
    }

    /// One session per request, closed afterwards, so no connection stays open between checks.
    private func get(_ url: URL, accept: String) async throws -> Data {
        let redirects = SameHostRedirects()
        let session = URLSession(configuration: configuration(), delegate: redirects, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")

        let (bytes, response) = try await session.bytes(for: request, delegate: redirects)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw GitHubClientError.unexpectedStatus(status) }
        guard response.expectedContentLength <= Int64(Self.maximumBytes) else { throw GitHubClientError.tooLarge }
        // Counted after decompression, so a small answer cannot unpack into a large one.
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.maximumBytes else { throw GitHubClientError.tooLarge }
            data.append(byte)
        }
        return data
    }

    func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Without these, macOS names the app's version, the system version and the user's languages.
        configuration.httpAdditionalHeaders = ["User-Agent": "Tokenboard", "Accept-Language": "en"]
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        // Respects Low Data Mode. Just after waking, the network can take a moment to return.
        configuration.allowsConstrainedNetworkAccess = false
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return configuration
    }
}

/// Follows a redirect only to the host that was asked, over HTTPS. Otherwise the redirect itself is the answer, and
/// its status is refused.
final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    static func allows(_ next: URL?, from original: URL?) -> Bool {
        guard let next, let host = original?.host(), !host.isEmpty else { return false }
        return next.scheme == "https" && next.host() == host && next.port == nil && next.user() == nil
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.allows(request.url, from: task.originalRequest?.url) ? request : nil)
    }
}
