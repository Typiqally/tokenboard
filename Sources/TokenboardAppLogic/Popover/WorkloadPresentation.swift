import Foundation
import TokenboardCore

/// The pace meter on the Pace page: the selected day's estimated focus against the user's typical band.
package struct WorkloadPacePresentation: Equatable, Sendable {
    package enum Standing: Equatable, Sendable {
        case learning(days: Int, of: Int)
        case lighter
        case within
        case above
        case heavy
    }

    package let standing: Standing
    package let fillFraction: Double
    /// The typical band, as fractions of the meter; `nil` while learning.
    package let bandFractions: ClosedRange<Double>?
    package let limitFraction: Double
    /// Whether the fill and the leading word carry the warning colour.
    package let isAboveTypical: Bool
    package let label: String
    /// The word of `label` drawn in the warning colour, if any.
    package let emphasis: String?
    /// The typical band and the daily limit, under the meter.
    package let detail: String
    package let accessibilityLabel: String
}

package struct WorkloadBannerPresentation: Equatable, Sendable {
    package let kind: WorkloadNudgeKind
    package let symbol: String
    package let title: String
    package let message: String
    /// The nudge in a few words, for the popover's one-line row. Notifications and the tooltip use the full text.
    package let rowTitle: String
    package let actionTitle: String

    package var accessibilityLabel: String { "\(title). \(message)" }
}

/// The quiet line shown on today when there is no nudge: the block in progress and when a break is due.
package struct WorkloadBlockLinePresentation: Equatable, Sendable {
    /// `Break suggested in 20m`, or the block's length when no break is ahead.
    package let rowTitle: String
    package let text: String
    package let accessibilityLabel: String
}

/// "This week" load: work span so far against the usual week and the weekly limit.
package struct WorkloadWeekPresentation: Equatable, Sendable {
    package let value: String
    package let lacksRestDay: Bool
    package let detail: String
    package let fillFraction: Double
    package let usualFraction: Double?
    package let limitFraction: Double
    package let isOverLimit: Bool
    /// `At your 48h limit, no rest day`: shown under the meter only when something is off.
    package let warning: String?
    package let accessibilityLabel: String
}

package struct WorkloadPresentation: Equatable, Sendable {
    package let pace: WorkloadPacePresentation
    package let banner: WorkloadBannerPresentation?
    package let blockLine: WorkloadBlockLinePresentation?
    package let week: WorkloadWeekPresentation

    /// - Parameters:
    ///   - selectedDay: start of the local day the popover shows. The nudge and block line appear only on today.
    package static func make(
        assessment: WorkloadAssessment,
        settings: WorkloadSettings,
        selectedDay: Date,
        now: Date,
        calendar: Calendar
    ) -> WorkloadPresentation {
        let isToday = calendar.isDate(selectedDay, inSameDayAs: now)
        // The guard counts workdays (04:00 to 04:00); today is the workday in progress.
        let workday = isToday ? assessment.days.last : assessment.day(on: selectedDay, calendar: calendar)
        let focus = workday?.focusMinutes ?? 0
        let banner: WorkloadBannerPresentation? = isToday
            ? assessment.nudge.map { Self.banner($0, settings: settings) }
            : nil
        return WorkloadPresentation(
            pace: pace(focusMinutes: focus, baseline: assessment.baseline, settings: settings),
            banner: banner,
            blockLine: isToday && banner == nil
                ? Self.blockLine(assessment.today, baseline: assessment.baseline, settings: settings)
                : nil,
            week: week(assessment.week, baseline: assessment.baseline, settings: settings)
        )
    }

    // MARK: Pace

    package static func pace(
        focusMinutes focus: Int,
        baseline: WorkloadBaseline,
        settings: WorkloadSettings
    ) -> WorkloadPacePresentation {
        let limit = settings.dailyLimitMinutes
        let band = baseline.typicalFocusMinutes
        let scale = Double(max(limit * 5 / 4, (band?.upperBound ?? 0) * 5 / 4, focus * 21 / 20, 1))
        func fraction(_ minutes: Int) -> Double { min(Double(minutes) / scale, 1) }
        let limitTitle = "limit \(hours(limit))"
        let spokenFocus = "Estimated focus \(WorkdayPopoverPresentation.spokenDuration(focus))"
        let spokenLimit = "Daily limit \(WorkdayPopoverPresentation.spokenDuration(limit)) of work"

        guard let band, !baseline.isLearning else {
            let days = min(baseline.sampleDayCount, WorkloadPolicy.learningDayCount)
            let label = "Learning your rhythm, \(days) of \(WorkloadPolicy.learningDayCount) days"
            return WorkloadPacePresentation(
                standing: .learning(days: days, of: WorkloadPolicy.learningDayCount),
                fillFraction: fraction(focus),
                bandFractions: nil,
                limitFraction: fraction(limit),
                isAboveTypical: false,
                label: label,
                emphasis: nil,
                detail: limitTitle,
                accessibilityLabel: "\(spokenFocus). \(label). \(spokenLimit)."
            )
        }
        let standing: WorkloadPacePresentation.Standing
        let label: String
        let emphasis: String?
        if let heavy = baseline.heavyFocusMinutes, focus > heavy {
            (standing, label, emphasis) = (.heavy, "Heavy day for you", "Heavy")
        } else if focus > band.upperBound {
            (standing, label, emphasis) = (.above, "Above your typical day", "Above")
        } else if focus < band.lowerBound {
            (standing, label, emphasis) = (.lighter, "Lighter than usual", nil)
        } else {
            (standing, label, emphasis) = (.within, "Within your typical day", nil)
        }
        let bandTitle = "\(ValueFormatter.duration(minutes: band.lowerBound))–\(ValueFormatter.duration(minutes: band.upperBound))"
        let spokenBand = "your typical estimated focus is \(WorkdayPopoverPresentation.spokenDuration(band.lowerBound)) to \(WorkdayPopoverPresentation.spokenDuration(band.upperBound))"
        return WorkloadPacePresentation(
            standing: standing,
            fillFraction: fraction(focus),
            bandFractions: fraction(band.lowerBound)...fraction(band.upperBound),
            limitFraction: fraction(limit),
            isAboveTypical: emphasis != nil,
            label: label,
            emphasis: emphasis,
            detail: "\(bandTitle), \(limitTitle)",
            accessibilityLabel: "\(spokenFocus). \(label); \(spokenBand). \(spokenLimit)."
        )
    }

    // MARK: Nudge

    package static func banner(_ reason: WorkloadNudgeReason, settings: WorkloadSettings) -> WorkloadBannerPresentation {
        switch reason {
        case let .breakDue(minutes):
            return WorkloadBannerPresentation(
                kind: .breakDue,
                symbol: "cup.and.saucer",
                title: "Time for a short break",
                message: "\(ValueFormatter.duration(minutes: minutes)) without a pause. Step away for 5–10 min.",
                rowTitle: "\(ValueFormatter.duration(minutes: minutes)) without a pause",
                actionTitle: "Snooze 30m"
            )
        case let .lateEvening(usual, over):
            let message: String
            if let usual {
                let overText = over.map { " Over your typical day by \(ValueFormatter.duration(minutes: $0))." } ?? ""
                message = "You usually stop around \(clock(usual)).\(overText)"
            } else {
                message = "It's past 22:00. Winding down now helps you recover for tomorrow."
            }
            return WorkloadBannerPresentation(
                kind: .late,
                symbol: "moon",
                title: usual == nil ? "Time to wind down" : "Past your usual finish",
                message: message,
                rowTitle: usual == nil ? "Past 22:00, time to stop" : "Past your usual finish",
                actionTitle: "Done for today"
            )
        case let .longDay(span, limit):
            return WorkloadBannerPresentation(
                kind: .late,
                symbol: "moon",
                title: "Long day",
                message: "\(ValueFormatter.duration(minutes: span)) of work today, past your \(hours(limit)) daily limit.",
                rowTitle: "Long day, time to stop",
                actionTitle: "Done for today"
            )
        case let .heavyWeek(load, limit, consecutive, lacksRest):
            let hardWarning = load >= WorkloadResearch.weeklyHardWarningMinutes
            let title = lacksRest ? "Heavy week, no rest day" : hardWarning ? "Very long week" : "Heavy week"
            let lead: String
            if lacksRest, consecutive >= WorkloadResearch.consecutiveWorkDaysForRest {
                lead = "\(consecutive) days in a row and "
            } else if lacksRest {
                lead = "No day off yet and "
            } else {
                lead = ""
            }
            let reason: String
            if hardWarning {
                reason = "at the 55h where health risks rise"
            } else if limit == WorkloadResearch.weeklyLimitMinutes {
                reason = "above the 48h where extra hours stop paying off"
            } else {
                reason = "above your \(hours(limit)) weekly limit"
            }
            let loadTitle = "\(load / 60)h"
            return WorkloadBannerPresentation(
                kind: .week,
                symbol: "flag",
                title: title,
                message: "\(lead)\(loadTitle) this week — \(reason).",
                rowTitle: title,
                actionTitle: "Plan a day off"
            )
        case let .restDay(consecutive):
            return WorkloadBannerPresentation(
                kind: .week,
                symbol: "flag",
                title: "Time for a rest day",
                message: consecutive >= WorkloadResearch.consecutiveWorkDaysForRest
                    ? "\(consecutive) days in a row. A full day off helps you recover."
                    : "You worked through your days off this week. A full day off helps you recover.",
                rowTitle: "Time for a rest day",
                actionTitle: "Plan a day off"
            )
        }
    }

    package static func blockLine(
        _ today: WorkloadToday,
        baseline: WorkloadBaseline,
        settings: WorkloadSettings
    ) -> WorkloadBlockLinePresentation? {
        guard let minutes = today.blockMinutes else { return nil }
        let block = "\(ValueFormatter.duration(minutes: minutes)) in this block"
        let spokenBlock = "\(WorkdayPopoverPresentation.spokenDuration(minutes)) in this block"
        guard settings.breakReminders else {
            return WorkloadBlockLinePresentation(rowTitle: block, text: block, accessibilityLabel: spokenBlock)
        }
        let threshold = today.breakThresholdMinutes
        let source = baseline.isBreakRhythmPersonal ? " (your rhythm)" : ""
        // A snoozed break is already due: the row then says how long the block is instead of counting below zero.
        return WorkloadBlockLinePresentation(
            rowTitle: threshold > minutes
                ? "Break suggested in \(ValueFormatter.duration(minutes: threshold - minutes))"
                : block,
            text: "\(block), break suggested at \(ValueFormatter.duration(minutes: threshold))\(source)",
            accessibilityLabel: "\(spokenBlock). Break suggested at \(WorkdayPopoverPresentation.spokenDuration(threshold))\(source)."
        )
    }

    // MARK: Week

    package static func week(
        _ week: WorkloadWeek,
        baseline: WorkloadBaseline,
        settings: WorkloadSettings
    ) -> WorkloadWeekPresentation {
        let limit = settings.weeklyLimitMinutes
        let load = week.loadMinutes
        let scale = Double(max(max(limit, WorkloadResearch.weeklyHardWarningMinutes), load) * 103 / 100)
        func fraction(_ minutes: Int) -> Double { min(Double(minutes) / scale, 1) }
        let usual = baseline.usualWeekMinutes
        let detail = [usual.map { "usual \(hours($0))" }, "limit \(hours(limit))"].compactMap { $0 }.joined(separator: ", ")
        // The row and the page it stands on already say that it is this week.
        var spoken = ["\(WorkdayPopoverPresentation.spokenDuration(load)) of work"]
        if let usual { spoken.append("Your usual week is \(WorkdayPopoverPresentation.spokenDuration(Int((Double(usual) / 60).rounded()) * 60))") }
        spoken.append("Weekly limit \(WorkdayPopoverPresentation.spokenDuration(limit))")
        if week.lacksRestDay { spoken.append("No rest day yet") }
        let warning: String? = switch (load >= limit, week.lacksRestDay) {
        case (true, true): "\(load > limit ? "Past" : "At") your \(hours(limit)) limit, no rest day"
        case (true, false): "\(load > limit ? "Past" : "At") your \(hours(limit)) limit"
        case (false, true): "No rest day yet"
        case (false, false): nil
        }
        return WorkloadWeekPresentation(
            value: ValueFormatter.duration(minutes: load),
            lacksRestDay: week.lacksRestDay,
            detail: detail,
            fillFraction: fraction(load),
            usualFraction: usual.map(fraction),
            limitFraction: fraction(limit),
            isOverLimit: load >= limit,
            warning: warning,
            accessibilityLabel: spoken.joined(separator: ". ") + "."
        )
    }

    // MARK: Helpers

    /// Whole hours, rounded for display ("8h", "28h").
    package static func hours(_ minutes: Int) -> String {
        "\(Int((Double(minutes) / 60).rounded()))h"
    }

    /// A schedule minute as a local clock time; minutes past 24:00 wrap to the next morning.
    package static func clock(_ minute: Int) -> String {
        let wrapped = ((minute % 1_440) + 1_440) % 1_440
        return String(format: "%02d:%02d", wrapped / 60, wrapped % 60)
    }
}
