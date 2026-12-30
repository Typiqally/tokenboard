import Foundation

/// What the file system says about a file, in the same terms on every system.
struct FileInformation: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case regular
        case directory
        case socket
        /// A link, a pipe, a device, or anything else that is never opened.
        case other
    }

    let kind: Kind
    /// Together these name one file for as long as it exists, whatever it is called.
    let device: UInt64
    let inode: FileNumber
    /// How many names the file has; 0 once the last one is removed while the file is still open.
    let linkCount: UInt64
    let size: Int64
    /// Disk space in use; 0 when it is too large to count.
    let allocatedSize: Int64
    let modificationSeconds: Int64
    let modificationNanoseconds: Int64
    /// POSIX permission bits. Windows has access lists instead, which its implementation reads as these bits.
    let permissions: UInt16
    let isOwnedByCurrentUser: Bool

    var modificationDate: Date {
        Date(
            timeIntervalSince1970: TimeInterval(modificationSeconds)
                + TimeInterval(modificationNanoseconds) / 1_000_000_000
        )
    }

    /// A regular file with a single name: one that cannot be changed under another path.
    var isUnsharedRegularFile: Bool { kind == .regular && linkCount == 1 }

    func isSameFile(as other: FileInformation) -> Bool {
        device == other.device && inode == other.inode
    }

    /// Whether this is the same file and nothing suggests that its content changed.
    func hasSameContent(as other: FileInformation) -> Bool {
        isSameFile(as: other)
            && size == other.size
            && modificationSeconds == other.modificationSeconds
            && modificationNanoseconds == other.modificationNanoseconds
    }

    /// `hasSameContent`, and who may use the file and under how many names did not change either.
    func isUnchanged(since other: FileInformation) -> Bool {
        hasSameContent(as: other)
            && kind == other.kind
            && permissions == other.permissions
            && isOwnedByCurrentUser == other.isOwnedByCurrentUser
            && linkCount == other.linkCount
    }
}

/// An inode number, or a Windows file ID, which is twice as long on ReFS.
struct FileNumber: Hashable, Sendable, CustomStringConvertible {
    let low: UInt64
    let high: UInt64

    init(_ low: UInt64, high: UInt64 = 0) {
        self.low = low
        self.high = high
    }

    var description: String { high == 0 ? "\(low)" : "\(high):\(low)" }
}

/// Who may use a file Tokenboard created: only its owner, in one of three ways.
enum OwnerAccess: UInt16, Sendable {
    case readOnly = 0o400
    case readWrite = 0o600
    case directory = 0o700
}
