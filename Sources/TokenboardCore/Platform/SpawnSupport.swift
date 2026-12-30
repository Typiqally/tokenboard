#if !os(Windows)
import Foundation

/// `posix_spawn` details that differ between macOS and Linux.
enum SpawnSupport {
    #if canImport(Darwin)
    typealias FileActions = posix_spawn_file_actions_t?
    typealias Attributes = posix_spawnattr_t?

    static func makeFileActions() -> FileActions { nil }
    static func makeAttributes() -> Attributes { nil }

    /// Makes the child close every descriptor no file action set up.
    static let closeOtherDescriptorsFlag = POSIX_SPAWN_CLOEXEC_DEFAULT
    static func addCloseOtherDescriptors(_ actions: inout FileActions) -> Int32 { 0 }
    #else
    typealias FileActions = posix_spawn_file_actions_t
    typealias Attributes = posix_spawnattr_t

    static func makeFileActions() -> FileActions { FileActions() }
    static func makeAttributes() -> Attributes { Attributes() }

    static let closeOtherDescriptorsFlag: Int32 = 0
    /// Must be the last action: it closes everything above standard error, the pipe's original end included.
    static func addCloseOtherDescriptors(_ actions: inout FileActions) -> Int32 {
        posix_spawn_file_actions_addclosefrom_np(&actions, STDERR_FILENO + 1)
    }
    #endif
}
#endif
