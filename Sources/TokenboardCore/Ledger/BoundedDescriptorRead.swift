import Foundation

enum BoundedDescriptorReadError: Error, Equatable {
    case invalidByteCount
    case shortRead
    case grew
    case readFailed(Int32)
}

enum BoundedDescriptorRead {
    private static let chunkSize = 64 * 1_024

    static func digest(descriptor: Int32, exactByteCount: Int64) throws -> String {
        var hasher = ContentDigest()
        try consume(descriptor: descriptor, exactByteCount: exactByteCount) { bytes in
            hasher.update(bytes)
        }
        return hasher.hexDigest()
    }

    static func consume(
        descriptor: Int32,
        exactByteCount: Int64,
        body: (Data) throws -> Void
    ) throws {
        guard exactByteCount >= 0 else {
            throw BoundedDescriptorReadError.invalidByteCount
        }
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var offset: Int64 = 0
        while offset < exactByteCount {
            let remaining = exactByteCount - offset
            let requested = min(buffer.count, Int(remaining))
            let count = SystemCall.read(descriptor, &buffer, requested, at: offset)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                if count == 0 { throw BoundedDescriptorReadError.shortRead }
                throw BoundedDescriptorReadError.readFailed(errno)
            }
            try body(Data(buffer[0..<count]))
            offset += Int64(count)
        }

        var probe: UInt8 = 0
        while true {
            let count = SystemCall.read(descriptor, &probe, 1, at: exactByteCount)
            if count < 0, errno == EINTR { continue }
            if count > 0 { throw BoundedDescriptorReadError.grew }
            if count == 0 { return }
            throw BoundedDescriptorReadError.readFailed(errno)
        }
    }
}
