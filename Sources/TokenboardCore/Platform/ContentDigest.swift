import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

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
