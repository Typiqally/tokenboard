import CGtk
import Foundation
import TokenboardAppLogic
import TokenboardCore
import TokenboardLinuxSystem

/// Questions and the folder picker, over the window. None of them blocks: a loop inside a task would hold up every
/// other task on the main actor.
@MainActor
final class Dialogs: AppSourcePicking {
    /// What the dialogs stand on.
    var parent: Widget?
    /// While one is open the window under it stays.
    var isOpen: Bool { openCount > 0 }
    private var openCount = 0
    /// Ends what is open when the app quits.
    private var cancellable = g_cancellable_new()!

    /// Later ones end at once too, until `goOn`.
    func cancelAll() { g_cancellable_cancel(cancellable) }

    /// The app stays after all.
    func goOn() {
        // What it ended may still hold the old one.
        g_object_unref(gpointer(cancellable))
        cancellable = g_cancellable_new()
    }

    /// - Parameter answers: from left to right; the first is what Escape gives.
    /// - Returns: the chosen answer's place, or `nil` when the dialog was dismissed.
    func ask(_ title: String, _ message: String, answers: [String], preferred: Int) async -> Int? {
        openCount += 1
        defer { openCount -= 1 }
        return await withCheckedContinuation { continuation in
            let dialog = tb_alert_new(title, message)!
            defer { g_object_unref(gpointer(dialog)) }
            var labels: [UnsafePointer<CChar>?] = answers.map { UnsafePointer(strdup($0)) } + [nil]
            defer { labels.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
            gtk_alert_dialog_set_buttons(dialog, &labels)
            gtk_alert_dialog_set_cancel_button(dialog, 0)
            gtk_alert_dialog_set_default_button(dialog, gint(preferred))
            gtk_alert_dialog_choose(dialog, parent.flatMap(tb_window), cancellable, { source, result, data in
                var error: UnsafeMutablePointer<GError>?
                let answer = gtk_alert_dialog_choose_finish(OpaquePointer(source), result, &error)
                let dismissed = error != nil
                g_clear_error(&error)
                Unmanaged<Answer<Int?>>.fromOpaque(data!).takeRetainedValue().give(dismissed ? nil : Int(answer))
            }, Unmanaged.passRetained(Answer(continuation)).toOpaque())
        }
    }

    func tell(_ title: String, _ message: String) {
        Task { _ = await ask(title, message, answers: ["OK"], preferred: 0) }
    }

    /// Starts in the folder where the tool keeps its logs.
    func select(provider: Provider) async throws -> URL? {
        let home = UserDirectories.home()
        let suggested = home.appending(path: provider.defaultLogDirectory, directoryHint: .isDirectory)
        let start = FileManager.default.fileExists(atPath: suggested.path) ? suggested : home
        openCount += 1
        defer { openCount -= 1 }
        let path: String? = await withCheckedContinuation { continuation in
            let dialog = gtk_file_dialog_new()!
            defer { g_object_unref(gpointer(dialog)) }
            gtk_file_dialog_set_title(dialog, "Choose the \(provider.displayName) Log Folder")
            gtk_file_dialog_set_accept_label(dialog, "Read This Folder")
            let folder = g_file_new_for_path(start.path)
            defer { g_object_unref(gpointer(folder)) }
            gtk_file_dialog_set_initial_folder(dialog, folder)
            gtk_file_dialog_select_folder(dialog, parent.flatMap(tb_window), cancellable, { source, result, data in
                let answer = Unmanaged<Answer<String?>>.fromOpaque(data!).takeRetainedValue()
                guard let file = gtk_file_dialog_select_folder_finish(OpaquePointer(source), result, nil) else {
                    return answer.give(nil)
                }
                defer { g_object_unref(gpointer(file)) }
                let path = g_file_get_path(file)
                defer { g_free(path) }
                answer.give(path.map { String(cString: $0) })
            }, Unmanaged.passRetained(Answer(continuation)).toOpaque())
        }
        return path.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
    }

    func showAbout(version: String) {
        let about = gtk_about_dialog_new()!
        let dialog = tb_about_dialog(about)
        gtk_about_dialog_set_program_name(dialog, "Tokenboard")
        gtk_about_dialog_set_version(dialog, version)
        gtk_about_dialog_set_logo_icon_name(dialog, BuildInfo.bundleIdentifier)
        gtk_about_dialog_set_comments(dialog, "Your AI coding day, read from the logs on this computer")
        gtk_about_dialog_set_copyright(dialog, "© 2026 Tokenboard contributors")
        gtk_about_dialog_set_website(dialog, "https://github.com/Typiqally/tokenboard")
        gtk_about_dialog_set_website_label(dialog, "Tokenboard on GitHub")
        gtk_window_set_transient_for(tb_window(about), parent.flatMap(tb_window))
        gtk_window_set_modal(tb_window(about), 1)
        openCount += 1
        about.on("destroy") { [weak self] in self?.openCount -= 1 }
        gtk_window_present(tb_window(about))
    }
}

private final class Answer<Value: Sendable> {
    private let continuation: CheckedContinuation<Value, Never>

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func give(_ value: Value) { continuation.resume(returning: value) }
}

@MainActor
final class DisplayClipboard: AppPlainTextCopying {
    func replace(with value: String) -> Bool {
        guard let display = gdk_display_get_default() else { return false }
        gdk_clipboard_set_text(gdk_display_get_clipboard(display), value)
        return true
    }
}
