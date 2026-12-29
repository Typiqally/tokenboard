#if canImport(os)
import os

package typealias CoreLogger = Logger
#else
import Foundation

/// The part of `os.Logger` the core uses, written to standard error, which systemd's journal collects for a service.
/// Interpolated values are private unless marked public, as they are on macOS.
package struct CoreLogger: Sendable {
    package let subsystem: String
    package let category: String

    package init(subsystem: String, category: String) {
        self.subsystem = subsystem
        self.category = category
    }

    package func info(_ message: Message) { write("info", message) }
    package func notice(_ message: Message) { write("notice", message) }
    package func warning(_ message: Message) { write("warning", message) }
    package func error(_ message: Message) { write("error", message) }

    private func write(_ level: String, _ message: Message) {
        FileHandle.standardError.write(Data("[\(subsystem):\(category)] \(level): \(message.text)\n".utf8))
    }

    package enum Privacy {
        case `public`
        case `private`
    }

    package struct Message: ExpressibleByStringInterpolation {
        package let text: String

        package init(stringLiteral value: String) { text = value }
        package init(stringInterpolation: Interpolation) { text = stringInterpolation.text }

        package struct Interpolation: StringInterpolationProtocol {
            fileprivate var text = ""

            package init(literalCapacity: Int, interpolationCount: Int) { text.reserveCapacity(literalCapacity) }

            package mutating func appendLiteral(_ literal: String) { text += literal }

            package mutating func appendInterpolation<Value>(_ value: Value, privacy: Privacy = .private) {
                text += privacy == .public ? String(describing: value) : "<private>"
            }
        }
    }
}
#endif
