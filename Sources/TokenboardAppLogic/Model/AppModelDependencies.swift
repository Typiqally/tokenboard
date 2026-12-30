import Foundation
import TokenboardCore

/// What `AppModel` needs from the system it runs on.

@MainActor
package protocol AppSourcePicking: Sendable {
    /// `nil` when the user chose nothing.
    func select(provider: Provider) async throws -> URL?
}

@MainActor
package protocol AppPlainTextCopying: AnyObject {
    @discardableResult
    func replace(with value: String) -> Bool
}

@MainActor
package protocol AppLocalDataRevealing: AnyObject {
    func reveal(_ urls: [URL])
}
