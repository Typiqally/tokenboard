import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardWindowsSystem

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

    /// Over the whole canvas.
    func icon(_ icon: LookIcon, _ ink: Ink) {
        let scale = width / LookIcon.side
        moved(x: 0, y: 0, scale: scale) {
            for shape in icon.shapes {
                switch shape {
                case let .line(data): stroke(Outlines.path(data), width: icon.lineWidth / scale, ink)
                case let .filled(data): fill(Outlines.path(data), evenOdd: true, ink)
                case let .dots(data, width): stroke(Outlines.path(data), width: width, ink)
                }
            }
        }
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
    init(_ text: String, _ style: LookText, width: Double? = nil, wraps: Bool = false) {
        handle = style.withFont { tbw_text_create(text, $0, width ?? -1, wraps ? 1 : 0) }
        let measured = tbw_text_measure(handle)
        size = Size(width: measured.width, height: measured.height)
    }

    deinit { tbw_text_free(handle) }
}

/// Path data read once: icons and logos stay the same all day.
@MainActor
enum Outlines {
    private static var paths: [String: [tbw_segment]] = [:]

    static func path(_ data: String) -> [tbw_segment] {
        if let path = paths[data] { return path }
        let path = PathData(data).segments
        paths[data] = path
        return path
    }
}

/// The fonts that come with the app. Only this program sees them.
@MainActor
enum Fonts {
    private static var loaded: Set<String> = []

    /// Call before the first window opens. Without them, text takes Windows' own font.
    static func load(from folder: URL) {
        for file in LookFonts.files {
            let path = folder.appending(path: file)
            guard loaded.insert(path.path).inserted, FileManager.default.isReadableFile(atPath: path.path) else { continue }
            tbw_add_font(path.nativePath)
        }
    }
}

extension LookText {
    /// Calls `body` with the font as the drawing code takes it.
    func withFont<Result>(_ body: (tbw_font) -> Result) -> Result {
        let font = font
        return (font.isDisplay ? LookFonts.displayFamily : LookFonts.textFamily).withCString { family in
            body(tbw_font(
                family: family, size: font.size, line_height: font.lineHeight, baseline: font.baseline,
                weight: Int32(font.weight), tracking: font.tracking * font.size
            ))
        }
    }
}
