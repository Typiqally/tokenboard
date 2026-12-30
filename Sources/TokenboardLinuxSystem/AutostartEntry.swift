import Foundation
import TokenboardCore

/// Start at Login, as the desktop's own list of programs to start keeps it: a file in `~/.config/autostart`.
package struct AutostartEntry: Sendable {
    private let file: URL
    private let executable: URL

    package init(executable: URL, configuration: URL = UserDirectories.configuration()) {
        self.executable = executable
        file = configuration.appending(path: "autostart/\(BuildInfo.bundleIdentifier).desktop")
    }

    package var isEnabled: Bool {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        // Desktops turn an entry off by marking it, and keep the file.
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        return !lines.contains("hidden=true") && !lines.contains("x-gnome-autostart-enabled=false")
    }

    package func setEnabled(_ enabled: Bool) throws {
        guard enabled else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file, options: .atomic)
    }

    private var contents: String {
        """
        [Desktop Entry]
        Type=Application
        Name=Tokenboard
        Icon=\(BuildInfo.bundleIdentifier)
        Exec=\(Self.quoted(executable.path)) --background
        X-GNOME-Autostart-enabled=true

        """
    }

    /// One argument in the specification's quoting, and with the escaping every value in such a file takes.
    static func quoted(_ argument: String) -> String {
        var quoted = ""
        for character in argument {
            if "\"`$\\".contains(character) { quoted.append("\\") }
            quoted.append(character)
            if character == "%" { quoted.append("%") }
        }
        return "\"" + quoted.replacing("\\", with: "\\\\") + "\""
    }
}
