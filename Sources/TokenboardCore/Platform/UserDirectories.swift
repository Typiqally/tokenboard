#if os(Linux)
import Foundation

/// The folders the XDG base directory specification names. It says to ignore a value that is not absolute.
package enum UserDirectories {
    /// `HOME`, as every program on Linux takes it. Foundation asks the account database, which a container, a test or
    /// a changed home does not follow.
    package static func home(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        folder(environment["HOME"], or: FileManager.default.homeDirectoryForCurrentUser)
    }

    package static func data(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        folder(environment["XDG_DATA_HOME"], or: home(environment: environment).appending(path: ".local/share"))
    }

    package static func configuration(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        folder(environment["XDG_CONFIG_HOME"], or: home(environment: environment).appending(path: ".config"))
    }

    /// Where the ledger is, for the app and the command alike. Links are followed here, because recovery opens the
    /// folder without following any: on Fedora's image-based systems `/home` is a link to `/var/home`.
    package static func tokenboard(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        followingLinks(data(environment: environment).standardizedFileURL).appending(path: "tokenboard")
            .standardizedFileURL
    }

    /// Foundation follows no link at all in a path whose end does not exist yet, as on the first start.
    private static func followingLinks(_ url: URL) -> URL {
        var existing = url, missing: [String] = []
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return missing.reduce(existing.resolvingSymlinksInPath()) { $0.appending(path: $1) }
    }

    private static func folder(_ value: String?, or fallback: @autoclosure () -> URL) -> URL {
        value.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil } ?? fallback()
    }
}
#elseif os(Windows)
import Foundation

package enum UserDirectories {
    /// Where the ledger is, for the app and the command alike. `LOCALAPPDATA` stays on this computer, where the logs
    /// are, instead of following the user to others.
    package static func tokenboard(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let data = environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "AppData/Local")
        return data.appending(path: "Tokenboard").standardizedFileURL
    }
}
#endif
