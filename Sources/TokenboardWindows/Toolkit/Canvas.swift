import CWindowsUI

/// Draws within one view; its corner is 0, 0.
@MainActor
struct Canvas {
    let handle: OpaquePointer
    let width: Double
    let height: Double

    func bar(x: Double, y: Double, width: Double, height: Double, radius: Double, _ ink: Ink) {
        guard width > 0, height > 0 else { return }
        tbw_canvas_fill_rounded(handle, Rect(x: x, y: y, width: width, height: height), radius, ink.color)
    }

    func fill(_ rect: Rect, radius: Double, _ ink: Ink) {
        bar(x: rect.x, y: rect.y, width: rect.width, height: rect.height, radius: radius, ink)
    }

    /// A line of this width inside the edge.
    func border(_ rect: Rect, radius: Double, width: Double = 1, _ ink: Ink) {
        tbw_canvas_stroke_rounded(handle, rect.inset(width / 2), radius - width / 2, width, ink.color)
    }

    func fill(_ segments: [tbw_segment], evenOdd: Bool = false, _ ink: Ink) {
        fill(segments, evenOdd: evenOdd, [(0, ink)], from: (0, 0), to: (0, 0))
    }

    func fill(
        _ segments: [tbw_segment],
        evenOdd: Bool = false,
        _ stops: [(fraction: Double, ink: Ink)],
        from: (x: Double, y: Double),
        to: (x: Double, y: Double)
    ) {
        let colors = stops.map { tbw_stop(position: Float($0.fraction), color: $0.ink.color) }
        tbw_canvas_fill_path(
            handle, segments, segments.count, evenOdd ? 1 : 0, colors, colors.count, from.x, from.y, to.x, to.y
        )
    }

    func stroke(_ segments: [tbw_segment], width: Double, _ ink: Ink) {
        tbw_canvas_stroke_path(handle, segments, segments.count, width, ink.color)
    }

    func text(_ text: TextLayout, x: Double, y: Double, underlined: Bool = false, _ ink: Ink) {
        tbw_canvas_draw_text(handle, text.handle, x, y, underlined ? 1 : 0, ink.color)
    }

    /// What `body` draws, moved and scaled.
    func moved(x: Double, y: Double, scale: Double = 1, _ body: () -> Void) {
        tbw_canvas_push_transform(handle, x, y, scale)
        body()
        tbw_canvas_pop_transform(handle)
    }

    func clipped(to rect: Rect, _ body: () -> Void) {
        tbw_canvas_push_clip(handle, rect)
        body()
        tbw_canvas_pop_clip(handle)
    }

    func faded(_ opacity: Double, _ body: () -> Void) {
        guard opacity < 1 else { return body() }
        tbw_canvas_push_opacity(handle, Rect(x: -4, y: -4, width: width + 8, height: height + 8), opacity)
        body()
        tbw_canvas_pop_opacity(handle)
    }

    /// Everything drawn by `body`, except between two x positions.
    func leavingOut(_ gap: ClosedRange<Double>?, _ body: () -> Void) {
        guard let gap else { return body() }
        clipped(to: Rect(x: 0, y: 0, width: max(0, gap.lowerBound), height: height), body)
        clipped(to: Rect(x: gap.upperBound, y: 0, width: max(0, width - gap.upperBound), height: height), body)
    }
}

/// Text laid out once; freed with its last use.
final class TextLayout {
    let handle: OpaquePointer?
    let size: Size

    /// - Parameter width: `nil` is as wide as the text.
    init(_ text: String, _ style: TextStyle, width: Double? = nil, wraps: Bool = false) {
        handle = tbw_text_create(text, style.font, width ?? -1, wraps ? 1 : 0)
        let measured = tbw_text_measure(handle)
        size = Size(width: measured.width, height: measured.height)
    }

    deinit { tbw_text_free(handle) }
}

/// The sizes of the design; every text has one of these.
enum TextStyle {
    case hero, headline, dialogTitle, stat, title, strong, body, caption, captionStrong
    case symbol(Double)

    var font: tbw_font {
        switch self {
        case .hero: font(52, 60, 600, family: tbw_family_display, tracking: -1.56)
        case .headline: font(28, 36, 600, family: tbw_family_display, tracking: -0.42)
        case .dialogTitle: font(20, 28, 600, family: tbw_family_display)
        case .stat: font(18, 24, 600, family: tbw_family_display)
        case .title, .strong: font(14, 20, 600)
        case .body: font(14, 20, 400)
        case .caption: font(12, 16, 400)
        case .captionStrong: font(12, 16, 600)
        case let .symbol(size): font(size, size, 400, family: tbw_family_symbols)
        }
    }

    private func font(
        _ size: Double, _ lineHeight: Double, _ weight: Int32, family: tbw_family = tbw_family_text, tracking: Double = 0
    ) -> tbw_font {
        tbw_font(family: family, size: size, line_height: lineHeight, weight: weight, tracking: tracking)
    }
}
