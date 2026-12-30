import CGtk
import Foundation
import TokenboardAppLogic

/// Shows files selected in the desktop's file manager; without one that can, opens their folder.
@MainActor
package final class FileRevealer: AppLocalDataRevealing {
    private let bus: DBusConnection?

    package init(bus: DBusConnection?) {
        self.bus = bus
    }

    package func reveal(_ urls: [URL]) {
        Task {
            let service = "org.freedesktop.FileManager1"
            let shown = try? await bus?.call(service, "/org/freedesktop/FileManager1", service, "ShowItems", .tuple([
                .strings(urls.map(\.absoluteString)), .string(""),
            ]))
            guard shown == nil, let folder = urls.first?.deletingLastPathComponent() else { return }
            Self.open(folder)
        }
    }

    /// Opens an address or a folder in the program the user chose for it.
    package static func open(_ url: URL) {
        let context = g_app_launch_context_new()
        defer { g_object_unref(gpointer(context)) }
        for variable in SoftwareRendering.variables { g_app_launch_context_unsetenv(context, variable) }
        g_app_info_launch_default_for_uri_async(url.absoluteString, context, nil, nil, nil)
    }
}
