import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore

/// File Explorer, the browser and Windows' settings.
@MainActor
package final class Desktop: AppLocalDataRevealing {
    private static let logger = CoreLogger(subsystem: BuildInfo.bundleIdentifier, category: "desktop")

    package init() {}

    /// Shows files selected in their folder.
    package func reveal(_ urls: [URL]) {
        let paths = urls.filter { FileManager.default.fileExists(atPath: $0.path) }.map { $0.nativePath.copiedForC() }
        defer { paths.forEach { $0.deallocate() } }
        var pointers = paths.map { Optional(UnsafePointer<CChar>($0)) }
        guard !pointers.isEmpty, tbw_reveal(&pointers, pointers.count) == 0 else {
            return Self.logger.error("File Explorer did not open")
        }
    }

    package func open(_ url: URL) {
        if tbw_open(url.absoluteString) != 0 { Self.logger.error("No program opened the page") }
    }

    package func openNotificationSettings() { _ = tbw_open("ms-settings:notifications") }
}

@MainActor
package final class Clipboard: AppPlainTextCopying {
    package init() {}

    package func replace(with value: String) -> Bool { tbw_copy_text(value) == 0 }
}
