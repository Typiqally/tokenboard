import Foundation
import TokenboardAppLogic
import TokenboardCore

/// Remembers a chosen folder by its path. Windows apps outside a sandbox may read what their user may read, so there
/// is nothing to unlock.
package struct PathAccess: SourceBookmarkAccessing {
    package init() {}

    package func makeBookmark(for url: URL) throws -> Data { Data(url.path.utf8) }

    package func resolveBookmark(_ data: Data) throws -> ResolvedSourceBookmark {
        let path = String(decoding: data, as: UTF8.self)
        guard LocalPath.isAbsolute(path) else { throw SourceGrantError.staleBookmark }
        return ResolvedSourceBookmark(url: URL(fileURLWithPath: path, isDirectory: true), isStale: false)
    }

    package func startAccessing(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    package func stopAccessing(_ url: URL) {}
}
