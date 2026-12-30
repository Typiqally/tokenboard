import CWindowsUI
import Foundation

/// One piece of a window. Views are built from what is true now and thrown away when that changes; what has to last,
/// such as the keyboard's place, is kept by the window under a view's key.
@MainActor
class View {
    /// Where a view stands across its row or column.
    enum Place { case stretch, start, center, end }

    var place: Place
    /// Takes the room the others in its row leave.
    var grows = false
    /// Shown while the pointer rests on it.
    var help: String?
    /// What a screen reader says for this view and everything in it.
    var name: String?
    var role: tbw_role?
    /// Said by something else already, or only decoration.
    var isSilent = false
    fileprivate(set) var frame = Rect.zero

    init(place: Place = .stretch) { self.place = place }

    var children: [View] { [] }
    /// From its top to the line its text stands on.
    var baseline: Double? { nil }

    /// - Parameter width: what there is; `nil` asks how wide it would like to be.
    func measure(width: Double?) -> Size { Size(width: 0, height: 0) }

    func arrange(in rect: Rect, _ state: ViewState) { frame = rect }

    func draw(on canvas: OpaquePointer, _ state: ViewState) {
        for child in children { child.draw(on: canvas, state) }
    }

    /// What to say where the pointer is, and for which part.
    func tip(x: Double, y: Double) -> (text: String, rect: Rect)? { help.map { ($0, frame) } }

    /// Its own corner of the window's canvas.
    final func local(_ canvas: OpaquePointer, _ body: (Canvas) -> Void) {
        let own = Canvas(handle: canvas, width: frame.width, height: frame.height)
        own.moved(x: frame.x, y: frame.y) { body(own) }
    }
}

/// What a window knows about its views from one drawing to the next.
struct ViewState {
    var hovered: String?
    var pressed: String?
    var focused: String?
    /// Only for someone who uses the keyboard.
    var showsFocus = false
    var focusInk = Ink(0)
    var offsets: [String: Double] = [:]
    /// Of a turn, for what spins.
    var phase = 0.0
}

extension View {
    func growing() -> Self { grows = true; return self }
    func placed(_ place: Place) -> Self { self.place = place; return self }
    func helped(_ help: String?) -> Self { self.help = help; return self }
    func silent() -> Self { isSilent = true; return self }

    /// Read as one thing with these words.
    func named(_ name: String, as role: tbw_role = tbw_role_group) -> Self {
        self.name = name
        self.role = role
        return self
    }

    /// Itself and everything in it, outer first.
    func visit(_ body: (View) -> Void) {
        body(self)
        for child in children { child.visit(body) }
    }
}

// MARK: - Text and pictures

final class Label: View {
    let text: String
    private let style: TextStyle
    private let ink: Ink
    private let wraps: Bool
    private let isTrailing: Bool
    private let isUnderlined: Bool
    private var layout: (width: Double?, text: TextLayout)?

    /// - Parameter wraps: goes on on the next line; without it, text that does not fit ends in an ellipsis.
    init(
        _ text: String, _ style: TextStyle = .body, _ ink: Ink, wraps: Bool = false, trailing: Bool = false,
        underlined: Bool = false
    ) {
        self.text = text
        self.style = style
        self.ink = ink
        self.wraps = wraps
        isTrailing = trailing
        isUnderlined = underlined
        super.init()
        role = tbw_role_text
    }

    private func layout(width: Double?) -> TextLayout {
        if let layout, layout.width == width { return layout.text }
        let text = TextLayout(text, style, width: width, wraps: wraps)
        layout = (width, text)
        return text
    }

    /// Ends in an ellipsis.
    var isCut: Bool { !wraps && layout(width: nil).size.width > frame.width + 0.5 }

    override var baseline: Double? {
        let font = style.font
        return (font.line_height + font.size * 0.72) / 2
    }

    override func measure(width: Double?) -> Size { layout(width: width).size }

    override func draw(on canvas: OpaquePointer, _ state: ViewState) {
        let text = layout(width: frame.width)
        let x = isTrailing ? frame.maxX - text.size.width : frame.x
        tbw_canvas_draw_text(canvas, text.handle, x, frame.y, isUnderlined ? 1 : 0, ink.color)
    }
}

/// A letter of Windows' own icon font.
final class Symbol: View {
    enum Name: UInt32 {
        case back = 0xE76B, forward = 0xE76C, refresh = 0xE72C, gear = 0xE713, folder = 0xF12B, list = 0xE9D5
        case calendar = 0xE787, clock = 0xE823, warning = 0xE7BA, cup = 0xEC32, moon = 0xE708, flag = 0xE7C1
    }

    private let layout: TextLayout
    private let size: Double
    private let ink: Ink

    init(_ symbol: Name, _ size: Double, _ ink: Ink) {
        layout = TextLayout(String(Character(UnicodeScalar(symbol.rawValue)!)), .symbol(size))
        self.size = size
        self.ink = ink
        super.init(place: .center)
        isSilent = true
    }

    override func measure(width: Double?) -> Size { Size(width: size, height: size) }

    override func draw(on canvas: OpaquePointer, _ state: ViewState) {
        tbw_canvas_draw_text(
            canvas, layout.handle, frame.midX - layout.size.width / 2, frame.midY - layout.size.height / 2, 0, ink.color
        )
    }
}

/// A picture made of code.
final class Drawing: View {
    private let width: Double?
    private let height: Double
    private let content: @MainActor (Canvas) -> Void
    /// The words and the part from the left, for a place along its width.
    var tips: (@MainActor (_ x: Double, _ width: Double) -> (text: String, range: ClosedRange<Double>)?)?

    init(width: Double? = nil, height: Double, _ content: @escaping @MainActor (Canvas) -> Void) {
        self.width = width
        self.height = height
        self.content = content
        super.init(place: width == nil ? .stretch : .center)
        isSilent = true
    }

    override func measure(width: Double?) -> Size { Size(width: self.width ?? width ?? 0, height: height) }
    override func draw(on canvas: OpaquePointer, _ state: ViewState) { local(canvas, content) }

    override func tip(x: Double, y: Double) -> (text: String, rect: Rect)? {
        guard let tips else { return super.tip(x: x, y: y) }
        return tips(x - frame.x, frame.width).map { tip in
            let width = tip.range.upperBound - tip.range.lowerBound
            return (tip.text, Rect(x: frame.x + tip.range.lowerBound, y: frame.y, width: width, height: frame.height))
        }
    }
}

/// Turns while something is being read.
final class Spinner: View {
    private let size: Double
    private let track: Ink
    private let ink: Ink

    init(_ size: Double, track: Ink, _ ink: Ink) {
        self.size = size
        self.track = track
        self.ink = ink
        super.init(place: .center)
        isSilent = true
    }

    override func measure(width: Double?) -> Size { Size(width: size, height: size) }

    override func draw(on canvas: OpaquePointer, _ state: ViewState) {
        local(canvas) { canvas in
            let width = size / 7, radius = (size - width) / 2, middle = size / 2
            canvas.stroke(Arc.segments(middle: middle, radius: radius, from: 0, turn: 1), width: width, track)
            canvas.stroke(Arc.segments(middle: middle, radius: radius, from: state.phase, turn: 0.25), width: width, ink)
        }
    }
}

enum Arc {
    /// Part of a circle, clockwise from `from`; both in turns, and 0 is the top.
    static func segments(middle: Double, radius: Double, from: Double, turn: Double) -> [tbw_segment] {
        func point(_ turns: Double) -> (Double, Double) {
            let angle = (turns - 0.25) * 2 * .pi
            return (middle + radius * cos(angle), middle + radius * sin(angle))
        }
        let start = point(from)
        var segments = [tbw_segment(tbw_segment_move, [start.0, start.1])]
        // Two halves, as an arc cannot end where it starts.
        for part in 1...2 {
            let end = point(from + turn * Double(part) / 2)
            segments.append(tbw_segment(tbw_segment_arc, [radius, radius, 0, 0, 1, end.0, end.1]))
        }
        return segments
    }
}

// MARK: - Layout

/// Takes the room that is left.
final class Spacer: View {
    private let height: Double

    init(height: Double = 0) {
        self.height = height
        super.init()
        grows = height == 0
        isSilent = true
    }

    override func measure(width: Double?) -> Size { Size(width: 0, height: height) }
}

/// Views below one another.
final class Column: View {
    private let views: [View]
    private let spacing: Double
    private let padding: Edges

    init(spacing: Double = 0, padding: Edges = Edges(), _ views: [View]) {
        self.views = views
        self.spacing = spacing
        self.padding = padding
        super.init()
    }

    override var children: [View] { views }

    override func measure(width: Double?) -> Size {
        let inner = width.map { max(0, $0 - padding.horizontal) }
        let sizes = views.map { $0.measure(width: inner) }
        return Size(
            width: width ?? (sizes.map(\.width).max() ?? 0) + padding.horizontal,
            height: sizes.map(\.height).reduce(0, +) + spacing * Double(max(0, views.count - 1)) + padding.vertical
        )
    }

    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        let inner = rect.inset(padding)
        // What does not fit is taken from the part that scrolls.
        let excess = max(0, measure(width: rect.width).height - rect.height)
        var y = inner.y
        for view in views {
            var size = view.measure(width: inner.width)
            if view.containsScroller { size.height = max(0, size.height - excess) }
            let natural = view.place == .stretch ? inner.width : min(inner.width, view.measure(width: nil).width)
            let x = switch view.place {
            case .stretch, .start: inner.x
            case .center: inner.x + ((inner.width - natural) / 2).rounded()
            case .end: inner.maxX - natural
            }
            view.arrange(in: Rect(x: x, y: y, width: natural, height: size.height), state)
            y += size.height + spacing
        }
    }
}

/// Views beside one another, in the middle of its height unless they say otherwise.
final class Row: View {
    private let views: [View]
    private let spacing: Double
    private let padding: Edges
    private let height: Double
    private let isEqual: Bool
    private let alignsText: Bool

    /// - Parameters:
    ///   - isEqual: gives each the same width.
    ///   - alignsText: puts text of different sizes on one line.
    init(
        spacing: Double = 0, padding: Edges = Edges(), height: Double = 0, isEqual: Bool = false, alignsText: Bool = false,
        _ views: [View]
    ) {
        self.views = views
        self.spacing = spacing
        self.padding = padding
        self.height = height
        self.isEqual = isEqual
        self.alignsText = alignsText
        super.init()
    }

    override var children: [View] { views }

    private func widths(in width: Double?) -> [Double] {
        let gaps = spacing * Double(max(0, views.count - 1))
        guard let width else { return views.map { $0.measure(width: nil).width } }
        let inner = max(0, width - padding.horizontal - gaps)
        guard !isEqual else { return views.map { _ in inner / Double(views.count) } }
        let natural = views.map { $0.grows ? 0 : $0.measure(width: nil).width }
        let used = natural.reduce(0, +)
        let growing = views.filter(\.grows).count
        // Without a view that gives way, the last text does.
        guard used <= inner || growing > 0 else {
            var left = inner
            return natural.map { width in
                let given = min(width, left)
                left -= given
                return given
            }
        }
        let share = growing > 0 ? max(0, inner - used) / Double(growing) : 0
        return zip(views, natural).map { $0.grows ? share : $1 }
    }

    override func measure(width: Double?) -> Size {
        let widths = widths(in: width)
        let sizes = zip(views, widths).map { $0.measure(width: $1) }
        let content = sizes.map(\.height).max() ?? 0
        return Size(
            width: width ?? widths.reduce(0, +) + spacing * Double(max(0, views.count - 1)) + padding.horizontal,
            height: max(height, content + padding.vertical)
        )
    }

    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        let inner = rect.inset(padding), widths = widths(in: rect.width)
        let line = alignsText ? views.compactMap(\.baseline).max() : nil
        var x = inner.x
        for (view, width) in zip(views, widths) {
            let height = view.measure(width: width).height
            var y = inner.y + ((inner.height - height) / 2).rounded()
            if let line, let baseline = view.baseline { y = inner.y + (line - baseline).rounded() }
            if view.place == .start { y = inner.y }
            if view.place == .end { y = inner.maxY - height }
            view.arrange(in: Rect(x: x, y: y, width: width, height: height), state)
            x += width + spacing
        }
    }
}

/// Rows whose columns line up; one column grows. Each row is read as one thing.
final class Table: View {
    struct Line {
        let cells: [View]
        let help: String
        let spoken: String
    }

    private let lines: [Line]
    private let rows: [TableRow]
    private let growing: Int
    private let least: [Double]
    private let spacing: Double

    /// - Parameter least: how wide each column is at least.
    init(_ lines: [Line], growing: Int, least: [Double], spacing: Double = 12) {
        self.lines = lines
        self.growing = growing
        self.least = least
        self.spacing = spacing
        rows = lines.map { TableRow($0.cells).named($0.spoken).helped($0.help) }
        super.init()
    }

    override var children: [View] { rows }

    override func measure(width: Double?) -> Size {
        Size(width: width ?? 0, height: rows.map { $0.measure(width: nil).height }.reduce(0, +)
            + spacing * Double(max(0, rows.count - 1)))
    }

    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        let gap = 10.0
        var widths = least.indices.map { column in
            column == growing ? 0 : max(least[column], lines.map { $0.cells[column].measure(width: nil).width }.max() ?? 0)
        }
        widths[growing] = max(0, rect.width - widths.reduce(0, +) - gap * Double(widths.count - 1))
        var y = rect.y
        for row in rows {
            row.widths = widths
            row.gap = gap
            let height = row.measure(width: nil).height
            row.arrange(in: Rect(x: rect.x, y: y, width: rect.width, height: height), state)
            y += height + spacing
        }
    }
}

final class TableRow: View {
    private let cells: [View]
    fileprivate var widths: [Double] = []
    fileprivate var gap = 0.0

    fileprivate init(_ cells: [View]) {
        self.cells = cells
        super.init()
    }

    override var children: [View] { cells }
    override func measure(width: Double?) -> Size {
        Size(width: 0, height: cells.map { $0.measure(width: nil).height }.max() ?? 0)
    }

    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        var x = rect.x
        for (cell, width) in zip(cells, widths) {
            let size = cell.measure(width: width)
            let used = cell.place == .stretch ? width : min(width, cell.measure(width: nil).width)
            let offset = switch cell.place {
            case .stretch, .start: 0.0
            case .center: ((width - used) / 2).rounded()
            case .end: width - used
            }
            let y = rect.y + ((rect.height - size.height) / 2).rounded()
            cell.arrange(in: Rect(x: x + offset, y: y, width: used, height: size.height), state)
            x += width + gap
        }
    }
}

/// Shows part of what is too tall.
final class Scroller: View {
    let key: String
    private let content: View
    private let tallest: Double?
    private let thumb: Ink
    private(set) var offset = 0.0
    private var contentHeight = 0.0

    /// - Parameter tallest: `nil` takes what its column can spare.
    init(_ key: String, tallest: Double? = nil, thumb: Ink, _ content: View) {
        self.key = key
        self.content = content
        self.tallest = tallest
        self.thumb = thumb
        super.init()
    }

    override var children: [View] { [content] }
    var range: Double { max(0, contentHeight - frame.height) }

    override func measure(width: Double?) -> Size {
        let size = content.measure(width: width)
        return Size(width: size.width, height: min(size.height, tallest ?? size.height))
    }

    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        contentHeight = content.measure(width: rect.width).height
        offset = min(max(0, state.offsets[key] ?? 0), range)
        content.arrange(in: Rect(x: rect.x, y: rect.y - offset, width: rect.width, height: contentHeight), state)
    }

    override func draw(on canvas: OpaquePointer, _ state: ViewState) {
        let own = Canvas(handle: canvas, width: frame.width, height: frame.height)
        own.clipped(to: frame) { content.draw(on: canvas, state) }
        guard range > 0 else { return }
        let length = max(24, frame.height * frame.height / contentHeight)
        own.bar(
            x: frame.maxX - 4, y: frame.y + (frame.height - length) * offset / range, width: 2, height: length, radius: 1, thumb
        )
    }
}

private extension View {
    var containsScroller: Bool {
        var found = false
        visit { if let scroller = $0 as? Scroller, scroller.canShrink { found = true } }
        return found
    }
}

private extension Scroller {
    var canShrink: Bool { tallest == nil }
}

/// A surface behind a view.
final class Backdrop: View {
    private let content: View
    private let ink: Ink
    private let topLine: Ink?

    init(_ ink: Ink, topLine: Ink? = nil, _ content: View) {
        self.content = content
        self.ink = ink
        self.topLine = topLine
        super.init()
    }

    override var children: [View] { [content] }
    override func measure(width: Double?) -> Size { content.measure(width: width) }
    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        content.arrange(in: rect, state)
    }

    override func draw(on canvas: OpaquePointer, _ state: ViewState) {
        local(canvas) { canvas in
            canvas.bar(x: 0, y: 0, width: canvas.width, height: canvas.height, radius: 0, ink)
            if let topLine { canvas.bar(x: 0, y: 0, width: canvas.width, height: 1, radius: 0, topLine) }
        }
        super.draw(on: canvas, state)
    }
}

/// Weaker than the rest.
final class Faded: View {
    private let content: View
    private let opacity: Double

    init(_ opacity: Double, _ content: View) {
        self.content = content
        self.opacity = opacity
        super.init()
    }

    override var children: [View] { [content] }
    override func measure(width: Double?) -> Size { content.measure(width: width) }
    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        content.arrange(in: rect, state)
    }

    override func draw(on canvas: OpaquePointer, _ state: ViewState) {
        guard opacity < 1 else { return super.draw(on: canvas, state) }
        tbw_canvas_push_opacity(canvas, frame.inset(-4), opacity)
        super.draw(on: canvas, state)
        tbw_canvas_pop_opacity(canvas)
    }
}

// MARK: - Controls

/// Anything that can be pressed, with the mouse, the keyboard or a screen reader.
final class Button: View {
    struct Look {
        var fill: Ink?
        var hover: Ink
        var press: Ink
        var edge: Ink?
        var radius = 4.0
        /// How far the mark of the keyboard stands from the edge; negative is inside.
        var ringDistance = 2.0
    }

    /// Lasts while the button is built again, and is unique in its window.
    let key: String
    let isEnabled: Bool
    /// `nil` for a button that is not a switch.
    let isOn: Bool?
    let opensMenu: Bool
    /// Return presses it when nothing has the keyboard.
    let isDefault: Bool
    let action: @MainActor () -> Void
    private let content: View
    private let look: Look
    private let padding: Edges
    private let size: (width: Double?, height: Double?)

    init(
        _ key: String, name: String, _ look: Look, padding: Edges = Edges(), width: Double? = nil, height: Double? = nil,
        isEnabled: Bool = true, isOn: Bool? = nil, opensMenu: Bool = false, isDefault: Bool = false, _ content: View,
        action: @escaping @MainActor () -> Void
    ) {
        self.key = key
        self.look = look
        self.padding = padding
        size = (width, height)
        self.isEnabled = isEnabled
        self.isOn = isOn
        self.opensMenu = opensMenu
        self.isDefault = isDefault
        self.content = content
        self.action = action
        super.init()
        self.name = name
        role = isOn == nil ? tbw_role_button : tbw_role_toggle
    }

    override var children: [View] { [content] }

    override func measure(width: Double?) -> Size {
        let inner = (size.width ?? width).map { max(0, $0 - padding.horizontal) }
        let content = content.measure(width: inner)
        return Size(
            width: size.width ?? width ?? content.width + padding.horizontal,
            height: max(size.height ?? 0, content.height + padding.vertical)
        )
    }

    override func arrange(in rect: Rect, _ state: ViewState) {
        frame = rect
        let inner = rect.inset(padding)
        let height = content.measure(width: inner.width).height
        let width = content.place == .center ? min(inner.width, content.measure(width: nil).width) : inner.width
        content.arrange(in: Rect(
            x: inner.x + ((inner.width - width) / 2).rounded(), y: inner.y + ((inner.height - height) / 2).rounded(),
            width: width, height: height
        ), state)
    }

    override func draw(on canvas: OpaquePointer, _ state: ViewState) {
        local(canvas) { canvas in
            let whole = Rect(x: 0, y: 0, width: canvas.width, height: canvas.height)
            if let fill = look.fill { canvas.fill(whole, radius: look.radius, fill) }
            if isEnabled, state.hovered == key {
                canvas.fill(whole, radius: look.radius, state.pressed == key ? look.press : look.hover)
            }
            if let edge = look.edge { canvas.border(whole, radius: look.radius, edge) }
        }
        super.draw(on: canvas, state)
        guard state.showsFocus, state.focused == key else { return }
        local(canvas) { canvas in
            let distance = look.ringDistance + 2
            let ring = Rect(
                x: -distance, y: -distance, width: canvas.width + 2 * distance, height: canvas.height + 2 * distance
            )
            canvas.border(ring, radius: max(2, look.radius + distance), width: 2, state.focusInk)
        }
    }
}
