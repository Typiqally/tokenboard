import Foundation
import TokenboardCore
import XCTest

@testable import TokenboardAppLogic
@testable import TokenboardLinuxSystem

/// Read from the file, as the next start does: this process would answer from memory.
@MainActor
final class SavedDefaultsTests: XCTestCase {
    private var suite: String!
    private var file: URL { UserDirectories.configuration().appending(path: "\(suite!).plist") }

    override func setUp() async throws {
        suite = "SavedDefaultsTests.\(UUID().uuidString)"
        // Tests run in several processes. In a new home they would all make this folder at once, and Foundation gives
        // up on a save when another was first.
        try FileManager.default.createDirectory(at: UserDirectories.configuration(), withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: file) }

    func testEveryKindOfChangeIsOnDiskAtOnce() throws {
        let defaults = try XCTUnwrap(SavedDefaults(suiteName: suite))
        defaults.set(true, forKey: "flag")
        XCTAssertEqual(try saved()["flag"] as? Bool, true)
        defaults.set(7, forKey: "count")
        XCTAssertEqual(try saved()["count"] as? Int, 7)
        defaults.set(2.5, forKey: "amount")
        XCTAssertEqual(try saved()["amount"] as? Double, 2.5)
        defaults.set("text", forKey: "text")
        XCTAssertEqual(try saved()["text"] as? String, "text")
        defaults.set(Data("/logs".utf8), forKey: "folder")
        XCTAssertEqual(try saved()["folder"] as? Data, Data("/logs".utf8))
        defaults.removeObject(forKey: "text")
        XCTAssertNil(try saved()["text"])
        // Typed: a bare nil is taken for a URL, and that setter of Foundation never returns.
        let none: Any? = nil
        defaults.set(none, forKey: "folder")
        XCTAssertNil(try saved()["folder"])
        XCTAssertEqual(defaults.integer(forKey: "count"), 7)

        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600, "it names folders, so it is the user's alone")
    }

    func testAValueThatDoesNotChangeIsNotWrittenAgain() throws {
        let defaults = try XCTUnwrap(SavedDefaults(suiteName: suite))
        defaults.set(true, forKey: "flag")
        try FileManager.default.removeItem(at: file)
        defaults.set(true, forKey: "flag")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testTheFirstRunAndItsFoldersOutliveTheApp() throws {
        let defaults = try XCTUnwrap(SavedDefaults(suiteName: suite))
        AppPreferences(defaults: defaults).historicalImportApproved = true
        let grants = SourceGrantStore(defaults: defaults, bookmarkAccess: PathAccess())
        let prepared = try grants.prepareGrant(url: FileManager.default.temporaryDirectory, for: .codex)
        grants.activate(prepared, for: .codex).close()
        grants.commitBookmark(prepared, for: .codex)
        XCTAssertEqual(try saved()["historicalImportApproved"] as? Bool, true)
        XCTAssertNotNil(try saved()["sourceBookmark.codex"])
    }

    private func saved() throws -> [String: Any] {
        let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        return try XCTUnwrap(value as? [String: Any])
    }
}
