import Foundation

/// What is normal for this user, learned from their last 28 work days (today excluded).
public struct WorkloadBaseline: Equatable, Sendable {
    /// Work days in the sample (days with at least 30 minutes of estimated focus).
    public let sampleDayCount: Int
    /// Until 10 sample days exist only research limits apply, and every personal value below is `nil`.
    public let isLearning: Bool
    /// 25th–75th percentile of daily estimated focus.
    public let typicalFocusMinutes: ClosedRange<Int>?
    public let medianFocusMinutes: Int?
    /// Median + 2 × 1.4826 × MAD of daily estimated focus.
    public let heavyFocusMinutes: Int?
    /// 75th percentile of finish times, as a schedule minute (may pass 24:00).
    public let usualFinishMinute: Int?
    /// Median focus-block length clamped to 50–90 minutes, or the research default.
    public let breakRhythmMinutes: Int
    /// Whether `breakRhythmMinutes` comes from the user's own blocks.
    public let isBreakRhythmPersonal: Bool
    /// Median of the last four complete weekly loads.
    public let usualWeekMinutes: Int?
}

/// The local week so far.
public struct WorkloadWeek: Equatable, Sendable {
    public let interval: DateInterval
    /// Sum of daily work spans this week.
    public let loadMinutes: Int
    /// Work days in a row ending today (or yesterday, before today's work starts).
    public let consecutiveWorkDays: Int
    /// Seven work days in a row, or every expected rest day of this week so far was worked.
    public let lacksRestDay: Bool
}

/// Today in progress.
public struct WorkloadToday: Equatable, Sendable {
    public let focusMinutes: Int
    public let spanMinutes: Int
    /// The block in progress, if the user has not been idle for a real break.
    public let block: WorkloadBlock?
    public let blockMinutes: Int?
    /// Personal break rhythm with adaptation, capped at the research range.
    public let breakThresholdMinutes: Int
    public let breakDueAt: Date?
    /// Schedule minute after which work is late.
    public let lateThresholdMinute: Int
    /// Whether the threshold is the usual finish plus the margin, rather than the 22:00 research cap.
    public let isLateThresholdPersonal: Bool
    /// Activity ended at most 30 minutes ago.
    public let isStillWorking: Bool
}

public enum WorkloadNudgeReason: Equatable, Sendable {
    case breakDue(blockMinutes: Int)
    /// Past the usual finish (or 22:00). `overTypicalMinutes` is focus above the typical band, when known.
    case lateEvening(usualFinishMinute: Int?, overTypicalMinutes: Int?)
    /// Work span past the daily limit.
    case longDay(spanMinutes: Int, limitMinutes: Int)
    case heavyWeek(loadMinutes: Int, limitMinutes: Int, consecutiveWorkDays: Int, lacksRestDay: Bool)
    case restDay(consecutiveWorkDays: Int)

    /// The week concerns this nudge raises; empty for day nudges.
    public var weekConcerns: Set<WorkloadWeekConcern> {
        switch self {
        case let .heavyWeek(load, _, _, lacksRest):
            var concerns: Set<WorkloadWeekConcern> = [.overLimit]
            if lacksRest { concerns.insert(.restDay) }
            if load >= WorkloadResearch.weeklyHardWarningMinutes { concerns.insert(.hardWarning) }
            return concerns
        case .restDay:
            return [.restDay]
        case .breakDue, .lateEvening, .longDay:
            return []
        }
    }

    public var kind: WorkloadNudgeKind {
        switch self {
        case .breakDue: .breakDue
        case .lateEvening, .longDay: .late
        case .heavyWeek, .restDay: .week
        }
    }
}

public struct WorkloadAssessment: Equatable, Sendable {
    public let days: [WorkloadDay]
    public let baseline: WorkloadBaseline
    public let today: WorkloadToday
    public let week: WorkloadWeek
    /// Every triggered nudge that is not muted, in priority order. Notifications are decided per kind from
    /// this list; the popover shows only the first.
    public let active: [WorkloadNudgeReason]
    /// The single nudge to show, or `nil`.
    public var nudge: WorkloadNudgeReason? { active.first }
    /// When the outcome can next change without new data; `nil` while no block is in progress.
    public let nextEvaluation: Date?

    /// The workday holding an instant.
    public func day(containing date: Date) -> WorkloadDay? {
        days.first { $0.start <= date && date < $0.end }
    }

    /// The workday that starts on the calendar date of `date`.
    public func day(on date: Date, calendar: Calendar) -> WorkloadDay? {
        let midnight = calendar.startOfDay(for: date)
        return days.first { $0.date == midnight }
    }
}

/// Pure evaluation of the workload guard. Deterministic in its inputs: history, settings, state, `now` and one
/// calendar that cuts every day, hour and week.
public enum WorkloadGuard {
    public static func evaluate(
        history: WorkloadHistory,
        settings: WorkloadSettings,
        state: WorkloadNudgeState,
        now: Date,
        calendar: Calendar
    ) throws -> WorkloadAssessment {
        let days = try WorkloadMeasures.days(history: history, now: now, calendar: calendar)
        guard let todayDay = days.last else { throw UsageHistoryError.calendarArithmeticFailure }
        let baseline = baseline(days: days, calendar: calendar)
        let week = try week(days: days, now: now, settings: settings, calendar: calendar)
        let today = today(
            day: todayDay,
            history: history,
            baseline: baseline,
            state: state,
            now: now,
            calendar: calendar
        )
        let triggered = triggeredNudges(
            today: today,
            week: week,
            baseline: baseline,
            settings: settings,
            now: now,
            calendar: calendar
        )
        let active = triggered.filter { !state.isMuted($0, now: now, calendar: calendar) }
        return WorkloadAssessment(
            days: days,
            baseline: baseline,
            today: today,
            week: week,
            active: active,
            nextEvaluation: nextEvaluation(today: today, state: state, settings: settings, now: now, calendar: calendar)
        )
    }

    // MARK: Baseline

    static func baseline(days: [WorkloadDay], calendar: Calendar) -> WorkloadBaseline {
        let sample = Array(days.dropLast().filter { $0.isCovered && $0.isWorkDay }
            .suffix(WorkloadPolicy.baselineDayCount))
        let blocks = sample.flatMap(\.blockMinutes)
        let personalRhythm = blocks.count >= WorkloadPolicy.minimumBlocksForRhythm
        let learning = sample.count < WorkloadPolicy.learningDayCount
        let rhythm: Int = {
            guard personalRhythm, !learning,
                  let median = WorkloadStatistics.median(blocks.map(Double.init)) else {
                return WorkloadResearch.defaultBreakRhythmMinutes
            }
            let range = WorkloadResearch.breakRhythmRange
            return min(max(Int(median.rounded()), range.lowerBound), range.upperBound)
        }()
        guard !learning else {
            return WorkloadBaseline(
                sampleDayCount: sample.count,
                isLearning: true,
                typicalFocusMinutes: nil,
                medianFocusMinutes: nil,
                heavyFocusMinutes: nil,
                usualFinishMinute: nil,
                breakRhythmMinutes: rhythm,
                isBreakRhythmPersonal: false,
                usualWeekMinutes: nil
            )
        }
        let focus = sample.map { Double($0.focusMinutes) }.sorted()
        let p25 = WorkloadStatistics.percentile(focus, 0.25) ?? 0
        let p75 = WorkloadStatistics.percentile(focus, 0.75) ?? 0
        let median = WorkloadStatistics.percentile(focus, 0.5) ?? 0
        let mad = WorkloadStatistics.medianAbsoluteDeviation(focus) ?? 0
        let heavy = median + WorkloadPolicy.heavyDayRobustZ * WorkloadPolicy.madScale * mad
        let finishes = sample.compactMap(\.finishMinute).map(Double.init).sorted()
        return WorkloadBaseline(
            sampleDayCount: sample.count,
            isLearning: false,
            typicalFocusMinutes: Int(p25.rounded())...Int(p75.rounded()),
            medianFocusMinutes: Int(median.rounded()),
            heavyFocusMinutes: Int(heavy.rounded()),
            usualFinishMinute: WorkloadStatistics.percentile(finishes, 0.75).map { Int($0.rounded()) },
            breakRhythmMinutes: rhythm,
            isBreakRhythmPersonal: personalRhythm,
            usualWeekMinutes: usualWeek(days: days, calendar: calendar)
        )
    }

    /// Median load of the last four complete weeks inside the window. Weeks not fully covered by activity
    /// recording are unknown and left out rather than read as light.
    static func usualWeek(days: [WorkloadDay], calendar: Calendar) -> Int? {
        guard let today = days.last,
              let current = calendar.dateInterval(of: .weekOfYear, for: today.date) else { return nil }
        var loads: [Double] = []
        for offset in 1...WorkloadPolicy.usualWeekCount {
            guard let anchor = calendar.date(byAdding: .weekOfYear, value: -offset, to: current.start),
                  let interval = calendar.dateInterval(of: .weekOfYear, for: anchor) else { continue }
            let weekDays = days.filter { interval.start <= $0.date && $0.date < interval.end }
            guard let first = weekDays.first, first.date == interval.start,
                  weekDays.allSatisfy(\.isCovered) else { continue }
            loads.append(Double(weekDays.reduce(0) { $0 + $1.spanMinutes }))
        }
        return WorkloadStatistics.median(loads).map { Int($0.rounded()) }
    }

    // MARK: Week

    static func week(
        days: [WorkloadDay],
        now: Date,
        settings: WorkloadSettings,
        calendar: Calendar
    ) throws -> WorkloadWeek {
        guard let today = days.last,
              let interval = calendar.dateInterval(of: .weekOfYear, for: today.date) else {
            throw UsageHistoryError.calendarArithmeticFailure
        }
        let thisWeek = days.filter { interval.start <= $0.date && $0.date < interval.end }
        var consecutive = 0
        var remaining = days[...]
        if let today = remaining.last, !today.isWorkDay { remaining = remaining.dropLast() }
        for day in remaining.reversed() {
            guard day.isCovered, day.isWorkDay else { break }
            consecutive += 1
        }
        // Expected rest days are the user's non-working days. The week lacks one when every such day has
        // arrived and each was worked. A rest day still ahead this week keeps the flag off.
        let restDays = Set(WorkWeekday.allCases).subtracting(settings.workingDays)
        let restDaysSoFar = thisWeek.filter { restDays.contains($0.weekday) }
        let allRestDaysArrived = restDaysSoFar.count == restDays.count
        let workedEveryRestDay = !restDays.isEmpty && allRestDaysArrived
            && restDaysSoFar.allSatisfy { $0.isCovered && $0.isWorkDay }
        return WorkloadWeek(
            interval: interval,
            loadMinutes: thisWeek.reduce(0) { $0 + $1.spanMinutes },
            consecutiveWorkDays: consecutive,
            lacksRestDay: consecutive >= WorkloadResearch.consecutiveWorkDaysForRest || workedEveryRestDay
        )
    }

    // MARK: Today

    static func today(
        day: WorkloadDay,
        history: WorkloadHistory,
        baseline: WorkloadBaseline,
        state: WorkloadNudgeState,
        now: Date,
        calendar: Calendar
    ) -> WorkloadToday {
        let block = WorkloadMeasures.currentBlock(sortedSlices: history.sliceStarts, now: now)
        // Adaptation is personal, so it waits for the baseline: while learning only research limits apply.
        func factor(_ kind: WorkloadNudgeKind) -> Double { baseline.isLearning ? 1 : state.adaptationFactor(kind) }
        let rhythm = baseline.breakRhythmMinutes
        // Snoozing may raise a break toward HSE's 60-minute upper bound, never past it; a personal rhythm that is
        // already longer is kept as it is (and is itself at most 90).
        let breakCap = min(max(WorkloadResearch.adaptedBreakCapMinutes, rhythm), WorkloadResearch.breakRhythmRange.upperBound)
        let breakThreshold = min(Int((Double(rhythm) * factor(.breakDue)).rounded()), breakCap)
        let research = WorkloadResearch.lateClockMinute
        let personalLate = baseline.usualFinishMinute.map {
            $0 + Int((Double(WorkloadPolicy.lateMarginMinutes) * factor(.late)).rounded())
        }
        let lateThreshold = min(personalLate ?? research, research)
        let lastEnd = history.sliceStarts.last { $0 <= now }
            .map { $0.addingTimeInterval(WorkloadMeasures.sliceSeconds) }
        let stillWorking = lastEnd.map {
            now.timeIntervalSince($0) <= TimeInterval(WorkloadPolicy.stillWorkingMinutes * 60)
        } ?? false
        return WorkloadToday(
            focusMinutes: day.focusMinutes,
            spanMinutes: day.spanMinutes,
            block: block,
            blockMinutes: block.map { max(Int(now.timeIntervalSince($0.start) / 60), 0) },
            breakThresholdMinutes: breakThreshold,
            breakDueAt: block.map { $0.start.addingTimeInterval(TimeInterval(breakThreshold * 60)) },
            lateThresholdMinute: lateThreshold,
            isLateThresholdPersonal: personalLate.map { $0 < research } ?? false,
            isStillWorking: stillWorking
        )
    }

    // MARK: Nudges

    /// Every nudge whose condition holds, in priority order: week, then late, then break.
    static func triggeredNudges(
        today: WorkloadToday,
        week: WorkloadWeek,
        baseline: WorkloadBaseline,
        settings: WorkloadSettings,
        now: Date,
        calendar: Calendar
    ) -> [WorkloadNudgeReason] {
        var result: [WorkloadNudgeReason] = []
        let weeklyLimit = min(settings.weeklyLimitMinutes, WorkloadResearch.weeklyHardWarningMinutes)
        if week.loadMinutes >= weeklyLimit {
            result.append(.heavyWeek(
                loadMinutes: week.loadMinutes,
                limitMinutes: weeklyLimit,
                consecutiveWorkDays: week.consecutiveWorkDays,
                lacksRestDay: week.lacksRestDay
            ))
        } else if week.lacksRestDay {
            result.append(.restDay(consecutiveWorkDays: week.consecutiveWorkDays))
        }
        if today.isStillWorking {
            let nowMinute = WorkloadMeasures.scheduleMinute(now, calendar: calendar)
            if settings.eveningWindDown, nowMinute >= today.lateThresholdMinute {
                let over = baseline.typicalFocusMinutes.map { today.focusMinutes - $0.upperBound }
                // Cite the usual finish only when it set the threshold; at the 22:00 cap the copy says 22:00.
                result.append(.lateEvening(
                    usualFinishMinute: today.isLateThresholdPersonal ? baseline.usualFinishMinute : nil,
                    overTypicalMinutes: over.flatMap { $0 > 0 ? $0 : nil }
                ))
            } else if today.spanMinutes >= settings.dailyLimitMinutes {
                result.append(.longDay(spanMinutes: today.spanMinutes, limitMinutes: settings.dailyLimitMinutes))
            }
        }
        if settings.breakReminders, let minutes = today.blockMinutes, minutes >= today.breakThresholdMinutes {
            result.append(.breakDue(blockMinutes: minutes))
        }
        return result
    }

    /// The next moment the nudge can change on its own: a break falling due, the late threshold, a snooze
    /// ending, or the block ending in a real break. Only while a block is in progress.
    static func nextEvaluation(
        today: WorkloadToday,
        state: WorkloadNudgeState,
        settings: WorkloadSettings,
        now: Date,
        calendar: Calendar
    ) -> Date? {
        guard let block = today.block else { return nil }
        var candidates = [block.lastActivityEnd.addingTimeInterval(TimeInterval(WorkloadPolicy.breakGapMinutes * 60))]
        if settings.breakReminders, let due = today.breakDueAt { candidates.append(due) }
        if settings.eveningWindDown,
           let late = WorkloadMeasures.instant(
               scheduleMinute: today.lateThresholdMinute,
               workDayStart: WorkloadMeasures.workDayStart(containing: now, calendar: calendar),
               calendar: calendar
           ) {
            candidates.append(late)
        }
        candidates += WorkloadNudgeKind.allCases.compactMap { state[$0].snoozedUntil }
        return candidates.filter { $0 > now }.min()
    }
}
