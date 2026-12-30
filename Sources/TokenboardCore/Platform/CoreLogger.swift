#if canImport(os)
import os

package typealias CoreLogger = Logger
#else
import Foundation
#if os(Windows)
import WinSDK
#endif

/// The part of `os.Logger` the core uses, written to standard error, which systemd's journal collects for a service. A
/// Windows app started from the Start menu has none, so there it also goes where debuggers and DebugView look.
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
        let line = "[\(subsystem):\(category)] \(level): \(message.text)\n"
        #if os(Windows)
        line.withCString(encodedAs: UTF16.self, OutputDebugStringW)
        #endif
        // The other `write` ends the program when nobody can receive the line.
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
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
