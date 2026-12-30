import CWindowsUI
import TokenboardAppLogic
import TokenboardCore

/// The window's pictures, from the shared outlines and colours.
@MainActor
struct Charts {
    static let timelineHeight = 56.0
    static let weekBarHeight = 64.0
    /// The now marker reaches this far above the highest ridge.
    private static let markerRise = 4.0

    let palette: Palette
    let scheme: DensityColorScheme

    init(_ theme: Theme) {
        palette = theme.palette
        scheme = theme.densityColors
    }

    // MARK: The day

    /// The day's focus as ridges on the hour line, higher where the pace was higher.
    func timeline(_ timeline: WorkdayTimeline) -> View {
        let palette = palette, scheme = scheme
        let drawing = Drawing(height: Self.timelineHeight + Self.markerRise) { canvas in
            let marker = timeline.nowFraction.map { min(canvas.width - 2, canvas.width * $0) }
            // Room on both sides of the marker sets it apart from a block that is still running.
            canvas.leavingOut(marker.map { ($0 - 2)...($0 + 4) }) {
                canvas.bar(x: 0, y: canvas.height - 1.5, width: canvas.width, height: 1.5, radius: 0.75, palette.dim)
                for block in timeline.blocks { Self.ridge(block, on: canvas, palette, scheme) }
            }
            if let marker { canvas.bar(x: marker, y: 0, width: 2, height: canvas.height, radius: 1, palette.text) }
        }
        drawing.tips = { x, width in
            for block in timeline.blocks {
                let ridge = WorkdayRidge(block: block, width: width)
                if x >= ridge.start, x <= ridge.end { return (block.title, ridge.start...ridge.end) }
            }
            return nil
        }
        return drawing
    }

    private static func ridge(_ block: WorkdayTimelineBlock, on canvas: Canvas, _ palette: Palette, _ scheme: DensityColorScheme) {
        let ridge = WorkdayRidge(block: block, width: canvas.width)
        let outline = [tbw_segment(tbw_segment_move, [ridge.start, canvas.height])]
            + ridge.points.map { tbw_segment(tbw_segment_line, [$0.x, canvas.height - timelineHeight * $0.height]) }
            + [tbw_segment(tbw_segment_line, [ridge.end, canvas.height]), tbw_segment(tbw_segment_close, [])]
        if block.density.isEmpty {
            canvas.fill(outline, palette.project(block.projectIndex))
        } else {
            canvas.fill(outline, palette.gradient(block.density, scheme), from: (ridge.start, 0), to: (ridge.end, 0))
        }
    }

    func hours(_ marks: [WorkdayTimelineMark]) -> View {
        let ink = palette.quietText
        let labels = marks.map { (TextLayout($0.label, .caption), $0.fraction) }
        return Drawing(height: 16) { canvas in
            for (index, (label, fraction)) in labels.enumerated() {
                let share = index == 0 ? 0 : index == labels.count - 1 ? 1 : 0.5
                canvas.text(label, x: canvas.width * fraction - label.size.width * share, y: 0, ink)
            }
        }
    }

    func densityBar(_ tier: WorkDensityTier) -> View {
        let ink = palette.density(tier, scheme)
        return Drawing(height: 4) { $0.bar(x: 0, y: 0, width: $0.width, height: 4, radius: 2, ink) }
    }

    // MARK: Load

    /// A thin track with an amount on it, the usual behind or beside it, and an orange tick at the limit.
    func meter(
        fill: Double, band: ClosedRange<Double>? = nil, usual: Double? = nil, isWarning: Bool, limit: Double
    ) -> View {
        let palette = palette
        return Drawing(height: 12) { canvas in
            let width = canvas.width
            @MainActor func bar(_ start: Double, _ length: Double, _ ink: Ink) {
                canvas.bar(x: start, y: 3, width: length, height: 6, radius: 3, ink)
            }
            @MainActor func tick(_ fraction: Double, _ ink: Ink) {
                canvas.bar(x: min(width - 2, width * fraction), y: 0, width: 2, height: 12, radius: 1, ink)
            }
            bar(0, width, palette.press)
            if let band { bar(width * band.lowerBound, max(2, width * (band.upperBound - band.lowerBound)), palette.dim) }
            if fill > 0 { bar(0, max(6, width * fill), isWarning ? palette.warning : palette.quietText) }
            if let usual { tick(usual, palette.quietText) }
            tick(limit, palette.warning)
        }
    }

    // MARK: The week

    func miniWeek(_ week: [WorkdayStripDay]) -> View {
        let selected = palette.density(.dense, scheme), other = palette.dim
        return Drawing(width: Double(week.count * 6 - 2), height: 16) { canvas in
            for (index, day) in week.enumerated() {
                let height = max(2, canvas.height * day.heightFraction)
                canvas.bar(
                    x: Double(index) * 6, y: canvas.height - height, width: 4, height: height, radius: 1.5,
                    day.isSelected ? selected : other
                )
            }
        }
    }

    /// Only the selected day takes the density colours; the others stay neutral, so the row reads as heights first.
    func weekBar(_ day: WorkdayStripDay) -> View {
        let palette = palette, scheme = scheme
        return Drawing(height: Self.weekBarHeight) { canvas in
            let height = max(3, canvas.height * day.heightFraction), top = canvas.height - height
            guard day.isSelected, !day.density.isEmpty else {
                let ink = day.isSelected ? palette.quietText : palette.dim
                return canvas.bar(x: 0, y: top, width: canvas.width, height: height, radius: 4, ink)
            }
            canvas.fill(
                Outline.rounded(width: canvas.width, top: top, bottom: canvas.height, radius: min(4, height / 2)),
                palette.gradient(day.density, scheme), from: (0, canvas.height), to: (0, top)
            )
        }
    }

    /// Five weekly values, this week's strong and the earlier ones dim; gaps stay empty.
    func sparkline(_ values: [Double?]) -> View {
        let palette = palette
        return Drawing(width: 44, height: 18) { canvas in
            let step = canvas.width / Double(max(values.count, 1))
            for (index, value) in values.enumerated() {
                guard let value else { continue }
                let height = max(1.5, canvas.height * value)
                canvas.bar(
                    x: Double(index) * step + 1, y: canvas.height - height, width: max(1, step - 2), height: height, radius: 1,
                    index == values.count - 1 ? palette.text : palette.dim
                )
            }
        }
    }

    func hoursOfDay(_ peak: WorkdayInsightPeak) -> View {
        let palette = palette, strong = palette.density(.dense, scheme)
        return Drawing(height: 10) { canvas in
            let step = (canvas.width + 1) / Double(peak.strengths.count)
            for (hour, strength) in peak.strengths.enumerated() {
                canvas.bar(
                    x: Double(hour) * step, y: 0, width: step - 1, height: canvas.height, radius: 1,
                    peak.isPeak[hour] ? strong : palette.text.opacity(0.12 + 0.6 * strength)
                )
            }
        }
    }
}

enum Outline {
    /// A rounded rectangle from the left edge, for a gradient to fill.
    static func rounded(width: Double, top: Double, bottom: Double, radius: Double) -> [tbw_segment] {
        func line(_ x: Double, _ y: Double) -> tbw_segment { tbw_segment(tbw_segment_line, [x, y]) }
        func corner(_ x: Double, _ y: Double) -> tbw_segment { tbw_segment(tbw_segment_arc, [radius, radius, 0, 0, 1, x, y]) }
        return [
            tbw_segment(tbw_segment_move, [radius, top]), line(width - radius, top), corner(width, top + radius),
            line(width, bottom - radius), corner(width - radius, bottom), line(radius, bottom), corner(0, bottom - radius),
            line(0, top + radius), corner(radius, top), tbw_segment(tbw_segment_close, []),
        ]
    }
}
