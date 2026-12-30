import CGtk
import CX11Window
import TokenboardAppLogic
import TokenboardLinuxSystem

/// Finds the window's place beside the tray and puts it there. Wayland lets no app do that, so the app asks GTK for
/// X11, which Wayland desktops offer too. Without it the window stands where the desktop puts it.
@MainActor
struct TrayPlacement {
    let desktop: Desktop

    static var isPossible: Bool { tb_x11_is_used() }

    /// For one opening: the window grows and shrinks from the same corner until it closes.
    func find() -> PopoverPlacement? {
        var found = TBScreen()
        guard tb_x11_find_screen(desktop.tellsWherePointerIs, &found) else { return nil }
        return PopoverPlacement(
            screen: .init(found.screen), free: .init(found.free),
            pointer: found.has_pointer ? .init(x: Int(found.pointer_x), y: Int(found.pointer_y)) : nil,
            usualEdge: desktop.trayEdge
        )
    }

    static func move(_ window: Widget, to point: PopoverPlacement.Point) {
        tb_x11_move(window, Int32(point.x), Int32(point.y))
    }

    static func position(of window: Widget) -> PopoverPlacement.Point? {
        var x: Int32 = 0, y: Int32 = 0
        return tb_x11_position(window, &x, &y) ? .init(x: Int(x), y: Int(y)) : nil
    }
}

private extension PopoverPlacement.Area {
    init(_ area: TBArea) {
        self.init(x: Int(area.x), y: Int(area.y), width: Int(area.width), height: Int(area.height))
    }
}
