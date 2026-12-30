import Foundation
#if canImport(Security)
import Security
#elseif os(Windows)
import CWindowsSupport
#endif

enum SecureRandom {
    /// Fills `bytes` from the system's cryptographic generator. Returns 0, or the system's error code.
    static func fill(_ bytes: inout [UInt8]) -> Int32 {
        #if canImport(Security)
        SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        #elseif os(Windows)
        tokenboard_random(&bytes, bytes.count)
        #else
        // getentropy refuses more than 256 bytes at once.
        precondition(bytes.count <= 256)
        return getentropy(&bytes, bytes.count) == 0 ? 0 : errno
        #endif
    }
}
