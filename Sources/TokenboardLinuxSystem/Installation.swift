import Foundation
import TokenboardAppLogic
import TokenboardCore

/// Where an installed copy keeps its files, `share/tokenboard-app` beside the `bin` folder it was started from, and what
/// packaging wrote there about it. Not `share/tokenboard`: unpacked into `~/.local`, that is the user's own data.
package struct Installation: Sendable {
    package let executable: URL
    package let resources: URL

    package init(executable: URL) {
        self.executable = executable
        resources = executable.resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "share/tokenboard-app")
    }

    package static var current: Installation {
        Installation(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    }

    package var pricingCatalog: URL { resources.appending(path: "tokenboard-pricing.json") }
    package var fonts: URL { resources.appending(path: "fonts") }

    /// Set only where the icons are not in a folder every desktop searches.
    package func iconThemePath(searched: [String] = Self.dataFolders()) -> String? {
        let icons = resources.deletingLastPathComponent().appending(path: "icons").standardizedFileURL.path
        return searched.contains { URL(fileURLWithPath: $0).appending(path: "icons").standardizedFileURL.path == icons }
            ? nil
            : icons
    }

    package static func dataFolders(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        let shared = environment["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share"
        return [UserDirectories.data(environment: environment).path] + shared.split(separator: ":").map(String.init)
    }

    package struct About: Codable, Equatable, Sendable {
        package let version: String
        package let discordApplicationID: String?
    }

    /// `nil` in a build that was not packaged.
    package var about: About? {
        guard let data = FileManager.default.contents(atPath: resources.appending(path: "about.json").path) else {
            return nil
        }
        return try? JSONDecoder().decode(About.self, from: data)
    }
}
