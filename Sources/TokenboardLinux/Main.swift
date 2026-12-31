import CGtk
import CX11Window
import Foundation
import TokenboardCore
import TokenboardLinuxSystem

@main
enum Main {
    private static let help = """
    Usage: tokenboard-app [--background]

    Shows today's AI coding from the logs on this computer.

      --background  Start with the tray icon only, as at login
      --version     Show the version
      --help        Show this help

    """

    @MainActor
    static func main() {
        let installation = Installation.current
        var inBackground = false
        for argument in CommandLine.arguments.dropFirst() {
            switch argument {
            case "--background": inBackground = true
            case "--version": return print(installation.about?.version ?? "Development build")
            case "--help", "-h": return print(help, terminator: "")
            default:
                FileHandle.standardError.write(Data("tokenboard-app: unknown option \(argument)\n\n\(help)".utf8))
                exit(EX_USAGE)
            }
        }
        exit(run(installation, inBackground: inBackground))
    }

    @MainActor
    private static func run(_ installation: Installation, inBackground: Bool) -> Int32 {
        SoftwareRendering.use()
        Fonts.load(from: installation.fonts)
        // Only there can the window stand beside the tray.
        tb_x11_prefer()
        g_set_prgname(BuildInfo.bundleIdentifier)
        g_set_application_name("Tokenboard")
        let application = gtk_application_new(BuildInfo.bundleIdentifier, G_APPLICATION_DEFAULT_FLAGS)!
        defer { g_object_unref(application) }
        // Listens before registering, which is when the app starts.
        let app = LinuxApp(application: application, installation: installation, inBackground: inBackground)
        // Only one runs at a time. A second start opens the first one's window, unless it was only the login's.
        if inBackground, g_application_register(tb_application(application), nil, nil) != 0,
           g_application_get_is_remote(tb_application(application)) != 0 {
            return EXIT_SUCCESS
        }
        return withExtendedLifetime(app) { g_application_run(tb_application(application), 0, nil) }
    }
}
