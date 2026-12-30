import Foundation
import TokenboardAppLogic
import TokenboardCore

/// What the tray icon shows.
package struct TrayAppearance: Equatable, Sendable {
    /// A name from the icon theme.
    package let iconName: String
    /// Beside the icon, on desktops that show text there.
    package let label: String
    /// For a screen reader.
    package let spoken: String

    package init(iconName: String, label: String, spoken: String) {
        self.iconName = iconName
        self.label = label
        self.spoken = spoken
    }
}

/// The icon beside the clock, as a StatusNotifierItem: KDE and most other desktops show it as it is, Ubuntu's GNOME
/// through the extension it ships with. The interface keeps KDE's names; no desktop looks for the freedesktop ones.
@MainActor
package final class TrayIcon {
    private static let watcher = "org.kde.StatusNotifierWatcher"
    private static let logger = CoreLogger(subsystem: BuildInfo.bundleIdentifier, category: "tray")

    private let bus: DBusConnection
    private let item: TrayItemObject
    private let menu: TrayMenuObject
    private let name: String
    private let retryDelays: [Duration]
    private var registration: Task<Void, Never>?
    /// Whether a desktop is showing the icon; `onPresenceChange` runs after each change.
    package private(set) var isShown = false
    /// Whether the desktop has answered yet, whatever it said.
    private var isSettled = false
    package var onPresenceChange: (@MainActor (Bool) -> Void)?

    package init(
        bus: DBusConnection,
        desktop: Desktop,
        /// Where the icons are when they are not in the icon theme, as in a build that is not installed.
        iconThemePath: String?,
        appearance: TrayAppearance,
        /// Asked when the desktop reads it, not at every change.
        toolTip: @escaping @MainActor () -> TrayToolTip,
        menu entries: @escaping @MainActor () -> [TrayMenu.Entry],
        /// A click where the desktop has one that is not for the menu; the token lets the window take the focus.
        onActivate: @escaping @MainActor (_ activationToken: String?) -> Void,
        perform: @escaping @MainActor (TrayMenuCommand) -> Void,
        retryDelays: [Duration] = [.seconds(2), .seconds(10), .seconds(30), .seconds(60)]
    ) throws {
        self.bus = bus
        self.retryDelays = retryDelays
        name = "org.kde.StatusNotifierItem-\(getpid())-1"
        menu = TrayMenuObject(entries: entries, perform: perform)
        item = TrayItemObject(
            appearance: appearance, toolTip: toolTip, iconThemePath: iconThemePath, onActivate: onActivate
        )
        try bus.register(item, at: TrayItemObject.path, interface: TrayItemObject.interface(opensOnClick: desktop.trayClickOpensApp))
        try bus.register(menu, at: TrayItemObject.menuPath)
        bus.own(name)
        // Also after the desktop's shell restarts, which forgets every icon.
        bus.watch(Self.watcher) { [weak self] isRunning in self?.watcherChanged(isRunning) }
    }

    /// Returns once it is known whether a desktop shows the icon, and after a second in any case.
    package func settle() async {
        let end = ContinuousClock.now.advanced(by: .seconds(1))
        while !isSettled, ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(10))) != nil {}
    }

    package func show(_ appearance: TrayAppearance) {
        let previous = item.appearance
        guard appearance != previous else { return }
        item.appearance = appearance
        func emit(_ signal: String, _ arguments: Variant = .tuple([])) {
            bus.emit(signal, interface: TrayItemObject.interfaceName, path: TrayItemObject.path, arguments)
        }
        if appearance.iconName != previous.iconName { emit("NewIcon") }
        if appearance.label != previous.label {
            emit("XAyatanaNewLabel", .tuple([.string(appearance.label), .string(TrayItemObject.widestLabel)]))
        }
        if appearance.spoken != previous.spoken { emit("NewTitle") }
        // Its numbers move with the ones above.
        emit("NewToolTip")
    }

    private func watcherChanged(_ isRunning: Bool) {
        registration?.cancel()
        registration = nil
        guard isRunning else { return setShown(false) }
        registration = Task { await register() }
    }

    /// A desktop that is still starting, as at login, can be there and yet take too long to answer. Asking twice does
    /// no harm: it knows the icon by its name.
    private func register() async {
        for delay in retryDelays.map(Optional.some) + [nil] {
            do throws(DBusFailure) {
                _ = try await bus.call(
                    Self.watcher, "/StatusNotifierWatcher", Self.watcher, "RegisterStatusNotifierItem",
                    .tuple([.string(name)])
                )
                guard !Task.isCancelled else { return }
                return setShown(true)
            } catch {
                guard !Task.isCancelled else { return }
                Self.logger.warning("The desktop refused the tray icon: \(error.description, privacy: .public)")
                setShown(false)
            }
            guard let delay, (try? await Task.sleep(for: delay)) != nil else { return }
        }
    }

    private func setShown(_ shown: Bool) {
        isSettled = true
        guard shown != isShown else { return }
        isShown = shown
        onPresenceChange?(shown)
    }
}

@MainActor
final class TrayItemObject: DBusConnection.Object {
    static let path = "/StatusNotifierItem"
    static let menuPath = "/MenuBar"
    static let interfaceName = "org.kde.StatusNotifierItem"
    /// Keeps the icons beside this one from moving as the numbers change.
    static let widestLabel = "88h 88m"

    var appearance: TrayAppearance
    private let toolTip: @MainActor () -> TrayToolTip
    private let iconThemePath: String?
    private let onActivate: @MainActor (String?) -> Void
    private var activationToken: String?

    init(
        appearance: TrayAppearance,
        toolTip: @escaping @MainActor () -> TrayToolTip,
        iconThemePath: String?,
        onActivate: @escaping @MainActor (String?) -> Void
    ) {
        self.appearance = appearance
        self.toolTip = toolTip
        self.iconThemePath = iconThemePath
        self.onActivate = onActivate
    }

    func call(_ method: String, _ arguments: Variant) -> Variant? {
        switch method {
        case "ProvideXdgActivationToken":
            activationToken = arguments[0]?.string
        case "Activate", "SecondaryActivate":
            let token = activationToken
            activationToken = nil
            onActivate(token)
        case "ContextMenu", "Scroll":
            break
        default:
            return nil
        }
        return .tuple([])
    }

    func property(_ name: String) -> Variant? {
        switch name {
        case "Category": .string("ApplicationStatus")
        case "Id": .string("tokenboard")
        case "Title": .string(appearance.spoken)
        case "Status": .string("Active")
        case "WindowId": .int32(0)
        case "IconThemePath": .string(iconThemePath ?? "")
        case "IconName": .string(appearance.iconName)
        case "IconAccessibleDesc": .string(appearance.spoken)
        case "ToolTip": toolTipValue
        case "ItemIsMenu": .bool(false)
        case "Menu": .objectPath(Self.menuPath)
        case "XAyatanaLabel": .string(appearance.label)
        case "XAyatanaLabelGuide": .string(Self.widestLabel)
        default: nil
        }
    }

    private var toolTipValue: Variant {
        let toolTip = toolTip()
        return .tuple([.string(""), .array(of: "(iiay)", []), .string(toolTip.title), .string(toolTip.body)])
    }

    static var interface: String { interface(opensOnClick: true) }

    /// - Parameter opensOnClick: offers `Activate`. GNOME's extension calls it only on a double click, and holds the menu
    ///   back after every single click to see whether a second one follows, so there it is better left out.
    static func interface(opensOnClick: Bool) -> String {
        let activate = opensOnClick
            ? #"<method name="Activate"><arg type="i" name="x" direction="in"/><arg type="i" name="y" direction="in"/></method>"#
            : ""
        return """
        <node><interface name="\(interfaceName)">
          <property name="Category" type="s" access="read"/>
          <property name="Id" type="s" access="read"/>
          <property name="Title" type="s" access="read"/>
          <property name="Status" type="s" access="read"/>
          <property name="WindowId" type="i" access="read"/>
          <property name="IconThemePath" type="s" access="read"/>
          <property name="IconName" type="s" access="read"/>
          <property name="IconAccessibleDesc" type="s" access="read"/>
          <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
          <property name="ItemIsMenu" type="b" access="read"/>
          <property name="Menu" type="o" access="read"/>
          <property name="XAyatanaLabel" type="s" access="read"/>
          <property name="XAyatanaLabelGuide" type="s" access="read"/>
          \(activate)
          <method name="SecondaryActivate"><arg type="i" name="x" direction="in"/><arg type="i" name="y" direction="in"/></method>
          <method name="ContextMenu"><arg type="i" name="x" direction="in"/><arg type="i" name="y" direction="in"/></method>
          <method name="Scroll"><arg type="i" name="delta" direction="in"/><arg type="s" name="orientation" direction="in"/></method>
          <method name="ProvideXdgActivationToken"><arg type="s" name="token" direction="in"/></method>
          <signal name="NewTitle"/><signal name="NewIcon"/><signal name="NewToolTip"/>
          <signal name="NewStatus"><arg type="s" name="status"/></signal>
          <signal name="XAyatanaNewLabel"><arg type="s" name="label"/><arg type="s" name="guide"/></signal>
        </interface></node>
        """
    }
}
