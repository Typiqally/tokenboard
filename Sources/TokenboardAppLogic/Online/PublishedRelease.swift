import Foundation
import TokenboardCore

/// Where Tokenboard's releases are, and how the answer about the newest one is read.
package enum PublishedRelease {
    package static let url = URL(string: "https://api.github.com/repos/Typiqally/tokenboard/releases/latest")!
    /// The most any answer from GitHub may hold.
    package static let maximumBytes = 1_048_576

    /// Built from the checked version number, never taken from the answer.
    package static func page(for version: ReleaseVersion) -> URL {
        URL(string: "https://github.com/Typiqally/tokenboard/releases/tag/v\(version)")!
    }

    /// `nil` when the answer names no version.
    package static func version(in answer: Data) -> ReleaseVersion? {
        struct Release: Decodable {
            let tag_name: String
        }
        return (try? JSONDecoder().decode(Release.self, from: answer)).flatMap { ReleaseVersion($0.tag_name) }
    }
}
