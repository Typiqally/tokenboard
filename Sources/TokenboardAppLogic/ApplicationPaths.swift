import Foundation

package struct ApplicationPaths {
    package let root: URL

    package var ledger: URL { root.appending(path: "ledger.sqlite") }
    package var backups: URL { root.appending(path: "Backups", directoryHint: .isDirectory) }
    package var pricing: URL { root.appending(path: "Pricing", directoryHint: .isDirectory) }

    package static func resolve(fileManager: FileManager = .default) throws -> ApplicationPaths {
        let root = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return ApplicationPaths(root: root.standardizedFileURL)
    }
}
