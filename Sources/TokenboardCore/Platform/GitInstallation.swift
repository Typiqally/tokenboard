import Foundation
#if os(Windows)
import CWindowsSupport
#endif

/// Where git is and what it needs, which differs between systems. Never looked up in `PATH`, where any program could
/// put another git first.
enum GitInstallation {
    /// Whether `/usr/bin/git` may be a stand-in that offers to install git instead of running it, as it is on macOS
    /// without developer tools. Elsewhere it is git itself, or missing.
    static var mayPromptToInstall: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    #if os(Windows)
    /// Where Git for Windows installs itself, for everyone or for one user; the first one that is there.
    static var executable: URL {
        let folders = [tokenboard_folder_program_files, tokenboard_folder_local_app_data].compactMap(knownFolder)
        let candidates = zip(folders, ["/Git/cmd/git.exe", "/Programs/Git/cmd/git.exe"]).map(+)
        let found = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
        return URL(fileURLWithPath: found ?? candidates.first ?? "C:/Program Files/Git/cmd/git.exe")
    }

    /// Windows' own folders, and `SystemRoot`, without which its networking and random numbers do not start.
    static var environment: [String: String] {
        let windows = knownFolder(tokenboard_folder_windows) ?? "C:/Windows"
        let native = windows.replacing("/", with: "\\")
        return ["PATH": "\(native)\\System32;\(native)", "SystemRoot": native]
    }

    private static func knownFolder(_ folder: tokenboard_folder) -> String? {
        WindowsText.path { tokenboard_known_folder(folder, $0, $1) }
    }
    #else
    static let executable = URL(fileURLWithPath: "/usr/bin/git")
    static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    #endif

    /// The one way to write the path of a folder git named. Windows ignores letter case, so one repository could
    /// otherwise count as two.
    static func canonicalPath(_ path: String) -> String {
        #if os(Windows)
        SystemCall.resolvedPath(path) ?? path
        #else
        path
        #endif
    }
}
