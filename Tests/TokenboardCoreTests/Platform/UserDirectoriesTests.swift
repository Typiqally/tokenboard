#if os(Linux)
import Foundation
import XCTest
@testable import TokenboardCore

final class UserDirectoriesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = canonicalTestTemporaryDirectory.appending(path: "tokenboard-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAValueThatIsNotAbsoluteIsIgnored() {
        let environment = ["HOME": folder.path, "XDG_DATA_HOME": "data"]
        XCTAssertEqual(
            UserDirectories.tokenboard(environment: environment).path, folder.path + "/.local/share/tokenboard"
        )
    }

    /// Fedora's image-based systems keep `/home` as a link to `/var/home`; recovery refuses a path with a link in it.
    func testTheBackupsAreFoundWhenTheHomeFolderIsALink() async throws {
        let real = folder.appending(path: "var/home/someone"), link = folder.appending(path: "home")
        try FileManager.default.createDirectory(
            at: real.appending(path: ".local/share/tokenboard/Backups"), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: "var/home"))
        let environment = ["HOME": link.appending(path: "someone").path]
        let data = UserDirectories.tokenboard(environment: environment)
        XCTAssertEqual(data.path, real.path + "/.local/share/tokenboard")
        let recovery = DatabaseRecoveryService(
            databaseURL: data.appending(path: "ledger.sqlite"), backupDirectory: data.appending(path: "Backups")
        )
        let backups = try await recovery.availableBackups()
        XCTAssertEqual(backups, [])
    }

    func testTheDataFolderIsClosedToOthersAlsoWhenItWasThere() throws {
        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        let new = folder.appending(path: "new/tokenboard"), old = folder.appending(path: "old/tokenboard")
        try FileManager.default.createDirectory(
            at: old, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755]
        )
        for data in [new, old] {
            try UserDirectories.makePrivate(data)
            XCTAssertEqual(try mode(data), 0o700)
        }
        XCTAssertEqual(try mode(old.deletingLastPathComponent()), 0o755, "the folder around it is not the app's")
    }

    /// The folder is made on the first start, so the link has to be followed before it exists.
    func testALinkIsFollowedBeforeTheDataFolderExists() throws {
        let real = folder.appending(path: "real"), link = folder.appending(path: "link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertEqual(
            UserDirectories.tokenboard(environment: ["HOME": link.path]).path, real.path + "/.local/share/tokenboard"
        )
    }
}
#endif
