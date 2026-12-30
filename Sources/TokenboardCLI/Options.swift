import Foundation
import TokenboardCore

/// What the command line asked for. Log folders are only ever the ones named here; none is looked up.
struct Options: Equatable {
    var dataDirectory: URL
    /// A folder the user named keeps its permissions; it may hold more than the ledger.
    var choseDataDirectory = false
    var catalog: URL?
    var logFolders: [Provider: URL] = [:]

    enum Request: Equatable {
        case today(Options)
        case help
    }

    struct UsageError: Error, Equatable {
        let message: String
    }

    static let help = """
    Prints today's tokens, their API-equivalent cost and the models that used them, from the local ledger.

    Usage: tokenboard [today] [options]

      --claude FOLDER   First import Claude Code logs from FOLDER, for example ~/.claude/projects
      --codex FOLDER    First import Codex logs from FOLDER, for example ~/.codex/sessions
      --data FOLDER     Keep the ledger in FOLDER instead of \(defaultDataFolderName)
      --catalog FILE    Take prices from FILE instead of the installed catalog
      --help            Show this text

    Log folders are only read. Nothing is sent anywhere.
    """

    static func parse(
        _ arguments: [String],
        environment: [String: String]
    ) throws(UsageError) -> Request {
        var options = Options(
            dataDirectory: UserDirectories.tokenboard(environment: environment)
        )
        var remaining = arguments[...]
        if remaining.first == "today" { remaining.removeFirst() }
        while let argument = remaining.popFirst() {
            if argument == "--help" || argument == "-h" { return .help }
            guard ["--claude", "--codex", "--data", "--catalog"].contains(argument) else {
                throw UsageError(message: "unknown argument \(argument)")
            }
            guard let value = remaining.popFirst(), !value.isEmpty, !value.hasPrefix("--") else {
                throw UsageError(message: "\(argument) needs a path")
            }
            let url = URL(fileURLWithPath: value).standardizedFileURL
            switch argument {
            case "--claude": options.logFolders[.claudeCode] = url
            case "--codex": options.logFolders[.codex] = url
            case "--data":
                options.dataDirectory = url
                options.choseDataDirectory = true
            default: options.catalog = url
            }
        }
        return .today(options)
    }

    #if os(Windows)
    private static let defaultDataFolderName = "%LOCALAPPDATA%\\Tokenboard"
    #else
    private static let defaultDataFolderName = "$XDG_DATA_HOME/tokenboard"
    #endif
}
