import Foundation

enum RetainedSourceFileError: Error, Equatable {
    case unsafeSource
    case invalidReadBounds
    case shortRead
}

final class RetainedSourceFile: @unchecked Sendable {
    let url: URL
    let descriptor: Int32
    let size: Int64
    let modificationTime: Date

    init(url: URL) throws {
        let descriptor = SystemCall.openWithoutSymbolicLinks(url.path)
        guard descriptor >= 0 else { throw RetainedSourceFileError.unsafeSource }
        guard let information = SystemCall.information(of: descriptor),
              information.isUnsharedRegularFile,
              information.size >= 0 else {
            SystemCall.close(descriptor)
            throw RetainedSourceFileError.unsafeSource
        }
        self.url = url
        self.descriptor = descriptor
        size = information.size
        modificationTime = information.modificationDate
    }

    deinit {
        SystemCall.close(descriptor)
    }

    func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, offset <= size else {
            throw RetainedSourceFileError.invalidReadBounds
        }
        let boundedCount = min(count, Int(size - offset))
        guard boundedCount > 0 else { return Data() }
        var data = Data(count: boundedCount)
        var total = 0
        try data.withUnsafeMutableBytes { bytes in
            while total < boundedCount {
                let result = SystemCall.read(
                    descriptor,
                    bytes.baseAddress!.advanced(by: total),
                    boundedCount - total,
                    at: offset + Int64(total)
                )
                guard result > 0 else {
                    if result < 0, errno == EINTR { continue }
                    throw RetainedSourceFileError.shortRead
                }
                total += result
            }
        }
        return data
    }
}
