import CGtk
import TokenboardAppLogic

/// sRGB with opacity.
struct Ink: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha = 1.0

    init(_ hex: UInt32, alpha: Double = 1) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
        self.alpha = alpha
    }

    init(_ color: GdkRGBA) {
        red = Double(color.red)
        green = Double(color.green)
        blue = Double(color.blue)
        alpha = Double(color.alpha)
    }

    func opacity(_ alpha: Double) -> Ink {
        var ink = self
        ink.alpha *= alpha
        return ink
    }

    /// Closer to black, down to nothing at 0.
    func shaded(_ part: Double) -> Ink {
        var ink = self
        ink.red *= part
        ink.green *= part
        ink.blue *= part
        return ink
    }

    var css: String {
        func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
        // Thousandths, written without a locale's comma.
        let thousandths = Int((alpha * 1_000).rounded())
        let digits = String(thousandths + 1_000).dropFirst()
        return "rgba(\(byte(red)),\(byte(green)),\(byte(blue)),\(thousandths / 1_000).\(digits))"
    }
}

/// One drawing pass on a cairo context.
@MainActor
struct Canvas {
    let widget: Widget
    let context: OpaquePointer
    let width: Double
    let height: Double

    func fill(_ ink: Ink) {
        cairo_set_source_rgba(context, ink.red, ink.green, ink.blue, ink.alpha)
        cairo_fill(context)
    }

    func stroke(_ ink: Ink, width: Double) {
        cairo_set_source_rgba(context, ink.red, ink.green, ink.blue, ink.alpha)
        cairo_set_line_width(context, width)
        cairo_set_line_cap(context, CAIRO_LINE_CAP_ROUND)
        cairo_set_line_join(context, CAIRO_LINE_JOIN_ROUND)
        cairo_stroke(context)
    }

    /// From one side to the other, or from the bottom up.
    func fill(_ stops: [(fraction: Double, ink: Ink)], from start: (x: Double, y: Double), to end: (x: Double, y: Double)) {
        let pattern = cairo_pattern_create_linear(start.x, start.y, end.x, end.y)
        defer { cairo_pattern_destroy(pattern) }
        for stop in stops {
            cairo_pattern_add_color_stop_rgba(pattern, stop.fraction, stop.ink.red, stop.ink.green, stop.ink.blue, stop.ink.alpha)
        }
        cairo_set_source(context, pattern)
        cairo_fill(context)
    }

    func roundedRectangle(x: Double, y: Double, width: Double, height: Double, radius: Double) {
        let radius = max(0, min(radius, width / 2, height / 2))
        cairo_new_sub_path(context)
        cairo_arc(context, x + width - radius, y + radius, radius, -.pi / 2, 0)
        cairo_arc(context, x + width - radius, y + height - radius, radius, 0, .pi / 2)
        cairo_arc(context, x + radius, y + height - radius, radius, .pi / 2, .pi)
        cairo_arc(context, x + radius, y + radius, radius, .pi, .pi * 1.5)
        cairo_close_path(context)
    }

    func bar(x: Double, y: Double, width: Double, height: Double, radius: Double, _ ink: Ink) {
        roundedRectangle(x: x, y: y, width: width, height: height, radius: radius)
        fill(ink)
    }

    enum Anchor { case leading, center, trailing }

    /// The widget's own, from the style sheet.
    private var ownInk: Ink {
        var color = GdkRGBA()
        gtk_widget_get_color(widget, &color)
        return Ink(color)
    }

    /// One line in the widget's own font and colour, standing at `x` in the middle of its height.
    func text(_ text: String, x: Double, anchor: Anchor) {
        guard let layout = gtk_widget_create_pango_layout(widget, text) else { return }
        defer { g_object_unref(gpointer(layout)) }
        var width: gint = 0, height: gint = 0
        pango_layout_get_pixel_size(layout, &width, &height)
        let shift = switch anchor {
        case .leading: 0.0
        case .center: Double(width) / 2
        case .trailing: Double(width)
        }
        let ink = ownInk
        cairo_set_source_rgba(context, ink.red, ink.green, ink.blue, ink.alpha)
        cairo_move_to(context, x - shift, ((self.height - Double(height)) / 2).rounded())
        pango_cairo_show_layout(context, layout)
    }

    /// SVG path data drawn in a square of `side`, scaled to the canvas.
    func path(_ data: String, side: Double) {
        guard let path = gsk_path_parse(data) else { return }
        defer { gsk_path_unref(path) }
        cairo_save(context)
        cairo_scale(context, width / side, height / side)
        gsk_path_to_cairo(path, context)
        cairo_restore(context)
    }

    /// Over the whole canvas, in the widget's own colour.
    func icon(_ icon: LookIcon) {
        let ink = ownInk
        for shape in icon.shapes {
            switch shape {
            case let .line(data):
                path(data, side: LookIcon.side)
                stroke(ink, width: icon.lineWidth)
            case let .filled(data):
                path(data, side: LookIcon.side)
                cairo_set_fill_rule(context, CAIRO_FILL_RULE_EVEN_ODD)
                fill(ink)
            case let .dots(data, width):
                path(data, side: LookIcon.side)
                stroke(ink, width: width * self.width / LookIcon.side)
            }
        }
    }

    /// Everything drawn by `body`, except between two x positions.
    func leavingOut(_ gap: ClosedRange<Double>?, _ body: () -> Void) {
        cairo_save(context)
        if let gap {
            cairo_rectangle(context, 0, 0, max(0, gap.lowerBound), height)
            cairo_rectangle(context, gap.upperBound, 0, max(0, width - gap.upperBound), height)
            cairo_clip(context)
        }
        body()
        cairo_restore(context)
    }
}

@MainActor
extension Widget {
    /// - Parameter name: what a screen reader says; `nil` for a drawing it can pass over.
    static func drawing(
        width: Int = -1,
        height: Int,
        name: String? = nil,
        _ draw: @escaping @MainActor (Canvas) -> Void
    ) -> Widget {
        let area: Widget = name == nil ? tb_decoration_new() : tb_picture_new()
        if let name { area.named(name) }
        let handler: GtkDrawingAreaDrawFunc = { area, context, width, height, data in
            guard let area, let context, let data else { return }
            nonisolated(unsafe) let cairo = context
            nonisolated(unsafe) let widget = tb_widget(area)!
            let box = Unmanaged<DrawingBox>.fromOpaque(data).takeUnretainedValue()
            MainActor.assumeIsolated {
                box.draw(Canvas(
                    widget: widget, context: cairo, width: Double(width), height: Double(height)
                ))
            }
        }
        gtk_drawing_area_set_draw_func(
            tb_drawing_area(area), handler, Unmanaged.passRetained(DrawingBox(draw)).toOpaque(),
            { Unmanaged<DrawingBox>.fromOpaque($0!).release() }
        )
        return area.sized(width: width, height: height)
    }
}

@MainActor
extension Widget {
    /// A tooltip that depends on where the pointer is along the widget's width.
    func tips(_ text: @escaping @MainActor (_ x: Double, _ width: Double) -> String?) {
        gtk_widget_set_has_tooltip(self, 1)
        let handler: @convention(c) (
            Widget?, gint, gint, gboolean, OpaquePointer?, gpointer?
        ) -> gboolean = { widget, x, _, _, tooltip, data in
            guard let widget, let tooltip, let data else { return 0 }
            let width = Double(gtk_widget_get_width(widget))
            let box = Unmanaged<TipBox>.fromOpaque(data).takeUnretainedValue()
            guard let text = MainActor.assumeIsolated({ box.text(Double(x), width) }) else { return 0 }
            gtk_tooltip_set_text(tooltip, text)
            return 1
        }
        tb_connect(
            self, "query-tooltip", unsafeBitCast(handler, to: GCallback.self),
            Unmanaged.passRetained(TipBox(text)).toOpaque()
        ) { data, _ in Unmanaged<TipBox>.fromOpaque(data!).release() }
    }
}

private final class TipBox: Sendable {
    let text: @MainActor (Double, Double) -> String?

    init(_ text: @escaping @MainActor (Double, Double) -> String?) {
        self.text = text
    }
}

private final class DrawingBox: Sendable {
    let draw: @MainActor (Canvas) -> Void

    init(_ draw: @escaping @MainActor (Canvas) -> Void) {
        self.draw = draw
    }
}
