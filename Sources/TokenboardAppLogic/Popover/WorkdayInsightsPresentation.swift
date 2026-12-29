import Foundation
import TokenboardCore

/// One stat on the Insights tab: this window's value, a five-window mini chart and the change against the typical.
package struct WorkdayInsightCell: Equatable, Sendable, Identifiable {
    package let stat: WorkInsightStat
    package let title: String
    /// `—` when the window has too little data.
    package let valueTitle: String
    package let unitTitle: String?
    /// Oldest first, this window last, each scaled to the tallest; `nil` leaves a gap.
    package let bars: [Double?]
    /// `↑ 73%`; `nil` while learning or without a value.
    package let changeTitle: String?
    /// `vs typical 185M`, or why there is no comparison yet.
    package let detailTitle: String
    package let isUnusual: Bool
    package let help: String
    package let accessibilityLabel: String

    package var id: WorkInsightStat { stat }
}

/// Graded focus by local hour, with the busiest four hours marked.
package struct WorkdayInsightPeak: Equatable, Sendable {
    package let title: String
    /// 24 strengths in 0…1, one per local hour.
    package let strengths: [Double]
    package let isPeak: [Bool]
    package let accessibilityLabel: String
}

package struct WorkdayInsightNote: Equatable, Sendable {
    package enum Tone: Equatable, Sendable {
        /// Something got costlier: orange, like other above-typical marks.
        case warning
        /// A good stretch: the dense colour.
        case positive
        case neutral
    }

    package let tone: Tone
    package let text: String
}

package struct WorkdayInsightsPresentation: Equatable, Sendable {
    /// `Last 7 days`, or `7 days to Fri 27 Nov` for an earlier day.
    package let rangeTitle: String
    /// Three rows of two: tokens with lines, prompts with tool calls, then deep stretches with peak hours.
    package let pairs: [[WorkdayInsightCell]]
    package let deepStretches: WorkdayInsightCell
    package let peak: WorkdayInsightPeak?
    package let note: WorkdayInsightNote?
    /// Shown above the rows while no stat has a typical yet.
    package let learningMessage: String?

    package static func make(
        history: WorkInsightHistory?,
        gitLines: GitLinesLoadState,
        dayStart: Date,
        isToday: Bool,
        calendar: Calendar
    ) -> WorkdayInsightsPresentation? {
        guard let history else { return nil }
        let snapshot: GitLineSnapshot? = if case let .counted(snapshot) = gitLines { snapshot } else { nil }
        guard let report = WorkInsightCalculator().report(
            history: history,
            endingOn: dayStart,
            calendar: calendar,
            lines: { snapshot?.changedLines(in: $0) }
        ) else { return nil }
        func cell(_ stat: WorkInsightStat) -> WorkdayInsightCell {
            Self.cell(report.insights[stat], stat: stat, gitLines: gitLines)
        }
        let learningWindows = report.insights.values.map(\.earlierWindowCount).max() ?? 0
        let allLearning = report.insights.values.allSatisfy(\.isLearning)
        return WorkdayInsightsPresentation(
            rangeTitle: isToday
                ? "Last 7 days"
                : "7 days to \(WorkdayPopoverPresentation.shortDayTitle(dayStart, calendar: calendar))",
            pairs: [
                [cell(.tokensPerFocusHour), cell(.linesPerMillionTokens)],
                [cell(.promptsPerFocusHour), cell(.toolCallsPerPrompt)],
            ],
            deepStretches: cell(.deepStretches),
            peak: report.peak.map(peak),
            note: report.note.map(note),
            learningMessage: allLearning
                ? "Comparisons start after three weeks (\(min(learningWindows, WorkInsightPolicy.minimumTypicalWindowCount)) of 3)"
                : nil
        )
    }

    // MARK: - Cells

    package static func title(_ stat: WorkInsightStat) -> String {
        switch stat {
        case .tokensPerFocusHour: "Tokens per hour"
        case .linesPerMillionTokens: "Lines per M tokens"
        case .promptsPerFocusHour: "Prompts per hour"
        case .toolCallsPerPrompt: "Tool calls per prompt"
        case .deepStretches: "Deep stretches"
        }
    }

    private static func explanation(_ stat: WorkInsightStat) -> String {
        switch stat {
        case .tokensPerFocusHour: "All tokens per hour of graded focus."
        case .linesPerMillionTokens: "Lines added and removed in your commits (git) per million tokens."
        case .promptsPerFocusHour: "Prompts you typed per hour of graded focus; notifications and messages from other sessions are left out."
        case .toolCallsPerPrompt: "Tool calls the agents made per prompt you typed."
        case .deepStretches: "Dense stretches of 90 minutes or more."
        }
    }

    package static func format(_ value: Double, _ stat: WorkInsightStat) -> String {
        switch stat {
        case .tokensPerFocusHour:
            return compact(value)
        case .linesPerMillionTokens, .promptsPerFocusHour, .deepStretches:
            // Deep stretches are whole, but their typical can be a median halfway between two windows.
            return value >= 100 || value == value.rounded()
                ? "\(Int(value.rounded()))"
                : value.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX")))
        case .toolCallsPerPrompt:
            return "\(Int(value.rounded()))"
        }
    }

    /// `850k`, `198M`, `1.2B`: two or three significant figures.
    package static func compact(_ value: Double) -> String {
        let units: [(Double, String)] = [(1e9, "B"), (1e6, "M"), (1e3, "k")]
        for (scale, suffix) in units where value >= scale {
            let scaled = value / scale
            let text = scaled >= 10
                ? "\(Int(scaled.rounded()))"
                : scaled.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX")))
            return text + suffix
        }
        return "\(Int(value.rounded()))"
    }

    package static func changeTitle(_ change: Double) -> String {
        let percent = Int((abs(change) * 100).rounded())
        let arrow = percent < 5 ? "→" : change > 0 ? "↑" : "↓"
        return "\(arrow) \(percent)%"
    }

    private static func spokenChange(_ change: Double) -> String {
        let percent = Int((abs(change) * 100).rounded())
        if percent < 5 { return "about the same as" }
        return "\(change > 0 ? "up" : "down") \(percent)% against"
    }

    private static func cell(_ insight: WorkInsight?, stat: WorkInsightStat, gitLines: GitLinesLoadState) -> WorkdayInsightCell {
        let title = title(stat)
        let unit = stat == .deepStretches ? "× 90m+" : nil
        guard let insight else {
            return WorkdayInsightCell(stat: stat, title: title, valueTitle: "—", unitTitle: unit, bars: [],
                                      changeTitle: nil, detailTitle: "No data", isUnusual: false,
                                      help: explanation(stat), accessibilityLabel: "\(title), no data")
        }
        let tallest = insight.series.compactMap { $0 }.max() ?? 0
        let bars = insight.series.map { value in value.map { tallest > 0 ? $0 / tallest : 0 } }
        guard let current = insight.current else {
            let reason = missingReason(stat, gitLines: gitLines)
            return WorkdayInsightCell(stat: stat, title: title, valueTitle: "—", unitTitle: unit, bars: bars,
                                      changeTitle: nil, detailTitle: reason, isUnusual: false,
                                      help: explanation(stat), accessibilityLabel: "\(title), \(reason.lowercased())")
        }
        let value = format(current, stat)
        let spokenValue = unit == nil ? value : "\(value) of 90 minutes or more"
        guard let typical = insight.typical, let change = insight.change else {
            let learning = "learning, \(min(insight.earlierWindowCount, 3)) of 3 weeks"
            return WorkdayInsightCell(stat: stat, title: title, valueTitle: value, unitTitle: unit, bars: bars,
                                      changeTitle: nil, detailTitle: learning, isUnusual: false,
                                      help: "\(explanation(stat)) Your typical appears after three weeks.",
                                      accessibilityLabel: "\(title), \(spokenValue), \(learning)")
        }
        let typicalTitle = format(typical, stat)
        return WorkdayInsightCell(
            stat: stat,
            title: title,
            valueTitle: value,
            unitTitle: unit,
            bars: bars,
            changeTitle: changeTitle(change),
            detailTitle: "vs typical \(typicalTitle)",
            isUnusual: insight.isUnusual,
            help: "\(explanation(stat)) Typical: the median of the four 7-day periods before.",
            accessibilityLabel: "\(title), \(spokenValue), \(spokenChange(change)) your typical \(typicalTitle)"
        )
    }

    private static func missingReason(_ stat: WorkInsightStat, gitLines: GitLinesLoadState) -> String {
        if stat == .linesPerMillionTokens {
            switch gitLines {
            case .off: return "Git counting off"
            case .loading: return "Reading git…"
            case .unavailable: return "Git unavailable"
            case .counted: break
            }
        }
        return stat == .deepStretches ? "Not counted yet" : "Not enough data"
    }

    // MARK: - Peak and note

    private static func peak(_ peak: TokenboardCore.WorkInsightPeak) -> WorkdayInsightPeak {
        let tallest = peak.minutesByHour.max() ?? 0
        let title = "\(hour(peak.startHour))–\(hour(peak.endHour))"
        return WorkdayInsightPeak(
            title: title,
            strengths: peak.minutesByHour.map { tallest > 0 ? $0 / tallest : 0 },
            isPeak: (0..<24).map(peak.contains(hour:)),
            accessibilityLabel: "Peak hours \(hour(peak.startHour)):00 to \(hour(peak.endHour)):00"
        )
    }

    private static func hour(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    package static func note(_ note: TokenboardCore.WorkInsightNote) -> WorkdayInsightNote {
        switch note {
        case let .costlierChanges(tokens, lines):
            return WorkdayInsightNote(
                tone: .warning,
                text: "Tokens per hour \(signed(tokens.change)) while lines per million tokens \(signed(lines.change)): "
                    + "long conversations cost more per change."
            )
        case let .unusual(insight):
            let weeks = insight.earlierWindowCount + 1
            if insight.stat == .deepStretches, insight.isHighestInSeries, let current = insight.current {
                let count = Int(current.rounded())
                return WorkdayInsightNote(
                    tone: .positive,
                    text: "\(count) deep stretch\(count == 1 ? "" : "es"), your most in \(weeks) weeks."
                )
            }
            let title = title(insight.stat)
            let typical = insight.typical.map { format($0, insight.stat) } ?? "—"
            return WorkdayInsightNote(
                tone: .neutral,
                text: "\(title) \(signed(insight.change)) against your typical \(typical)."
            )
        }
    }

    private static func signed(_ change: Double?) -> String {
        guard let change else { return "—" }
        let percent = Int((abs(change) * 100).rounded())
        return "\(change >= 0 ? "+" : "−")\(percent)%"
    }
}
