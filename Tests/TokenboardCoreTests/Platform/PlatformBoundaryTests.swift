import Dispatch
import Foundation
import XCTest
#if os(Windows)
import WinSDK
#endif
@testable import TokenboardCore

/// The guarantees the core takes from the system, checked the same way on every platform.
final class PlatformBoundaryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = canonicalTestTemporaryDirectory.appending(path: "tokenboard-platform-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: - Opening without symbolic links

    func testOpensAPathWithoutLinks() throws {
        let nested = directory.appending(path: "a/b")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("plain".utf8).write(to: nested.appending(path: "file"))

        let descriptor = SystemCall.openWithoutSymbolicLinks(nested.appending(path: "file").path)
        defer { SystemCall.close(descriptor) }

        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(try readAll(descriptor), "plain")
    }

    func testRefusesALinkInAnyComponent() throws {
        let real = directory.appending(path: "real/inner")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: real.appending(path: "file"))
        let fileLink = directory.appending(path: "file-link")
        let directoryLink = directory.appending(path: "directory-link")
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: real.appending(path: "file"))
        try FileManager.default.createSymbolicLink(
            at: directoryLink,
            withDestinationURL: directory.appending(path: "real")
        )

        for path in [fileLink.path, directoryLink.path + "/inner/file"] {
            let descriptor = SystemCall.openWithoutSymbolicLinks(path)
            XCTAssertLessThan(descriptor, 0, "\(path) was followed")
            if descriptor >= 0 { SystemCall.close(descriptor) }
        }
    }

    func testReportsAMissingFileWithoutLeakingDescriptors() throws {
        let missing = directory.appending(path: "none/at/all").path
        let before = try openDescriptorCount()
        for _ in 0..<50 {
            XCTAssertLessThan(SystemCall.openWithoutSymbolicLinks(missing), 0)
            XCTAssertEqual(errno, ENOENT)
        }
        XCTAssertLessThan(try openDescriptorCount(), before + 25)
    }

    // MARK: - Renaming

    func testExclusiveRenameNeverReplacesAFile() throws {
        try Data("new".utf8).write(to: directory.appending(path: "new"))
        try Data("old".utf8).write(to: directory.appending(path: "old"))
        let descriptor = try openDirectory(directory)
        defer { SystemCall.close(descriptor) }

        XCTAssertNotEqual(SystemCall.renameExclusively(in: descriptor, from: "new", to: "old"), 0)
        XCTAssertEqual(errno, EEXIST)
        XCTAssertEqual(try String(contentsOf: directory.appending(path: "old"), encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: directory.appending(path: "new"), encoding: .utf8), "new")

        XCTAssertEqual(SystemCall.renameExclusively(in: descriptor, from: "new", to: "moved"), 0)
        XCTAssertEqual(try String(contentsOf: directory.appending(path: "moved"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "new").path))
    }

    // MARK: - Finding a descriptor's path

    func testCurrentPathFollowsTheOpenDirectoryAndNotItsOldName() throws {
        let original = directory.appending(path: "original")
        let moved = directory.appending(path: "moved")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let descriptor = try openDirectory(original)
        defer { SystemCall.close(descriptor) }
        XCTAssertEqual(SystemCall.currentPath(of: descriptor), original.path)

        try FileManager.default.moveItem(at: original, to: moved)
        XCTAssertEqual(SystemCall.currentPath(of: descriptor), moved.path)
    }

    func testCurrentPathResolvesALinkedParent() throws {
        let real = directory.appending(path: "real")
        try FileManager.default.createDirectory(at: real.appending(path: "child"), withIntermediateDirectories: true)
        let link = directory.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let descriptor = try openDirectory(link.appending(path: "child"))
        defer { SystemCall.close(descriptor) }

        XCTAssertEqual(SystemCall.currentPath(of: descriptor), real.path + "/child")
    }

    func testCurrentPathOfADeletedDirectoryDoesNotNameIt() throws {
        let deleted = directory.appending(path: "deleted")
        try FileManager.default.createDirectory(at: deleted, withIntermediateDirectories: false)
        let descriptor = try openDirectory(deleted)
        defer { SystemCall.close(descriptor) }
        try FileManager.default.removeItem(at: deleted)

        #if os(Linux)
        XCTAssertNotEqual(SystemCall.currentPath(of: descriptor), deleted.path)
        #endif
        XCTAssertNil(SystemCall.currentPath(of: -1))
    }

    // MARK: - Hashing and randomness

    func testDigestMatchesPublishedVectors() {
        XCTAssertEqual(
            ContentDigest.hex(of: Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            ContentDigest.hex(of: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        var digest = ContentDigest()
        digest.update(Data("a".utf8))
        digest.update(Data("bc".utf8))
        XCTAssertEqual(digest.hexDigest(), ContentDigest.hex(of: Data("abc".utf8)))
    }

    func testRandomBytesFillTheBufferAndDiffer() {
        var first = [UInt8](repeating: 0, count: 32)
        var second = first
        XCTAssertEqual(SecureRandom.fill(&first), 0)
        XCTAssertEqual(SecureRandom.fill(&second), 0)
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first, [UInt8](repeating: 0, count: 32))
    }

    // MARK: - Child processes

    #if os(Windows)
    func testChildInheritsOnlyItsStandardHandles() async throws {
        // While any process holds the inheritable end, the other end cannot report that it is gone.
        var security = SECURITY_ATTRIBUTES()
        security.nLength = DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size)
        security.bInheritHandle = true
        var readEnd: HANDLE?, writeEnd: HANDLE?
        XCTAssertTrue(CreatePipe(&readEnd, &writeEnd, &security, 0))
        defer { CloseHandle(readEnd) }
        async let child = SystemProcessRunner().run(ProcessRequest(
            executable: URL(fileURLWithPath: "C:/Windows/System32/PING.EXE"),
            arguments: ["-n", "3", "127.0.0.1"],
            environment: ["SystemRoot": "C:\\Windows"],
            timeout: 10,
            maximumOutputBytes: 4_096
        ))
        try await Task.sleep(for: .milliseconds(500))
        CloseHandle(writeEnd)

        var byte: UInt8 = 0
        var count: DWORD = 0
        let started = Date()
        XCTAssertFalse(ReadFile(readEnd, &byte, 1, &count, nil))
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "the child holds the handle")
        guard case .exited(status: 0, _) = await child else { return XCTFail("the child did not run") }
    }

    func testArgumentsReachTheChildUnchanged() {
        let quoted = ["plain", "", "two words", #"say "hi""#, #"C:\dir\"#, #"C:\my dir\"#, #"a\"b"#]
            .map(ProcessExecution.quoted)
        XCTAssertEqual(quoted, [
            "plain", #""""#, #""two words""#, #""say \"hi\"""#, #"C:\dir\"#, #""C:\my dir\\""#, #""a\\\"b""#
        ])
    }
    #else
    func testChildInheritsOnlyItsStandardDescriptors() async throws {
        // Opened without O_CLOEXEC, so only the runner can keep it from the child.
        let inherited = open("/dev/null", O_RDONLY)
        XCTAssertGreaterThan(inherited, STDERR_FILENO)
        defer { close(inherited) }

        let outcome = await SystemProcessRunner().run(ProcessRequest(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "if [ -e /dev/fd/\(inherited) ]; then echo leaked; else echo closed; fi"],
            environment: [:],
            timeout: 10,
            maximumOutputBytes: 1_024
        ))

        XCTAssertEqual(outcome, .exited(status: 0, output: Data("closed\n".utf8)))
    }
    #endif

    // MARK: - Watching a directory

    func testMonitorReportsEntriesAppearingAndBeingReplaced() async throws {
        let changes = AsyncStream<Void>.makeStream()
        let monitor = try DirectoryChangeMonitor(
            descriptor: try openDirectory(directory),
            queue: DispatchQueue(label: "test.monitor")
        ) { changes.continuation.yield() }
        monitor.start()
        defer { monitor.cancel() }

        try Data("1".utf8).write(to: directory.appending(path: "created"))
        await assertNext(changes.stream, "a created file")

        // Atomic replacement, which is how a catalog is installed.
        try Data("2".utf8).write(to: directory.appending(path: "created"), options: .atomic)
        await assertNext(changes.stream, "a replaced file")
    }

    func testMonitorClosesItsDescriptors() async throws {
        let before = try openDescriptorCount()
        for _ in 0..<50 {
            let monitor = try DirectoryChangeMonitor(
                descriptor: try openDirectory(directory),
                queue: DispatchQueue(label: "test.monitor")
            ) {}
            monitor.start()
            monitor.cancel()
        }
        for _ in 0..<100 where try openDescriptorCount() >= before + 25 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertLessThan(try openDescriptorCount(), before + 25)
    }

    #if !canImport(os)
    func testLogMessagesHideValuesNotMarkedPublic() {
        let message: CoreLogger.Message = "Skipped \(3, privacy: .public) in \("/home/me/project", privacy: .private) \("x")"
        XCTAssertEqual(message.text, "Skipped 3 in <private> <private>")
    }
    #endif

    // MARK: - Helpers

    private func openDirectory(_ url: URL) throws -> Int32 {
        try TestFile.openDirectory(url)
    }

    private func readAll(_ descriptor: Int32) throws -> String {
        var buffer = [UInt8](repeating: 0, count: 1_024)
        let count = SystemCall.read(descriptor, &buffer, buffer.count, at: 0)
        guard count >= 0 else { throw TestFile.SystemError(code: errno) }
        return String(decoding: buffer[..<count], as: UTF8.self)
    }

    private func openDescriptorCount() throws -> Int {
        try TestFile.openCount()
    }

    private func assertNext(_ stream: AsyncStream<Void>, _ what: String) async {
        let arrived = await withTaskGroup(of: Bool.self) { group in
            group.addTask { for await _ in stream { return true }; return false }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return false }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
        XCTAssertTrue(arrived, "no change reported for \(what)")
    }
}
