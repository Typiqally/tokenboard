#if canImport(os)
import os

typealias CoreLogger = Logger
#else
import Foundation

/// The part of `os.Logger` the core uses, written to standard error, which systemd's journal collects for a service.
/// Interpolated values are private unless marked public, as they are on macOS.
struct CoreLogger: Sendable {
    let subsystem: String
    let category: String

    func info(_ message: Message) { write("info", message) }
    func notice(_ message: Message) { write("notice", message) }
    func warning(_ message: Message) { write("warning", message) }
    func error(_ message: Message) { write("error", message) }

    private func write(_ level: String, _ message: Message) {
        FileHandle.standardError.write(Data("[\(subsystem):\(category)] \(level): \(message.text)\n".utf8))
    }

    enum Privacy {
        case `public`
        case `private`
    }

    struct Message: ExpressibleByStringInterpolation {
        let text: String

        init(stringLiteral value: String) { text = value }
        init(stringInterpolation: Interpolation) { text = stringInterpolation.text }

        struct Interpolation: StringInterpolationProtocol {
            fileprivate var text = ""

            init(literalCapacity: Int, interpolationCount: Int) { text.reserveCapacity(literalCapacity) }

            mutating func appendLiteral(_ literal: String) { text += literal }

            mutating func appendInterpolation<Value>(_ value: Value, privacy: Privacy = .private) {
                text += privacy == .public ? String(describing: value) : "<private>"
            }
        }
    }
}
#endif
