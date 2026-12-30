import Foundation

/// How a path is written, which differs between systems. Paths are kept as `URL.path` gives them: with `/` between
/// components everywhere, so a Windows path reads `C:/Users/me`, or `//server/share` on another computer.
package enum LocalPath {
    /// Whether the path starts at a root instead of the current directory. On Windows `/folder` does not: it depends
    /// on the current drive.
    package static func isAbsolute(_ path: String) -> Bool {
        #if os(Windows)
        WindowsPath.isAbsolute(path)
        #else
        path.hasPrefix("/")
        #endif
    }

    /// Whether `name` is one name in a directory, and nothing that would lead elsewhere.
    static func isSingleComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else { return false }
        #if os(Windows)
        // A colon would name a hidden stream of the file instead of the file.
        return !name.contains("\\") && !name.contains(":")
        #else
        return true
        #endif
    }

    /// `directory` or something below it. Both are absolute and free of `.` and `..`.
    static func isInside(_ path: String, _ directory: String) -> Bool {
        #if os(Windows)
        let path = path.lowercased(), directory = directory.lowercased()
        #endif
        return path == directory || path.hasPrefix(directory.hasSuffix("/") ? directory : directory + "/")
    }

    /// The path as SQLite reads it in a `file:` name. `path` must already be percent-encoded.
    static func sqliteFileURI(_ path: String) -> String {
        #if os(Windows)
        // A drive needs an empty host and a slash before it, and a server must not be taken for a host.
        return path.hasPrefix("//") ? "file://" + path : "file:///" + path
        #else
        return "file:" + path
        #endif
    }
}

/// Windows paths as text. Not only for Windows: a log names the folder its session ran in, wherever it is read.
enum WindowsPath {
    /// `C:\folder` or `\\server\share`, with either slash.
    package static func isAbsolute(_ path: String) -> Bool {
        hasDrive(path) || isOnServer(path)
    }

    /// The same path with `/` between components and a capital drive letter, which programs write either way.
    static func normalized(_ path: String) -> String {
        let path = path.replacing("\\", with: "/")
        return hasDrive(path) ? path.prefix(1).uppercased() + path.dropFirst() : path
    }

    static func hasDrive(_ path: String) -> Bool {
        let start = Array(path.utf8.prefix(3))
        guard start.count == 3, start[1] == UInt8(ascii: ":") else { return false }
        let letter = start[0] | 0x20
        return letter >= UInt8(ascii: "a") && letter <= UInt8(ascii: "z") && isSlash(start[2])
    }

    static func isOnServer(_ path: String) -> Bool {
        let start = Array(path.utf8.prefix(3))
        return start.count == 3 && isSlash(start[0]) && start[0] == start[1] && !isSlash(start[2])
    }

    private static func isSlash(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "\\") || byte == UInt8(ascii: "/")
    }
}
