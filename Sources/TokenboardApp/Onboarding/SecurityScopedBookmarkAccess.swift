import Foundation
import TokenboardAppLogic

/// The App Sandbox's way to keep access to a chosen folder: a security-scoped, read-only bookmark.
struct SecurityScopedBookmarkAccess: SourceBookmarkAccessing {
    static let creationOptions: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
    static let resolutionOptions: URL.BookmarkResolutionOptions = .withSecurityScope

    func makeBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: Self.creationOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    func resolveBookmark(_ data: Data) throws -> ResolvedSourceBookmark {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: Self.resolutionOptions,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return ResolvedSourceBookmark(url: url, isStale: isStale)
    }

    func startAccessing(_ url: URL) -> Bool {
        url.startAccessingSecurityScopedResource()
    }

    func stopAccessing(_ url: URL) {
        url.stopAccessingSecurityScopedResource()
    }
}

extension SourceGrantStore {
    convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, bookmarkAccess: SecurityScopedBookmarkAccess())
    }
}
