import Foundation

@main
enum Main {
    static func main() async {
        do {
            let request = try Options.parse(
                Array(CommandLine.arguments.dropFirst()),
                environment: ProcessInfo.processInfo.environment,
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser
            )
            switch request {
            case .help:
                print(Options.help)
            case let .today(options):
                let output = try await TodayCommand(options: options, installedCatalog: installedCatalog).run()
                print(output.report)
                output.warnings.forEach { complain("warning: \($0)") }
            }
        } catch let error as Options.UsageError {
            complain("\(error.message)\n\n\(Options.help)")
            // What `sysexits.h` calls EX_USAGE, which Windows lacks.
            exit(64)
        } catch {
            complain("\(error)")
            exit(EXIT_FAILURE)
        }
    }

    /// `share/tokenboard` beside the `bin` folder the program was started from.
    private static var installedCatalog: URL {
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return executable.resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "share/tokenboard/tokenboard-pricing.json")
    }

    private static func complain(_ message: String) {
        FileHandle.standardError.write(Data("tokenboard: \(message)\n".utf8))
    }
}
