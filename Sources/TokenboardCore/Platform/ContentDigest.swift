import Foundation
#if os(Windows)
import CWindowsSupport
#elseif canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

#if os(Windows)
/// SHA-256 as lowercase hexadecimal, computed by Windows itself.
struct ContentDigest {
    /// Safe to pass between threads: it only changes while one value alone holds it.
    private final class State: @unchecked Sendable {
        let hash: OpaquePointer

        /// Fails only when Windows has no memory left, as any allocation in Swift would.
        init(_ hash: OpaquePointer?) {
            guard let hash else { fatalError("Windows cannot compute SHA-256") }
            self.hash = hash
        }

        deinit { tokenboard_sha256_free(hash) }
    }

    private var state = State(tokenboard_sha256_create())

    static func hex(of data: Data) -> String {
        var digest = ContentDigest()
        digest.update(data)
        return digest.hexDigest()
    }

    mutating func update(_ data: Data) {
        // A copy of this value shares the state until one of the two goes on.
        if !isKnownUniquelyReferenced(&state) { state = State(tokenboard_sha256_copy(state.hash)) }
        data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            precondition(tokenboard_sha256_update(state.hash, start, bytes.count) == 0)
        }
    }

    func hexDigest() -> String {
        // Finishing ends a hash, and this one may still be updated.
        let final = State(tokenboard_sha256_copy(state.hash))
        var digest = [UInt8](repeating: 0, count: 32)
        precondition(tokenboard_sha256_finish(final.hash, &digest) == 0)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
#else
/// SHA-256 as lowercase hexadecimal: CryptoKit on macOS, the same API from swift-crypto on Linux.
struct ContentDigest {
    private var hasher = SHA256()

    static func hex(of data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    mutating func update(_ data: Data) {
        hasher.update(data: data)
    }

    func hexDigest() -> String {
        Self.hex(hasher.finalize())
    }

    private static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
#endif
