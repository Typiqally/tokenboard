import Foundation
#if os(Linux)
import CLinuxSupport
#endif

/// File system calls whose name or form differs between macOS and Linux, or whose plain name a method would shadow.
/// Like the calls they wrap, they return a negative value (or `nil`) and leave the reason in `errno`.
enum SystemCall {
    static func open(_ path: String, _ flags: Int32) -> Int32 {
        systemOpen(path, flags)
    }

    @discardableResult
    static func close(_ descriptor: Int32) -> Int32 {
        systemClose(descriptor)
    }

    static func write(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        systemWrite(descriptor, bytes, count)
    }

    static func sync(_ descriptor: Int32) -> Int32 {
        systemSync(descriptor)
    }

    /// Opens an absolute path and fails if any component of it, not only the last, is a symbolic link.
    static func openWithoutSymbolicLinks(_ path: String, _ flags: Int32) -> Int32 {
        #if canImport(Darwin)
        systemOpen(path, flags | O_NOFOLLOW_ANY)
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

    /// Atomically renames within one directory; fails with `EEXIST` rather than replacing `newName`.
    static func renameExclusively(in directory: Int32, from oldName: String, to newName: String) -> Int32 {
        #if canImport(Darwin)
        renameatx_np(directory, oldName, directory, newName, UInt32(RENAME_EXCL))
        #else
        tokenboard_rename_exclusively(directory, oldName, newName)
        #endif
    }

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

    #if !canImport(Darwin)
    private static func closePreservingError(_ descriptor: Int32) {
        let error = errno
        systemClose(descriptor)
        errno = error
    }
    #endif
}

extension stat {
    /// `st_mtimespec` on macOS, `st_mtim` on Linux.
    var modificationTime: timespec {
        #if canImport(Darwin)
        st_mtimespec
        #else
        st_mtim
        #endif
    }
}

// At file scope the plain names mean the C functions on every platform.
private func systemOpen(_ path: String, _ flags: Int32) -> Int32 { open(path, flags) }
@discardableResult
private func systemClose(_ descriptor: Int32) -> Int32 { close(descriptor) }
private func systemWrite(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    write(descriptor, bytes, count)
}
private func systemSync(_ descriptor: Int32) -> Int32 { fsync(descriptor) }
