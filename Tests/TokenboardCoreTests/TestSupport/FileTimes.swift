import Foundation

extension stat {
    /// `st_atimespec` on macOS, `st_atim` on Linux.
    var accessTime: timespec {
        #if canImport(Darwin)
        st_atimespec
        #else
        st_atim
        #endif
    }
}
