import CGtk
import TokenboardAppLogic
import TokenboardCore

/// The window's pictures. Each reads the theme as it draws, so a change of colours only needs a redraw.
@MainActor
struct Charts {
    static let timelineHeight = 56.0
    static let weekBarHeight = 64.0
    /// The now marker reaches this far above the highest ridge.
    private static let markerRise = 4.0

    let theme: Theme

    // MARK: The day

    /// The day's focus as ridges on the hour line, higher where the pace was higher.
    func timeline(_ timeline: WorkdayTimeline) -> Widget {
        let theme = theme
        let area = Widget.drawing(height: Int(Self.timelineHeight + Self.markerRise)) { canvas in
            let marker = timeline.nowFraction.map { min(canvas.width - 2, canvas.width * $0) }
            // Room on both sides of the marker sets it apart from a block that is still running.
            canvas.leavingOut(marker.map { ($0 - 2)...($0 + 4) }) {
                canvas.bar(x: 0, y: canvas.height - 1.5, width: canvas.width, height: 1.5, radius: 0.75, theme.palette.dim)
                for block in timeline.blocks { ridge(block, on: canvas) }
            }
            if let marker {
                canvas.bar(x: marker, y: 0, width: 2, height: canvas.height, radius: 1, theme.palette.text)
            }
        }
        area.tips { x, width in
            timeline.blocks.first { block in
                let ridge = WorkdayRidge(block: block, width: width)
                return x >= ridge.start && x <= ridge.end
            }?.title
        }
        return area
    }

    private func ridge(_ block: WorkdayTimelineBlock, on canvas: Canvas) {
        let ridge = WorkdayRidge(block: block, width: canvas.width)
        cairo_move_to(canvas.context, ridge.start, canvas.height)
        for point in ridge.points {
            cairo_line_to(canvas.context, point.x, canvas.height - Self.timelineHeight * point.height)
        }
        cairo_line_to(canvas.context, ridge.end, canvas.height)
        cairo_close_path(canvas.context)
        if block.density.isEmpty {
            canvas.fill(theme.palette.project(block.projectIndex))
        } else {
            canvas.fill(
                theme.palette.gradient(block.density, theme.densityColors), from: (ridge.start, 0), to: (ridge.end, 0)
            )
        }
    }

    func hours(_ marks: [WorkdayTimelineMark]) -> Widget {
        Widget.drawing(height: 16) { canvas in
            for (index, mark) in marks.enumerated() {
                let anchor: Canvas.Anchor = index == 0 ? .leading : index == marks.count - 1 ? .trailing : .center
                canvas.text(mark.label, x: canvas.width * mark.fraction, y: 0, anchor: anchor)
            }
        }.styled("caption quiet")
    }

    func densityBar(_ tier: WorkDensityTier) -> Widget {
        let theme = theme
        return Widget.drawing(height: 5) { canvas in
            canvas.bar(
                x: 0, y: 0, width: canvas.width, height: canvas.height, radius: 2.5,
                theme.palette.density(tier, theme.densityColors)
            )
        }
    }

    // MARK: Load

    /// A thin track with an amount on it, the usual behind or beside it, and an orange tick at the limit.
    func meter(
        fill: Double,
        band: ClosedRange<Double>? = nil,
        usual: Double? = nil,
        isWarning: Bool,
        limit: Double
    ) -> Widget {
        let theme = theme
        return Widget.drawing(height: 12) { canvas in
            let palette = theme.palette, width = canvas.width
            @MainActor func bar(_ start: Double, _ length: Double, _ ink: Ink) {
                canvas.bar(x: start, y: 3, width: length, height: 6, radius: 3, ink)
            }
            @MainActor func tick(_ fraction: Double, _ ink: Ink) {
                canvas.bar(x: min(width - 2, width * fraction), y: 0, width: 2, height: 12, radius: 1, ink)
            }
            bar(0, width, palette.press)
            if let band {
                bar(width * band.lowerBound, max(2, width * (band.upperBound - band.lowerBound)), palette.dim)
            }
            if fill > 0 { bar(0, max(6, width * fill), isWarning ? palette.warning : palette.quietText) }
            if let usual { tick(usual, palette.quietText) }
            tick(limit, palette.warning)
        }
    }

    // MARK: The week

    func miniWeek(_ week: [WorkdayStripDay]) -> Widget {
        let theme = theme
        return Widget.drawing(width: week.count * 6 - 2, height: 16) { canvas in
            for (index, day) in week.enumerated() {
                let height = max(2, canvas.height * day.heightFraction)
                canvas.bar(
                    x: Double(index) * 6, y: canvas.height - height, width: 4, height: height, radius: 1.5,
                    day.isSelected ? theme.palette.density(.dense, theme.densityColors) : theme.palette.dim
                )
            }
        }.aligned(nil, GTK_ALIGN_CENTER)
    }

    /// Only the selected day takes the density colours; the others stay neutral, so the row reads as heights first.
    func weekBar(_ day: WorkdayStripDay) -> Widget {
        let theme = theme
        return Widget.drawing(height: Int(Self.weekBarHeight)) { canvas in
            let height = max(3, canvas.height * day.heightFraction), top = canvas.height - height
            canvas.roundedRectangle(x: 0, y: top, width: canvas.width, height: height, radius: 5)
            if day.isSelected, !day.density.isEmpty {
                canvas.fill(
                    theme.palette.gradient(day.density, theme.densityColors), from: (0, canvas.height), to: (0, top)
                )
            } else {
                canvas.fill(day.isSelected ? theme.palette.quietText : theme.palette.dim)
            }
        }
    }

    /// Five weekly values, this week's strong and the earlier ones dim; gaps stay empty.
    func sparkline(_ values: [Double?]) -> Widget {
        let theme = theme
        return Widget.drawing(width: 44, height: 18) { canvas in
            let step = canvas.width / Double(max(values.count, 1))
            for (index, value) in values.enumerated() {
                guard let value else { continue }
                let height = max(1.5, canvas.height * value)
                canvas.bar(
                    x: Double(index) * step + 1, y: canvas.height - height, width: max(1, step - 2), height: height, radius: 1,
                    index == values.count - 1 ? theme.palette.text : theme.palette.dim
                )
            }
        }.aligned(GTK_ALIGN_END, GTK_ALIGN_CENTER)
    }

    func hoursOfDay(_ peak: WorkdayInsightPeak) -> Widget {
        let theme = theme
        return Widget.drawing(height: 10) { canvas in
            let step = (canvas.width + 1) / Double(peak.strengths.count)
            for (hour, strength) in peak.strengths.enumerated() {
                canvas.bar(
                    x: Double(hour) * step, y: 0, width: step - 1, height: canvas.height, radius: 1,
                    peak.isPeak[hour]
                        ? theme.palette.density(.dense, theme.densityColors)
                        : theme.palette.text.opacity(0.12 + 0.6 * strength)
                )
            }
        }
    }

    // MARK: Marks

    func dot(_ size: Int = 8, _ ink: @escaping @MainActor (Palette) -> Ink) -> Widget {
        let theme = theme
        return Widget.drawing(width: size, height: size) { canvas in
            canvas.bar(x: 0, y: 0, width: canvas.width, height: canvas.height, radius: canvas.width / 2, ink(theme.palette))
        }.aligned(nil, GTK_ALIGN_CENTER)
    }

    func logo(_ maker: ModelMaker?) -> Widget {
        let theme = theme
        let mark = maker.flatMap(ModelMark.init)
        return Widget.drawing(width: 15, height: 15) { canvas in
            if let mark {
                canvas.path(mark.path, side: ModelMark.side)
                cairo_set_fill_rule(canvas.context, CAIRO_FILL_RULE_EVEN_ODD)
                canvas.fill(mark.color.map { Ink($0) } ?? theme.palette.text)
            } else if maker != nil {
                canvas.roundedRectangle(x: 2, y: 2, width: canvas.width - 4, height: canvas.height - 4, radius: 3)
                canvas.stroke(theme.palette.quietText, width: 1.3)
            }
        }.aligned(nil, GTK_ALIGN_CENTER)
    }

    /// A coin, which no icon theme has.
    func coin() -> Widget {
        let theme = theme
        return Widget.drawing(width: 16, height: 16) { canvas in
            canvas.path("""
            M14.7 8A6.7 6.7 0 1 1 1.3 8A6.7 6.7 0 1 1 14.7 8Z M8 4V12 M10 5.9C9.6 5.2 8.9 4.9 8 4.9C6.8 4.9 5.9 5.5 5.9 6.4 \
            C5.9 8.6 10.2 7.3 10.2 9.6C10.2 10.6 9.25 11.15 8 11.15C7 11.15 6.2 10.75 5.8 10
            """, side: 16)
            canvas.stroke(theme.palette.quietText, width: 1.6)
        }.aligned(nil, GTK_ALIGN_CENTER)
    }
}
