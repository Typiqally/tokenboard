import CWindowsUI
import Foundation
import TokenboardCore

/// Start with Windows, as Windows keeps it: a line in the user's own list of programs to start, which its settings and
/// Task Manager show too.
@MainActor
package struct StartupEntry {
    package struct Failure: Error, LocalizedError {
        let code: Int32
        package var errorDescription: String? { "Windows did not save the change (error \(code))." }
    }

    private static let list = #"Software\Microsoft\Windows\CurrentVersion\Run"#
    /// Where Windows notes what the user turned off without removing it.
    private static let decisions = #"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"#

    private let name: String
    private let command: String

    /// - Parameter name: what Windows' settings call it.
    package init(executable: URL, name: String = "Tokenboard") {
        self.name = name
        command = "\"\(executable.nativePath)\" --background"
    }

    package var isEnabled: Bool {
        guard let text = tbw_registry_text(Self.list, name) else { return false }
        free(text)
        var decision = [UInt8](repeating: 0, count: 12)
        let length = tbw_registry_bytes(Self.decisions, name, &decision, Int32(decision.count))
        // Odd is off.
        return length < 1 || decision[0] & 1 == 0
    }

    package func setEnabled(_ isEnabled: Bool) throws {
        try check(tbw_registry_set_text(Self.list, name, isEnabled ? command : nil))
        // An earlier decision to turn it off would win over the new one.
        try check(tbw_registry_set_text(Self.decisions, name, nil))
    }

    /// Follows the program when it was installed somewhere else.
    package func refresh() {
        guard let text = tbw_registry_text(Self.list, name) else { return }
        defer { free(text) }
        if String(cString: text) != command { _ = tbw_registry_set_text(Self.list, name, command) }
    }

    private func check(_ code: Int32) throws {
        guard code == 0 else { throw Failure(code: code) }
    }
}
