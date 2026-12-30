#if os(Windows)

/// Text as Windows takes and gives it: UTF-16, paths with backslashes.
enum WindowsText {
    /// `path` with backslashes, for a C call.
    static func withNativePath<Result>(_ path: String, _ body: (UnsafePointer<UInt16>) -> Result) -> Result {
        path.replacing("/", with: "\\").withCString(encodedAs: UTF16.self, body)
    }

    static func string(_ start: UnsafePointer<UInt16>?, count: Int) -> String {
        String(decoding: UnsafeBufferPointer(start: start, count: count), as: UTF16.self)
    }

    /// Reads a path from a call that returns its length, or the capacity it needs when the buffer is too small.
    static func path(_ read: (UnsafeMutablePointer<UInt16>, UInt32) -> Int32) -> String? {
        var capacity = 300
        while true {
            var buffer = [UInt16](repeating: 0, count: capacity)
            let length = Int(read(&buffer, UInt32(capacity)))
            guard length > 0 else { return nil }
            guard length >= capacity else { return plainPath(string(buffer, count: length)) }
            capacity = length + 1
        }
    }

    /// The path without the prefix that marks it as complete, the way `URL.path` writes it.
    private static func plainPath(_ path: String) -> String {
        let server = "\\\\?\\UNC\\", prefix = "\\\\?\\"
        let plain = path.hasPrefix(server) ? "\\\\" + path.dropFirst(server.count)
            : path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        return WindowsPath.normalized(plain)
    }
}
#endif
