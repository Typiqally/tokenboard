import Foundation

/// Where the ledger, its backups and the pricing inbox are kept.
package struct ApplicationPaths {
    package let root: URL

    package var ledger: URL { root.appending(path: "ledger.sqlite") }
    package var backups: URL { root.appending(path: "Backups", directoryHint: .isDirectory) }
    package var pricing: URL { root.appending(path: "Pricing", directoryHint: .isDirectory) }

    /// `root` is the system's own folder for the app's data, which each app resolves.
    package init(root: URL) {
        self.root = root
    }
}
