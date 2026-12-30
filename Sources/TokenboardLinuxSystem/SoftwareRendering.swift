import CGtk
import Foundation

/// Keeps the graphics driver out of the app. GTK otherwise loads it at the start, window or not, which takes three
/// times the memory of everything else and a thread for every processor; a small window that rarely changes is drawn
/// as quickly without it.
package enum SoftwareRendering {
    /// What was set here, and so must not reach the programs the app starts.
    @MainActor private(set) static var variables: [String] = []

    /// Call before GTK starts. What the user set themself stays.
    @MainActor
    package static func use() {
        // GTK 4.16 moved the switches to a variable of their own.
        let switches = gtk_get_minor_version() < 16
            ? ("GDK_DEBUG", "gl-disable,vulkan-disable")
            : ("GDK_DISABLE", "gl,vulkan")
        for (name, value) in [("GSK_RENDERER", "cairo"), switches] where getenv(name) == nil {
            setenv(name, value, 1)
            variables.append(name)
        }
    }
}
