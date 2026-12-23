import Foundation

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
}
