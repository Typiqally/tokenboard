import CGtk
import Foundation
import TokenboardAppLogic
import TokenboardCore

/// What happens to the computer while the app runs: a new day, another time zone, waking up, and Discord starting or
/// ending. One timer, set for the next midnight, and otherwise only events.
@MainActor
package final class SystemEvents {
    /// The day or the time zone may have changed.
    package var onCalendarChange: (@MainActor () -> Void)?
    package var onWake: (@MainActor () -> Void)?
    /// Whether Discord can be reached.
    package var onDiscordChange: (@MainActor (Bool) -> Void)?

    private let now: () -> Date
    private var midnight: MainLoop.Timer?
    private var discordFolders: [UnsafeMutablePointer<GFileMonitor>] = []

    package init(systemBus: DBusConnection?, runtimeFolder: String?, now: @escaping () -> Date = Date.init) {
        self.now = now
        scheduleMidnight()
        systemBus?.subscribe(
            to: "PrepareForSleep", interface: "org.freedesktop.login1.Manager", from: "org.freedesktop.login1"
        ) { [weak self] arguments in
            // `true` before sleeping, `false` after waking.
            guard arguments[0]?.bool == false else { return }
            self?.calendarChanged()
            self?.onWake?()
        }
        systemBus?.subscribe(
            to: "PropertiesChanged", interface: "org.freedesktop.DBus.Properties",
            path: "/org/freedesktop/timedate1", from: "org.freedesktop.timedate1"
        ) { [weak self] arguments in
            guard arguments[1]?["Timezone"] != nil else { return }
            self?.calendarChanged()
        }
        guard let runtimeFolder else { return }
        for folder in DiscordIPCEndpointDiscovery.runtimeFolders.map({ "\(runtimeFolder)/\($0)" })
            // GLib looks for a missing folder every few seconds, which is too often for one that may never come.
            where FileManager.default.fileExists(atPath: folder) {
            watchDiscord(in: folder)
        }
    }

    /// Timers stand still while the computer sleeps, so waking sets this one again.
    private func scheduleMidnight() {
        midnight?.stop()
        midnight = MainLoop.Timer(everySeconds: Self.secondsToMidnight(from: now(), calendar: ViewingCalendar.current())) {
            [weak self] in self?.calendarChanged()
        }
    }

    private func calendarChanged() {
        scheduleMidnight()
        onCalendarChange?()
    }

    static func secondsToMidnight(from now: Date, calendar: Calendar) -> UInt32 {
        let today = calendar.startOfDay(for: now)
        let next = calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(3_600)
        // A second late rather than early, so the new day has begun.
        return UInt32(max(1, next.timeIntervalSince(now).rounded(.up) + 1))
    }

    /// Discord offers its local connection as a socket in the session's folder.
    private func watchDiscord(in path: String) {
        let folder = g_file_new_for_path(path)
        defer { g_object_unref(gpointer(folder)) }
        guard let monitor = g_file_monitor_directory(folder, G_FILE_MONITOR_NONE, nil, nil) else { return }
        discordFolders.append(monitor)
        let changed: @convention(c) (gpointer?, OpaquePointer?, OpaquePointer?, GFileMonitorEvent, gpointer?) -> Void = {
            _, file, _, event, data in
            guard let file, let data, let name = g_file_get_basename(file) else { return }
            defer { g_free(name) }
            guard String(cString: name).hasPrefix("discord-ipc-"),
                  event == G_FILE_MONITOR_EVENT_CREATED || event == G_FILE_MONITOR_EVENT_DELETED else { return }
            let started = event == G_FILE_MONITOR_EVENT_CREATED
            let events = Unmanaged<SystemEvents>.fromOpaque(data).takeUnretainedValue()
            MainActor.assumeIsolated { events.onDiscordChange?(started) }
        }
        // Lives as long as the app, which owns this object throughout.
        tb_connect(monitor, "changed", unsafeBitCast(changed, to: GCallback.self), Unmanaged.passUnretained(self).toOpaque(), nil)
    }
}
