import Foundation

/// Which files below a granted folder can hold sessions, whichever tool the folder belongs to. The tool's own
/// `isSessionLog` decides among them.
enum SessionFiles {
    private static let sharedNames: Set<String> = ["sessions.db", "db.sqlite"]
    private static let databaseNames = sharedNames.union(["opencode.db", "kilo.db"])
    private static let channelDatabasePrefixes = ["opencode-", "kilo-"]
    private static let logSuffix = "-wal"

    static func isCandidate(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "jsonl" || isStore(url)
    }

    /// Whether its tool changes the file in place, rather than appending lines to it.
    static func isStore(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return isDatabase(url) || name.hasSuffix(ClineStore.sessionSuffix) || name == ClineStore.taskFileName
    }

    static func isDatabase(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return databaseNames.contains(name)
            || name.hasSuffix(".db") && channelDatabasePrefixes.contains(where: name.hasPrefix)
    }

    /// The file to scan when `url` changed: new rows of an open database reach its `-wal` file first.
    static func scanned(forChangeAt url: URL) -> URL {
        guard url.lastPathComponent.hasSuffix(logSuffix) else { return url }
        let database = url.deletingLastPathComponent()
            .appending(path: String(url.lastPathComponent.dropLast(logSuffix.count)), directoryHint: .notDirectory)
        return isDatabase(database) ? database : url
    }

    static func writeAheadLog(of database: URL) -> URL { URL(filePath: database.path + logSuffix) }

    /// Whether folders below this one are searched. OpenCode and Kilo keep whole working copies next to their
    /// database and nothing to count in them. Other databases have names that also turn up beside session logs.
    static func searchesFolders(below folder: URL) -> Bool {
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return !entries.contains { isDatabase($0) && !sharedNames.contains($0.lastPathComponent) }
    }
}
