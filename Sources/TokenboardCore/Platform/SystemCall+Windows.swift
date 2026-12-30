#if os(Windows)
import CWindowsSupport
import Foundation

/// The file system calls the core relies on, with the guarantees `SystemCall.swift` describes. Descriptors are those
/// of the C runtime; the work is in `CWindowsSupport`.
enum SystemCall {
    // MARK: - Opening

    static func openWithoutSymbolicLinks(_ path: String) -> Int32 {
        withPath(path) { tokenboard_open_file_path($0) }
    }

    static func openDirectory(_ path: String) -> Int32 {
        withPath(path) { tokenboard_open_directory_path($0, 1) }
    }

    /// Letter case and short names (`RUNNER~1`) are two more ways to write one path here; neither can lead elsewhere,
    /// so only links are refused.
    static func openCanonicalDirectory(_ path: String) -> Int32 {
        withPath(path) { tokenboard_open_directory_path($0, 0) }
    }

    static func openDirectory(_ name: String, in directory: Int32) -> Int32 {
        withName(name) { tokenboard_open_directory(directory, $0) }
    }

    static func openFile(_ name: String, in directory: Int32, forWriting: Bool = false) -> Int32 {
        withName(name) { tokenboard_open_file(directory, $0, forWriting ? 1 : 0) }
    }

    static func createFile(_ name: String, in directory: Int32) -> Int32 {
        withName(name) { tokenboard_create_file(directory, $0) }
    }

    static func createDirectory(_ name: String, in directory: Int32) -> Int32 {
        withName(name) { tokenboard_create_directory(directory, $0) }
    }

    static func duplicate(_ descriptor: Int32) -> Int32 {
        tokenboard_duplicate(descriptor)
    }

    @discardableResult
    static func close(_ descriptor: Int32) -> Int32 {
        tokenboard_close(descriptor)
    }

    // MARK: - Reading and writing

    static func read(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int, at offset: Int64) -> Int {
        tokenboard_read(descriptor, buffer, count, offset)
    }

    static func write(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        tokenboard_write(descriptor, bytes, count, -1)
    }

    static func write(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int, at offset: Int64) -> Int {
        tokenboard_write(descriptor, bytes, count, offset)
    }

    static func truncate(_ descriptor: Int32) -> Int32 {
        tokenboard_truncate(descriptor)
    }

    static func sync(_ descriptor: Int32) -> Int32 {
        tokenboard_sync(descriptor)
    }

    // MARK: - Looking and changing

    static func information(of descriptor: Int32) -> FileInformation? {
        var information = tokenboard_file_information()
        return tokenboard_information(descriptor, &information) == 0 ? FileInformation(information) : nil
    }

    static func information(of name: String, in directory: Int32) -> FileInformation? {
        var information = tokenboard_file_information()
        let result = withName(name) { tokenboard_information_of_name(directory, $0, &information) }
        return result == 0 ? FileInformation(information) : nil
    }

    static func information(atPath path: String) -> FileInformation? {
        var information = tokenboard_file_information()
        let result = withPath(path) { tokenboard_information_of_path($0, &information) }
        return result == 0 ? FileInformation(information) : nil
    }

    static func setAccess(_ access: OwnerAccess, of descriptor: Int32) -> Int32 {
        tokenboard_make_private(descriptor, access == .directory ? 1 : 0, access == .readOnly ? 1 : 0)
    }

    static func remove(_ name: String, in directory: Int32) -> Int32 {
        withName(name) { tokenboard_remove(directory, $0) }
    }

    static func rename(in directory: Int32, from oldName: String, to newName: String) -> Int32 {
        withName(oldName) { old in withName(newName) { tokenboard_rename(directory, old, $0, 1) } }
    }

    static func renameExclusively(in directory: Int32, from oldName: String, to newName: String) -> Int32 {
        withName(oldName) { old in withName(newName) { tokenboard_rename(directory, old, $0, 0) } }
    }

    static func names(in directory: Int32, maximum: Int = .max - 1) -> [String]? {
        final class Listing {
            var names: [String] = []
            let maximum: Int
            init(maximum: Int) { self.maximum = maximum }
        }
        let listing = Listing(maximum: maximum)
        let result = tokenboard_list(directory, { context, name, length in
            let listing = Unmanaged<Listing>.fromOpaque(context!).takeUnretainedValue()
            listing.names.append(WindowsText.string(name, count: length))
            return listing.names.count <= listing.maximum ? 1 : 0
        }, Unmanaged.passUnretained(listing).toOpaque())
        return result == 0 ? listing.names : nil
    }

    // MARK: - Paths

    static func currentPath(of descriptor: Int32) -> String? {
        WindowsText.path { tokenboard_current_path(descriptor, $0, $1) }
    }

    /// The path with every link resolved, written as the disk has it.
    static func resolvedPath(_ path: String) -> String? {
        guard LocalPath.isAbsolute(path), !path.utf8.contains(0) else { return nil }
        return WindowsText.withNativePath(path) { native in
            WindowsText.path { tokenboard_resolved_path(native, $0, $1) }
        }
    }

    /// Windows keeps no links of its own on the way to a user's files.
    static func resolvingSystemLinks(_ url: URL) -> URL { url }

    private static func withPath(_ path: String, _ body: (UnsafePointer<UInt16>) -> Int32) -> Int32 {
        guard isUsable(path) else {
            errno = EINVAL
            return -1
        }
        return WindowsText.withNativePath(path, body)
    }

    /// Windows itself would complete a relative path and drop `.` and `..`, but not in the form used for long paths.
    private static func isUsable(_ path: String) -> Bool {
        LocalPath.isAbsolute(path) && !path.utf8.contains(0)
            && !path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains { $0 == "." || $0 == ".." }
    }

    private static func withName(_ name: String, _ body: (UnsafePointer<UInt16>) -> Int32) -> Int32 {
        guard LocalPath.isSingleComponent(name) else {
            errno = EINVAL
            return -1
        }
        return name.withCString(encodedAs: UTF16.self, body)
    }
}

private extension FileInformation {
    init(_ information: tokenboard_file_information) {
        kind = switch information.kind {
        case tokenboard_file_kind_regular: .regular
        case tokenboard_file_kind_directory: .directory
        default: .other
        }
        device = information.device
        inode = FileNumber(information.file_id_low, high: information.file_id_high)
        linkCount = information.link_count
        size = information.size
        allocatedSize = information.allocated_size
        // From 100 ns since 1601 to seconds since 1970.
        let sinceEpoch = information.modified - 116_444_736_000_000_000
        let (seconds, remainder) = sinceEpoch.quotientAndRemainder(dividingBy: 10_000_000)
        modificationSeconds = remainder < 0 ? seconds - 1 : seconds
        modificationNanoseconds = (remainder < 0 ? remainder + 10_000_000 : remainder) * 100
        let ownerAccess: OwnerAccess = information.kind == tokenboard_file_kind_directory ? .directory
            : information.is_read_only != 0 ? .readOnly : .readWrite
        // What an access list allows others in detail does not matter here; that it lets them in does.
        permissions = ownerAccess.rawValue | (information.is_open_to_others != 0 ? ownerAccess.rawValue >> 3 : 0)
            | (information.is_open_to_others != 0 ? ownerAccess.rawValue >> 6 : 0)
        isOwnedByCurrentUser = information.is_owned_by_user != 0
    }
}
#endif
