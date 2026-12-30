import Foundation
import TokenboardCore

package enum SourceGrantError: Error, Equatable {
    case accessDenied
    case staleBookmark
}

package struct ResolvedSourceBookmark: Equatable, Sendable {
    package let url: URL
    package let isStale: Bool

    package init(url: URL, isStale: Bool) {
        self.url = url
        self.isStale = isStale
    }
}

/// Remembers read-only access to a folder the user chose, across launches. A sandboxed Mac app needs a
/// security-scoped bookmark for that; elsewhere the path is enough.
package protocol SourceBookmarkAccessing: Sendable {
    func makeBookmark(for url: URL) throws -> Data
    func resolveBookmark(_ data: Data) throws -> ResolvedSourceBookmark
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

@MainActor
package final class ActiveSourceGrant {
    package let root: URL
    private let access: any SourceBookmarkAccessing
    private var isAccessing = false

    package init(
        root: URL,
        access: any SourceBookmarkAccessing
    ) throws {
        self.root = root
        self.access = access
        guard access.startAccessing(root) else {
            throw SourceGrantError.accessDenied
        }
        isAccessing = true
    }

    deinit {
        if isAccessing {
            access.stopAccessing(root)
        }
    }

    package func close() {
        guard isAccessing else { return }
        access.stopAccessing(root)
        isAccessing = false
    }
}

@MainActor
package final class PreparedSourceGrant {
    package let provider: Provider
    package let root: URL
    fileprivate let bookmarkData: Data
    private var activeGrant: ActiveSourceGrant?

    fileprivate init(
        provider: Provider,
        root: URL,
        bookmarkData: Data,
        activeGrant: ActiveSourceGrant
    ) {
        self.provider = provider
        self.root = root
        self.bookmarkData = bookmarkData
        self.activeGrant = activeGrant
    }

    package func close() {
        activeGrant?.close()
        activeGrant = nil
    }

    fileprivate func takeActiveGrant() -> ActiveSourceGrant {
        precondition(activeGrant != nil, "prepared grant was already consumed")
        defer { activeGrant = nil }
        return activeGrant!
    }
}

@MainActor
package final class SourceGrantStore {
    private let defaults: UserDefaults
    private let bookmarkAccess: any SourceBookmarkAccessing

    package init(
        defaults: UserDefaults = .standard,
        bookmarkAccess: any SourceBookmarkAccessing
    ) {
        self.defaults = defaults
        self.bookmarkAccess = bookmarkAccess
    }

    package func hasGrant(for provider: Provider) -> Bool {
        defaults.object(forKey: bookmarkKey(for: provider)) != nil
    }

    package func grant(for provider: Provider) throws -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey(for: provider)) else { return nil }
        let resolved = try bookmarkAccess.resolveBookmark(data)
        let url = resolved.url.standardizedFileURL
        if resolved.isStale {
            let didAccess = bookmarkAccess.startAccessing(url)
            guard didAccess else { throw SourceGrantError.staleBookmark }
            defer {
                bookmarkAccess.stopAccessing(url)
            }
            try save(url: url, for: provider)
        }
        return url
    }

    package func save(url: URL, for provider: Provider) throws {
        let data = try bookmarkAccess.makeBookmark(for: url)
        defaults.set(data, forKey: bookmarkKey(for: provider))
    }

    package func prepareGrant(url: URL, for provider: Provider) throws -> PreparedSourceGrant {
        let root = url.standardizedFileURL
        let bookmarkData = try bookmarkAccess.makeBookmark(for: root)
        let activeGrant = try ActiveSourceGrant(root: root, access: bookmarkAccess)
        return PreparedSourceGrant(
            provider: provider,
            root: root,
            bookmarkData: bookmarkData,
            activeGrant: activeGrant
        )
    }

    package func activate(_ prepared: PreparedSourceGrant, for provider: Provider) -> ActiveSourceGrant {
        precondition(prepared.provider == provider, "prepared grant provider mismatch")
        return prepared.takeActiveGrant()
    }

    package func commitBookmark(_ prepared: PreparedSourceGrant, for provider: Provider) {
        precondition(prepared.provider == provider, "prepared grant provider mismatch")
        defaults.set(prepared.bookmarkData, forKey: bookmarkKey(for: provider))
    }

    package func openGrant(for provider: Provider) throws -> ActiveSourceGrant? {
        guard let root = try grant(for: provider) else { return nil }
        return try ActiveSourceGrant(root: root, access: bookmarkAccess)
    }

    package func revoke(_ provider: Provider) {
        defaults.removeObject(forKey: bookmarkKey(for: provider))
    }

    private func bookmarkKey(for provider: Provider) -> String {
        "sourceBookmark.\(provider.rawValue)"
    }
}
