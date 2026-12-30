import Foundation
import TokenboardCore

package enum CurlCheckError: Error, Equatable {
    /// `nil` when there was no answer at all.
    case unexpectedStatus(Int?)
    case tooLarge
    case unreadableRelease
}

/// The only code in the Windows app that uses the internet; `Scripts/test-tooling-contracts.sh` checks that.
///
/// It asks two fixed public addresses on GitHub and sends nothing about the user, like the Mac app's `GitHubClient`.
/// The system's own `curl` makes the request and ends, once a day, so the app that stays in the background loads no
/// network library. Answers are capped in size and time, never run or installed, and a redirect is refused.
package struct CurlChecks: OnlineCheckFetching {
    private static let timeout: TimeInterval = 60

    private let curl: URL
    private let runner: any ProcessRunning
    private let environment: [String: String]

    /// `nil` without curl; the checks are then unavailable.
    package init?(
        curl: URL,
        runner: any ProcessRunning = SystemProcessRunner(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        guard FileManager.default.isExecutableFile(atPath: curl.path) else { return nil }
        self.curl = curl
        self.runner = runner
        // Only what it takes to get out of the user's network; Windows cannot open a connection without the last one.
        self.environment = environment.filter {
            ["https_proxy", "all_proxy", "no_proxy", "systemroot"].contains($0.key.lowercased())
        }
    }

    package func pricingCatalog() async throws -> Data {
        try await get(PublishedPricingCatalog.url, accept: "text/plain")
    }

    package func latestRelease() async throws -> ReleaseVersion {
        let answer = try await get(PublishedRelease.url, accept: "application/vnd.github+json")
        guard let version = PublishedRelease.version(in: answer) else { throw CurlCheckError.unreadableRelease }
        return version
    }

    private func get(_ url: URL, accept: String) async throws -> Data {
        let statusLength = 3
        let outcome = await runner.run(ProcessRequest(
            executable: curl,
            arguments: [
                "--disable", // First, or the user's own curl settings would apply.
                "--silent", "--proto", "=https", "--tlsv1.2",
                "--max-time", String(Int(Self.timeout)), "--connect-timeout", "20", "--max-redirs", "0",
                "--max-filesize", String(PublishedRelease.maximumBytes),
                "--user-agent", "Tokenboard", "--header", "Accept: \(accept)", "--header", "Accept-Language: en",
                "--write-out", "%{http_code}", "--url", url.absoluteString,
            ],
            environment: environment,
            timeout: Self.timeout + 5,
            maximumOutputBytes: PublishedRelease.maximumBytes + statusLength
        ))
        switch outcome {
        case .outputLimitExceeded:
            throw CurlCheckError.tooLarge
        case let .exited(status, output):
            // curl's own number for an answer that says it is too large.
            guard status != 63 else { throw CurlCheckError.tooLarge }
            let answered = Int(String(decoding: output.suffix(statusLength), as: UTF8.self))
            guard status == 0, answered == 200 else { throw CurlCheckError.unexpectedStatus(answered) }
            return Data(output.dropLast(statusLength))
        case .timedOut, .cancelled, .launchFailed:
            throw CurlCheckError.unexpectedStatus(nil)
        }
    }
}
