import Foundation
import TokenboardCore

/// Where an installed copy keeps its files, beside the program, and what packaging wrote there about it.
package struct Installation: Sendable {
    package let executable: URL
    private var folder: URL { executable.deletingLastPathComponent() }

    package init(executable: URL) { self.executable = executable }

    package static var current: Installation {
        Installation(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    }

    package var pricingCatalog: URL { folder.appending(path: "tokenboard-pricing.json") }
    package var fonts: URL { folder.appending(path: "fonts") }
    package var picture: URL { folder.appending(path: "tokenboard.png") }

    package struct About: Codable, Equatable, Sendable {
        package let version: String
        package let discordApplicationID: String?
    }

    /// `nil` in a build that was not packaged.
    package var about: About? {
        FileManager.default.contents(atPath: folder.appending(path: "about.json").path).flatMap {
            try? JSONDecoder().decode(About.self, from: $0)
        }
    }
}
