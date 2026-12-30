import Foundation
import XCTest
#if os(Windows)
import WinSDK
#endif
@testable import TokenboardCore

/// Files in states that need the system's own calls to set up, written once for every system.
enum TestFile {
    struct SystemError: Error {
        let code: Int32
    }

    /// Whether a folder can be moved while a program has it or something in it open. Windows refuses, so nobody can put
    /// another folder in its place there.
    static func skipUnlessOpenFoldersCanMove() throws {
        #if os(Windows)
        throw XCTSkip("Windows keeps a folder in place while something in it is open")
        #endif
    }

    /// Opens for reading and writing.
    static func open(_ url: URL) throws -> Int32 {
        let descriptor = try withDirectory(of: url) { SystemCall.openFile(url.lastPathComponent, in: $0, forWriting: true) }
        guard descriptor >= 0 else { throw SystemError(code: errno) }
        return descriptor
    }

    static func openDirectory(_ url: URL) throws -> Int32 {
        let descriptor = SystemCall.openDirectory(url.path)
        guard descriptor >= 0 else { throw SystemError(code: errno) }
        return descriptor
    }

    static func information(_ url: URL) throws -> FileInformation {
        guard let information = SystemCall.information(atPath: url.path) else { throw SystemError(code: errno) }
        return information
    }

    /// Opens for reading only, so that a read-only file can be made writable again.
    static func setAccess(_ access: OwnerAccess, of url: URL) throws {
        let descriptor = try withDirectory(of: url) { SystemCall.openFile(url.lastPathComponent, in: $0) }
        guard descriptor >= 0 else { throw SystemError(code: errno) }
        defer { SystemCall.close(descriptor) }
        guard SystemCall.setAccess(access, of: descriptor) == 0 else { throw SystemError(code: errno) }
    }

    /// Lets every user read the file.
    static func letOthersRead(_ url: URL) throws {
        #if os(Windows)
        // `Everyone`, by the number that names it in every language.
        let native = url.path.replacing("/", with: "\\")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:/Windows/System32/icacls.exe")
        process.arguments = [native, "/grant", "*S-1-1-0:R"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SystemError(code: process.terminationStatus) }
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #endif
    }

    /// Something that has a name but must never be opened as a file: a pipe nobody writes to. Windows keeps pipes
    /// outside the file system, so a directory takes its place there.
    static func makeSpecial(at url: URL) throws {
        #if os(Windows)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        #else
        guard mkfifo(url.path, S_IRUSR | S_IWUSR) == 0 else { throw SystemError(code: errno) }
        #endif
    }

    /// A file that claims `size` bytes and stores none.
    static func makeSparse(at url: URL, size: Int64) throws {
        try Data().write(to: url)
        let descriptor = try open(url)
        defer { SystemCall.close(descriptor) }
        #if os(Windows)
        let handle = windowsHandle(descriptor)
        var returned: DWORD = 0
        var end = FILE_END_OF_FILE_INFO(EndOfFile: LARGE_INTEGER(QuadPart: size))
        // FSCTL_SET_SPARSE, a macro Swift cannot read.
        guard DeviceIoControl(handle, 0x900C4, nil, 0, nil, 0, &returned, nil),
              SetFileInformationByHandle(
                  handle, FileEndOfFileInfo, &end, DWORD(MemoryLayout<FILE_END_OF_FILE_INFO>.size)
              ) else { throw SystemError(code: Int32(bitPattern: GetLastError())) }
        #else
        guard ftruncate(descriptor, off_t(size)) == 0 else { throw SystemError(code: errno) }
        #endif
    }

    /// Gives the file back the modification time it had, as something hiding a change would.
    static func restoreModificationTime(of descriptor: Int32, from original: FileInformation) throws {
        #if os(Windows)
        let ticks = (original.modificationSeconds + 11_644_473_600) * 10_000_000
            + original.modificationNanoseconds / 100
        var time = FILETIME(
            dwLowDateTime: DWORD(truncatingIfNeeded: ticks), dwHighDateTime: DWORD(truncatingIfNeeded: ticks >> 32)
        )
        guard SetFileTime(windowsHandle(descriptor), nil, nil, &time) else {
            throw SystemError(code: Int32(bitPattern: GetLastError()))
        }
        #else
        let modified = timespec(
            tv_sec: Int(original.modificationSeconds), tv_nsec: Int(original.modificationNanoseconds)
        )
        var times = [modified, modified]
        guard futimens(descriptor, &times) == 0 else { throw SystemError(code: errno) }
        #endif
    }

    /// How many files, and on Windows other objects, this process has open.
    static func openCount() throws -> Int {
        #if os(Windows)
        var count: DWORD = 0
        guard GetProcessHandleCount(GetCurrentProcess(), &count) else {
            throw SystemError(code: Int32(bitPattern: GetLastError()))
        }
        return Int(count)
        #else
        return try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        #endif
    }

    private static func withDirectory(of url: URL, _ body: (Int32) -> Int32) throws -> Int32 {
        let directory = try openDirectory(url.deletingLastPathComponent())
        defer {
            let error = errno
            SystemCall.close(directory)
            errno = error
        }
        return body(directory)
    }

    #if os(Windows)
    static func windowsHandle(_ descriptor: Int32) -> HANDLE? {
        HANDLE(bitPattern: _get_osfhandle(descriptor))
    }
    #endif
}
