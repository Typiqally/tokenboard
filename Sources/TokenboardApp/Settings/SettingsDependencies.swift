import AppKit
import Foundation
import TokenboardAppLogic

@MainActor
final class GeneralPasteboardTextCopier: AppPlainTextCopying {
    @discardableResult
    func replace(with value: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(value, forType: .string)
    }
}

@MainActor
final class WorkspaceLocalDataRevealer: AppLocalDataRevealing {
    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}
