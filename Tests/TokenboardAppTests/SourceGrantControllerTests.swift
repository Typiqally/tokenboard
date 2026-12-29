import Foundation
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
import TokenboardCore

@MainActor
final class SourceGrantControllerTests: XCTestCase {
    func testSuggestsProviderFoldersBeforeSandboxAccessIsGranted() {
        let home = URL(fileURLWithPath: "/Users/sandboxed-user", isDirectory: true)

        XCTAssertEqual(
            SourceGrantController.suggestedDirectory(
                for: .claudeCode,
                homeDirectory: home
            ),
            home.appending(path: ".claude/projects", directoryHint: .isDirectory)
        )
        XCTAssertEqual(
            SourceGrantController.suggestedDirectory(
                for: .codex,
                homeDirectory: home
            ),
            home.appending(path: ".codex/sessions", directoryHint: .isDirectory)
        )
    }

    /// The access itself needs a sandboxed app, so this holds what is asked for: read-only, and kept across launches.
    func testBookmarksAreSecurityScopedAndReadOnly() {
        XCTAssertEqual(
            SecurityScopedBookmarkAccess.creationOptions,
            [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
        )
        XCTAssertEqual(SecurityScopedBookmarkAccess.resolutionOptions, [.withSecurityScope])
    }
}
