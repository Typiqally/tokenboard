import CWindowsUI
import Foundation
import TokenboardCore
import TokenboardWindowsSystem

@main
enum Main {
    private static let help = """
    Usage: tokenboard-app [--background | --quit]

    Shows today's AI coding from the logs on this computer.

      --background  Start with the tray icon only, as with Windows
      --quit        End the copy that runs, as the installer does
      --version     Show the version
      --help        Show this help

    """

    @MainActor
    static func main() {
        let installation = Installation.current
        var inBackground = false
        for argument in CommandLine.arguments.dropFirst() {
            switch argument {
            // Windows adds the second when a click on a notification starts the app.
            case "--background", "-Embedding": inBackground = true
            case "--quit": exit(tbw_end_running_instance(BuildInfo.bundleIdentifier, 15_000) == 0 ? 0 : 1)
            case "--version": return say("\(installation.about?.version ?? "Development build")\n")
            case "--help", "-h": return say(help)
            default:
                say("tokenboard-app: unknown option \(argument)\n\n\(help)")
                exit(64)
            }
        }
        // A second start opens the first one's window, unless it was only the one with Windows.
        guard tbw_claim_single_instance(BuildInfo.bundleIdentifier, inBackground ? 0 : 1) == 0 else { return }
        guard let events = SystemEvents() else { exit(1) }
        Fonts.load(from: installation.fonts)
        let app = WindowsApp(installation: installation, events: events, inBackground: inBackground)
        MainLoop.post { app.start() }
        exit(withExtendedLifetime(app) { tbw_run() })
    }

    /// The app has no console of its own; this one belongs to whoever typed the command.
    private static func say(_ text: String) {
        tbw_use_callers_console()
        print(text, terminator: "")
        fflush(stdout)
    }
}
