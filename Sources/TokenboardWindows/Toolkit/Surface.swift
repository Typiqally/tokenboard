import CWindowsUI
import Foundation
import TokenboardWindowsSystem

/// One window and the views in it: lays them out, draws them, and gives them the mouse, the keyboard, tooltips and a
/// voice.
@MainActor
final class Surface {
    enum Kind {
        /// Beside the tray icon, without a title bar.
        case popover
        case framed
    }

    let window: OpaquePointer
    let width: Double
    /// Keys no view used.
    var onKey: (@MainActor (_ key: Int32, _ modifiers: Int32) -> Bool)?
    var onClose: (@MainActor () -> Void)?
    var onActivation: (@MainActor (Bool) -> Void)?

    private let kind: Kind
    private let theme: Theme
    private(set) var root: View = Spacer()
    private var state = ViewState()
    private var pointer: (x: Double, y: Double)?
    private var spinning: MainLoop.Timer?
    private var numbers: [String: Int32] = [:]
    private var keys: [Int32: String] = [:]

    init?(_ kind: Kind, title: String, width: Double, owner: Surface? = nil, theme: Theme) {
        self.kind = kind
        self.width = width
        self.theme = theme
        let system = kind == .popover ? tbw_window_popover : owner == nil ? tbw_window_framed : tbw_window_dialog
        let relay = Relay()
        guard let window = tbw_window_create(system, title, owner?.window, Self.handler(relay)) else { return nil }
        self.window = window
        self.relay = relay
        relay.surface = self
        useTheme()
    }

    private let relay: Relay

    /// What Windows calls; it stays valid until the window is gone.
    private final class Relay {
        weak var surface: Surface?
    }

    isolated deinit {
        spinning?.stop()
        tbw_window_destroy(window)
    }

    /// Its owner is done with it. Windows still tells a closing window things, which must not reach the next one.
    func retire() {
        onKey = nil
        onClose = nil
        onActivation = nil
    }

    // MARK: Showing

    func show() {
        tbw_window_show(window)
    }

    func useTheme() {
        tbw_window_use_dark(window, theme.palette.isDark ? 1 : 0, theme.palette.surface.color)
        state.focusInk = theme.palette.focus
        if kind == .framed {
            let size = tbw_tray_icon_size()
            let pixels = DialPicture.pixels(progress: 0.7, size: Int(size), isDark: theme.palette.isDark)
            tbw_window_set_icon(window, pixels, size)
        }
    }

    func setTitle(_ title: String) { tbw_window_set_title(window, title) }

    /// Puts other views in place of the ones shown. The keyboard and the place in a list stay where they are.
    func show(_ root: View) {
        self.root = root
        if let focused = state.focused, button(focused) == nil {
            state.focused = nil
            tbw_window_set_focus(window, 0)
        }
        layout()
        let spins = theme.showsMotion && contains { $0 is Spinner }
        if spins, spinning == nil {
            spinning = MainLoop.Timer(milliseconds: 40, tolerance: 0) { [weak self] in self?.turn() }
        } else if !spins {
            spinning?.stop()
            spinning = nil
        }
        if let pointer { point(at: pointer) }
    }

    private func turn() {
        state.phase = (state.phase + 0.04).truncatingRemainder(dividingBy: 1)
        tbw_window_redraw(window)
    }

    func layout() {
        let height = root.measure(width: width).height
        let used: Double
        switch kind {
        case .popover:
            var place = tbw_place()
            tbw_tray_place(&place)
            let frame = PopoverPlace.frame(width: width, height: height, place)
            used = frame.height / place.scale
            tbw_window_move(window, frame)
        case .framed:
            used = min(height, tbw_window_available_height(window))
            tbw_window_fit(window, width, used)
        }
        root.arrange(in: Rect(x: 0, y: 0, width: width, height: used), state)
        describe()
        tbw_window_redraw(window)
    }

    private func contains(_ condition: (View) -> Bool) -> Bool {
        var found = false
        root.visit { if condition($0) { found = true } }
        return found
    }

    // MARK: Keyboard

    var buttons: [Button] {
        var buttons: [Button] = []
        root.visit { if let button = $0 as? Button, button.isEnabled { buttons.append(button) } }
        return buttons
    }

    private func button(_ key: String) -> Button? { buttons.first { $0.key == key } }

    /// - Parameter visibly: shows the mark at once, for someone who came here with the keyboard.
    func focus(_ key: String?, visibly: Bool? = nil) {
        state.focused = key
        if let visibly { state.showsFocus = visibly }
        if let key { reveal(key) }
        tbw_window_set_focus(window, key.flatMap { numbers["button \($0)"] } ?? 0)
        tbw_window_redraw(window)
    }

    var focused: String? { state.focused }
    func frame(of key: String) -> Rect? { button(key)?.frame }

    /// Scrolls a button into sight.
    private func reveal(_ key: String) {
        guard let button = button(key) else { return }
        root.visit { view in
            guard let scroller = view as? Scroller, scroller.range > 0 else { return }
            var isInside = false
            scroller.visit { if $0 === button { isInside = true } }
            guard isInside else { return }
            let above = scroller.frame.y - button.frame.y, below = button.frame.maxY - scroller.frame.maxY
            if above > 0 { scroll(scroller, by: above) } else if below > 0 { scroll(scroller, by: -below) }
        }
    }

    func pressed(_ key: Int32, _ modifiers: Int32) -> Bool {
        let isShifted = modifiers == Int32(tbw_modifier_shift.rawValue)
        switch key {
        case Keys.tab where modifiers == 0 || isShifted: step(isShifted ? -1 : 1)
        case Keys.left where modifiers == 0: step(toward: (-1, 0))
        case Keys.right where modifiers == 0: step(toward: (1, 0))
        case Keys.up where modifiers == 0: step(toward: (0, -1))
        case Keys.down where modifiers == 0: step(toward: (0, 1))
        case Keys.enter, Keys.space:
            guard modifiers == 0, let button = state.focused.flatMap(button)
                    ?? (key == Keys.enter ? buttons.first(where: \.isDefault) : nil) else { return false }
            button.action()
        default: return onKey?(key, modifiers) ?? false
        }
        return true
    }

    private func step(_ distance: Int) {
        let buttons = buttons
        guard !buttons.isEmpty else { return }
        let current = state.focused.flatMap { key in buttons.firstIndex { $0.key == key } }
        let next = current.map { ($0 + distance + buttons.count) % buttons.count } ?? (distance > 0 ? 0 : buttons.count - 1)
        focus(buttons[next].key, visibly: true)
    }

    /// The nearest button on that side.
    private func step(toward side: (x: Double, y: Double)) {
        guard let from = state.focused.flatMap(button)?.frame else { return step(side.x + side.y > 0 ? 1 : -1) }
        let nearest = buttons.filter { $0.key != state.focused }.compactMap { button -> (Double, Button)? in
            let x = button.frame.midX - from.midX, y = button.frame.midY - from.midY
            let ahead = x * side.x + y * side.y
            guard ahead > 1 else { return nil }
            // Straight on counts for more than near.
            return (ahead + 3 * abs(x * side.y + y * side.x), button)
        }.min { $0.0 < $1.0 }
        if let nearest { focus(nearest.1.key, visibly: true) }
    }

    // MARK: Mouse

    /// The views under a point, the innermost last.
    private func views(at point: (x: Double, y: Double)) -> [View] {
        var found: [View] = []
        func look(_ view: View) {
            guard view.frame.contains(point.x, point.y) else { return }
            found.append(view)
            view.children.forEach(look)
        }
        look(root)
        return found
    }

    private func point(at point: (x: Double, y: Double)) {
        pointer = point
        let views = views(at: point)
        let hovered = views.lazy.compactMap { $0 as? Button }.last { $0.isEnabled }?.key
        if hovered != state.hovered {
            state.hovered = hovered
            tbw_window_redraw(window)
        }
        let tip = views.reversed().lazy.compactMap { $0.tip(x: point.x, y: point.y) }.first
        tbw_window_set_tip(window, tip?.text, tip?.rect ?? .zero)
    }

    fileprivate func pointer(_ kind: tbw_pointer, _ point: (x: Double, y: Double)) {
        switch kind {
        case tbw_pointer_moved:
            self.point(at: point)
        case tbw_pointer_pressed:
            self.point(at: point)
            state.pressed = state.hovered
            state.showsFocus = false
            if let pressed = state.pressed { focus(pressed) }
            tbw_window_redraw(window)
        case tbw_pointer_released:
            self.point(at: point)
            guard let pressed = state.pressed else { return }
            state.pressed = nil
            tbw_window_redraw(window)
            if state.hovered == pressed { button(pressed)?.action() }
        case tbw_pointer_left:
            pointer = nil
            state.hovered = nil
            tbw_window_set_tip(window, nil, .zero)
            tbw_window_redraw(window)
        default:
            state.pressed = nil
            tbw_window_redraw(window)
        }
    }

    fileprivate func scrolled(_ distance: Double) {
        let candidates = pointer.map(views(at:)) ?? []
        guard let scroller = candidates.lazy.compactMap({ $0 as? Scroller }).last(where: { $0.range > 0 }) else { return }
        scroll(scroller, by: distance)
    }

    private func scroll(_ scroller: Scroller, by distance: Double) {
        let offset = min(max(0, scroller.offset - distance), scroller.range)
        guard offset != scroller.offset else { return }
        state.offsets[scroller.key] = offset
        scroller.arrange(in: scroller.frame, state)
        describe()
        tbw_window_redraw(window)
        if let pointer { point(at: pointer) }
    }

    // MARK: Screen readers

    /// Tells what the window holds, in reading order. A view with a name speaks for everything in it.
    private func describe() {
        var spoken: [(number: Int32, view: View)] = []
        func look(_ view: View, _ path: String) {
            guard !view.isSilent else { return }
            let name = view.name ?? (view as? Label)?.text
            if let name, !name.isEmpty, view.role != nil {
                let key = (view as? Button).map { "button \($0.key)" } ?? path
                spoken.append((number(for: key), view))
                return
            }
            for (index, child) in view.children.enumerated() { look(child, "\(path).\(index)") }
        }
        look(root, "")

        var texts: [UnsafeMutablePointer<CChar>?] = []
        defer { texts.forEach { $0?.deallocate() } }
        func copy(_ text: String?) -> UnsafePointer<CChar>? {
            guard let text else { return nil }
            texts.append(text.copiedForC())
            return texts.last!.map { UnsafePointer($0) }
        }
        let elements = spoken.map { number, view in
            tbw_element(
                identifier: number, parent: 0, role: view.role ?? tbw_role_text, states: states(of: view),
                name: copy(view.name ?? (view as? Label)?.text), help: copy(view.help == view.name ? nil : view.help),
                frame: view.frame
            )
        }
        tbw_window_set_elements(window, elements, elements.count)
    }

    private func states(of view: View) -> Int32 {
        guard let button = view as? Button else { return 0 }
        var states = button.isEnabled ? tbw_state_focusable.rawValue : tbw_state_disabled.rawValue
        if button.isOn == true { states |= tbw_state_on.rawValue }
        if button.opensMenu { states |= tbw_state_opens_menu.rawValue }
        if button.isDefault { states |= tbw_state_default.rawValue }
        return Int32(states)
    }

    private func number(for key: String) -> Int32 {
        if let number = numbers[key] { return number }
        let number = Int32(numbers.count + 1)
        numbers[key] = number
        keys[number] = key
        return number
    }

    fileprivate func act(on element: Int32, _ action: tbw_action) {
        guard let key = keys[element], key.hasPrefix("button "), let button = button(String(key.dropFirst(7))) else { return }
        if action == tbw_action_press { button.action() } else { focus(button.key, visibly: true) }
    }

    // MARK: Windows' calls

    private static func handler(_ relay: Relay) -> tbw_window_handler {
        // The window calls nothing after it is destroyed, which happens before the surface lets go of the relay.
        tbw_window_handler(
            context: Unmanaged.passUnretained(relay).toOpaque(),
            draw: { context, canvas in
                nonisolated(unsafe) let canvas = canvas!
                Surface.with(context) { $0.root.draw(on: canvas, $0.state) }
            },
            pointer: { context, kind, x, y in Surface.with(context) { $0.pointer(kind, (x, y)) } },
            scrolled: { context, distance in Surface.with(context) { $0.scrolled(distance) } },
            key: { context, key, modifiers in
                var isUsed = false
                Surface.with(context) { isUsed = $0.pressed(key, modifiers) }
                return isUsed ? 1 : 0
            },
            activated: { context, isActive in Surface.with(context) { $0.onActivation?(isActive != 0) } },
            close: { context in Surface.with(context) { $0.onClose?() } },
            scale_changed: { context in Surface.with(context) { $0.layout() } },
            act: { context, element, action in Surface.with(context) { $0.act(on: element, action) } }
        )
    }

    private nonisolated static func with(_ context: UnsafeMutableRawPointer?, _ body: @MainActor (Surface) -> Void) {
        nonisolated(unsafe) let context = context
        MainActor.assumeIsolated {
            guard let context else { return }
            let relay = Unmanaged<Relay>.fromOpaque(context).takeUnretainedValue()
            // Held until the call returns: closing the window lets go of it.
            guard let surface = relay.surface else { return }
            withExtendedLifetime(surface) { body(surface) }
        }
    }
}

/// Windows' numbers for keys.
enum Keys {
    static let tab: Int32 = 0x09, enter: Int32 = 0x0D, escape: Int32 = 0x1B, space: Int32 = 0x20
    static let left: Int32 = 0x25, up: Int32 = 0x26, right: Int32 = 0x27, down: Int32 = 0x28
    static let menu: Int32 = 0x5D, f5: Int32 = 0x74, f10: Int32 = 0x79
    static let r: Int32 = 0x52, w: Int32 = 0x57
}

/// Where the popover stands: 12 points from the corner of the taskbar that holds the clock, as Windows places its own.
enum PopoverPlace {
    static let distance = 12.0

    /// - Returns: pixels.
    static func frame(width: Double, height: Double, _ place: tbw_place) -> Rect {
        let area = place.work_area, gap = (distance * place.scale).rounded()
        let width = (width * place.scale).rounded(), height = min((height * place.scale).rounded(), area.height - 2 * gap)
        // The taskbar may stand on any side in Windows 10.
        let isLeft = area.x > place.screen.x, isTop = area.y > place.screen.y
        return Rect(
            x: isLeft ? area.x + gap : area.maxX - gap - width, y: isTop ? area.y + gap : area.maxY - gap - height,
            width: width, height: height
        )
    }
}
