#if !os(Windows)
import Foundation
#if os(Linux)
import CLinuxSupport
#endif

/// The file system calls the core relies on, with the same guarantees on every system. This is the POSIX version;
/// `SystemCall+Windows.swift` is the other.
///
/// Files are descriptors. A call that fails returns a negative value, or `nil`, and leaves the reason in `errno`.
/// Names are single path components, looked up in an open directory, so nothing between them and the file can be
/// swapped. No call follows a symbolic link in a name.
enum SystemCall {
    // MARK: - Opening

    /// Opens a file for reading and fails if any component of its absolute path, not only the last, is a symbolic
    /// link. Never blocks on a pipe.
    static func openWithoutSymbolicLinks(_ path: String) -> Int32 {
        let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK
        #if canImport(Darwin)
        return systemOpen(path, flags | O_NOFOLLOW_ANY)
        #else
        guard path.hasPrefix("/"), !path.utf8.contains(0) else {
            errno = EINVAL
            return -1
        }
        // Each component is opened relative to the directory already held, so no component can be swapped for a
        // link between being checked and being used.
        let components = path.split(separator: "/").map(String.init)
        let directoryFlags = tokenboard_open_path_flag() | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var directory = systemOpen("/", directoryFlags)
        guard directory >= 0 else { return -1 }
        for component in components.dropLast() {
            let next = openat(directory, component, directoryFlags)
            closePreservingError(directory)
            guard next >= 0 else { return -1 }
            directory = next
        }
        let descriptor = openat(directory, components.last ?? ".", flags | O_NOFOLLOW)
        closePreservingError(directory)
        return descriptor
        #endif
    }

    /// Opens a directory whose last component is not a symbolic link.
    static func openDirectory(_ path: String) -> Int32 {
        systemOpen(path, directoryFlags)
    }

    /// Opens a directory by the one path that names it: fails with `ELOOP` when `path` goes through a symbolic link.
    static func openCanonicalDirectory(_ path: String) -> Int32 {
        guard path.hasPrefix("/") else {
            errno = EINVAL
            return -1
        }
        let descriptor = openDirectory(path)
        guard descriptor >= 0 else { return -1 }
        guard currentPath(of: descriptor) == path else {
            systemClose(descriptor)
            errno = ELOOP
            return -1
        }
        return descriptor
    }

    static func openDirectory(_ name: String, in directory: Int32) -> Int32 {
        openat(directory, name, directoryFlags)
    }

    /// Never blocks on a pipe.
    static func openFile(_ name: String, in directory: Int32, forWriting: Bool = false) -> Int32 {
        openat(directory, name, (forWriting ? O_RDWR : O_RDONLY) | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    }

    /// Creates a file only its owner can read and write, open for both. Fails with `EEXIST` when the name is taken.
    static func createFile(_ name: String, in directory: Int32) -> Int32 {
        openat(
            directory, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            mode_t(OwnerAccess.readWrite.rawValue)
        )
    }

    /// Creates a directory only its owner can use. Fails with `EEXIST` when the name is taken.
    static func createDirectory(_ name: String, in directory: Int32) -> Int32 {
        mkdirat(directory, name, mode_t(OwnerAccess.directory.rawValue))
    }

    static func duplicate(_ descriptor: Int32) -> Int32 {
        fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
    }

    @discardableResult
    static func close(_ descriptor: Int32) -> Int32 {
        systemClose(descriptor)
    }

    // MARK: - Reading and writing

    static func read(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int, at offset: Int64) -> Int {
        pread(descriptor, buffer, count, off_t(offset))
    }

    static func write(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        systemWrite(descriptor, bytes, count)
    }

    static func write(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int, at offset: Int64) -> Int {
        pwrite(descriptor, bytes, count, off_t(offset))
    }

    /// Empties a file open for writing.
    static func truncate(_ descriptor: Int32) -> Int32 {
        ftruncate(descriptor, 0)
    }

    /// Puts a file's content, or a directory's entries, on disk.
    static func sync(_ descriptor: Int32) -> Int32 {
        fsync(descriptor)
    }

    // MARK: - Looking and changing

    static func information(of descriptor: Int32) -> FileInformation? {
        var status = stat()
        return fstat(descriptor, &status) == 0 ? FileInformation(status) : nil
    }

    static func information(of name: String, in directory: Int32) -> FileInformation? {
        var status = stat()
        return fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 ? FileInformation(status) : nil
    }

    static func information(atPath path: String) -> FileInformation? {
        var status = stat()
        return lstat(path, &status) == 0 ? FileInformation(status) : nil
    }

    static func setAccess(_ access: OwnerAccess, of descriptor: Int32) -> Int32 {
        fchmod(descriptor, mode_t(access.rawValue))
    }

    /// Removes a file's name. Whoever has the file open can go on reading it.
    static func remove(_ name: String, in directory: Int32) -> Int32 {
        unlinkat(directory, name, 0)
    }

    /// Atomically renames within one directory and replaces `newName`, also while that file is open.
    static func rename(in directory: Int32, from oldName: String, to newName: String) -> Int32 {
        renameat(directory, oldName, directory, newName)
    }

    /// Atomically renames within one directory; fails with `EEXIST` rather than replacing `newName`.
    static func renameExclusively(in directory: Int32, from oldName: String, to newName: String) -> Int32 {
        #if canImport(Darwin)
        renameatx_np(directory, oldName, directory, newName, UInt32(RENAME_EXCL))
        #else
        tokenboard_rename_exclusively(directory, oldName, newName)
        #endif
    }

    /// The names in a directory. Reading stops one past `maximum`, so a longer result means there are more.
    static func names(in directory: Int32, maximum: Int = .max - 1) -> [String]? {
        // A duplicate shares its position with the original, so it starts wherever the last listing ended.
        let duplicate = duplicate(directory)
        guard duplicate >= 0 else { return nil }
        guard lseek(duplicate, 0, SEEK_SET) >= 0, let stream = fdopendir(duplicate) else {
            closePreservingError(duplicate)
            return nil
        }
        defer { closedir(stream) }
        var names: [String] = []
        while names.count <= maximum, let entry = readdir(stream) {
            let name = DirectoryEntry.name(of: entry)
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    // MARK: - Paths

    /// The path the open `descriptor` has now, free of symbolic links. `nil` when the system cannot tell; a deleted
    /// file yields `nil` or a path that no longer names it.
    static func currentPath(of descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        #if canImport(Darwin)
        let result = buffer.withUnsafeMutableBufferPointer { fcntl(descriptor, F_GETPATH, $0.baseAddress!) }
        guard result == 0 else { return nil }
        #else
        // The final byte stays zero; a path that fills the buffer was cut short.
        let length = readlink("/proc/self/fd/\(descriptor)", &buffer, buffer.count - 1)
        guard length >= 0, length < buffer.count - 1 else { return nil }
        #endif
        return buffer.withUnsafeBytes { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The path with every link resolved; `nil` when it leads nowhere.
    static func resolvedPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Resolves the links macOS itself keeps at `/var` and `/tmp`, so a path under them can be opened without
    /// following links. Other systems have none.
    static func resolvingSystemLinks(_ url: URL) -> URL {
        #if canImport(Darwin)
        let path = url.path
        if path == "/var" || path.hasPrefix("/var/")
            || path == "/tmp" || path.hasPrefix("/tmp/") {
            return URL(fileURLWithPath: "/private" + path)
        }
        #endif
        return url
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    private static func closePreservingError(_ descriptor: Int32) {
        let error = errno
        systemClose(descriptor)
        errno = error
    }
}

private extension FileInformation {
    init(_ status: stat) {
        kind = switch status.st_mode & S_IFMT {
        case S_IFREG: .regular
        case S_IFDIR: .directory
        case S_IFSOCK: .socket
        default: .other
        }
        device = UInt64(status.st_dev)
        inode = FileNumber(UInt64(status.st_ino))
        linkCount = UInt64(status.st_nlink)
        size = Int64(status.st_size)
        let (allocated, overflowed) = Int64(status.st_blocks).multipliedReportingOverflow(by: 512)
        allocatedSize = overflowed ? 0 : allocated
        #if canImport(Darwin)
        let modified = status.st_mtimespec
        #else
        let modified = status.st_mtim
        #endif
        modificationSeconds = Int64(modified.tv_sec)
        modificationNanoseconds = Int64(modified.tv_nsec)
        permissions = UInt16(status.st_mode & 0o7777)
        isOwnedByCurrentUser = status.st_uid == geteuid()
    }
}

// At file scope the plain names mean the C functions on every platform.
private func systemOpen(_ path: String, _ flags: Int32) -> Int32 { open(path, flags) }
@discardableResult
private func systemClose(_ descriptor: Int32) -> Int32 { close(descriptor) }
private func systemWrite(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    write(descriptor, bytes, count)
}
#endif
