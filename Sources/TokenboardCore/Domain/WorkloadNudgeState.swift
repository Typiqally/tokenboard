import Foundation

/// Per-kind memory: snoozes, adaptation and the last notification.
public struct WorkloadKindRecord: Equatable, Codable, Sendable {
    public var snoozedUntil: Date?
    /// One snooze instant per workday (04:00 to 04:00), oldest first, kept only to spot consecutive days.
    /// Repeated snoozes on one workday replace each other, so they never push earlier days out.
    public var recentSnoozes: [Date]
    /// Each step raises this kind's personal threshold by `WorkloadPolicy.adaptationStep`.
    public var adaptationSteps: Int
    public var lastNotifiedAt: Date?

    public init(
        snoozedUntil: Date? = nil,
        recentSnoozes: [Date] = [],
        adaptationSteps: Int = 0,
        lastNotifiedAt: Date? = nil
    ) {
        self.snoozedUntil = snoozedUntil
        self.recentSnoozes = recentSnoozes
        self.adaptationSteps = adaptationSteps
        self.lastNotifiedAt = lastNotifiedAt
    }
}

/// Everything the guard remembers between launches. Instants only: whether a dismissal still holds is decided
/// when read, in the calendar the viewer is in then, so a zone change re-cuts it like every other day.
public struct WorkloadNudgeState: Equatable, Codable, Sendable {
    public var week: WorkloadKindRecord
    public var late: WorkloadKindRecord
    public var breakDue: WorkloadKindRecord
    /// "Done for today": mutes every nudge until the work day ends.
    public var doneForTodayAt: Date?
    /// "Plan a day off": dismisses the week nudge until the local week ends, unless a new concern appears.
    public var dayOffPlannedAt: Date?
    /// The week concerns present when the day off was planned. `nil` in state stored before concerns were
    /// recorded, read as over-limit and rest day.
    public var dayOffConcerns: Set<WorkloadWeekConcern>?
    /// Start of the block a break notification was last delivered for.
    public var notifiedBreakBlockStart: Date?

    public init(
        week: WorkloadKindRecord = .init(),
        late: WorkloadKindRecord = .init(),
        breakDue: WorkloadKindRecord = .init(),
        doneForTodayAt: Date? = nil,
        dayOffPlannedAt: Date? = nil,
        dayOffConcerns: Set<WorkloadWeekConcern>? = nil,
        notifiedBreakBlockStart: Date? = nil
    ) {
        self.week = week
        self.late = late
        self.breakDue = breakDue
        self.doneForTodayAt = doneForTodayAt
        self.dayOffPlannedAt = dayOffPlannedAt
        self.dayOffConcerns = dayOffConcerns
        self.notifiedBreakBlockStart = notifiedBreakBlockStart
    }

    public subscript(kind: WorkloadNudgeKind) -> WorkloadKindRecord {
        get {
            switch kind {
            case .week: week
            case .late: late
            case .breakDue: breakDue
            }
        }
        set {
            switch kind {
            case .week: week = newValue
            case .late: late = newValue
            case .breakDue: breakDue = newValue
            }
        }
    }

    /// Multiplier on this kind's personal threshold. Callers cap the result at the research limit.
    public func adaptationFactor(_ kind: WorkloadNudgeKind) -> Double {
        pow(WorkloadPolicy.adaptationStep, Double(self[kind].adaptationSteps))
    }

    // MARK: Actions

    /// Snooze 30m. Snoozing the same kind on three consecutive workdays raises its threshold one step.
    public mutating func snooze(_ kind: WorkloadNudgeKind, now: Date, calendar: Calendar) {
        func workday(_ date: Date) -> Date { WorkloadMeasures.workDayStart(containing: date, calendar: calendar) }
        var record = self[kind]
        record.snoozedUntil = now.addingTimeInterval(TimeInterval(WorkloadPolicy.snoozeMinutes * 60))
        let today = workday(now)
        record.recentSnoozes = Array(
            (record.recentSnoozes.filter { workday($0) != today } + [now]).suffix(Self.snoozeDaysKept)
        )
        let snoozedDays = Set(record.recentSnoozes.map(workday))
        var day = today
        var streak = true
        for _ in 0..<WorkloadPolicy.adaptationConsecutiveDays {
            guard snoozedDays.contains(day) else { streak = false; break }
            day = workday(day.addingTimeInterval(-1))
        }
        if streak {
            record.adaptationSteps = min(record.adaptationSteps + 1, WorkloadPolicy.maximumAdaptationSteps)
            record.recentSnoozes = []
        }
        self[kind] = record
    }

    static let snoozeDaysKept = 7

    /// Done for today.
    public mutating func finishForToday(now: Date) {
        doneForTodayAt = now
    }

    /// Plan a day off, dismissing the week's current concerns.
    public mutating func planDayOff(now: Date, concerns: Set<WorkloadWeekConcern>) {
        dayOffPlannedAt = now
        dayOffConcerns = concerns
    }

    /// Applies the single action the nudge offers.
    public mutating func applyAction(for nudge: WorkloadNudgeReason, now: Date, calendar: Calendar) {
        switch nudge.kind {
        case .breakDue: snooze(.breakDue, now: now, calendar: calendar)
        case .late: finishForToday(now: now)
        case .week: planDayOff(now: now, concerns: nudge.weekConcerns)
        }
    }

    // MARK: Reading

    public func isMuted(_ nudge: WorkloadNudgeReason, now: Date, calendar: Calendar) -> Bool {
        let kind = nudge.kind
        if let done = doneForTodayAt, done <= now,
           now < WorkloadMeasures.workDayEnd(containing: done, calendar: calendar) {
            return true
        }
        if kind == .week, let planned = dayOffPlannedAt, planned <= now,
           let week = calendar.dateInterval(
               of: .weekOfYear,
               for: WorkloadMeasures.workDayStart(containing: planned, calendar: calendar)
           ),
           week.contains(WorkloadMeasures.workDayStart(containing: now, calendar: calendar)),
           nudge.weekConcerns.isSubset(of: dayOffConcerns ?? [.overLimit, .restDay]) {
            return true
        }
        if let until = self[kind].snoozedUntil, now < until { return true }
        return false
    }

    /// A kind notifies at most once per work day; a break at most once per block.
    public func hasNotified(
        _ kind: WorkloadNudgeKind,
        blockStart: Date?,
        now: Date,
        calendar: Calendar
    ) -> Bool {
        if kind == .breakDue {
            guard let blockStart else { return true }
            return notifiedBreakBlockStart == blockStart
        }
        guard let last = self[kind].lastNotifiedAt else { return false }
        return WorkloadMeasures.workDayStart(containing: last, calendar: calendar)
            == WorkloadMeasures.workDayStart(containing: now, calendar: calendar)
    }

    public mutating func recordNotification(_ kind: WorkloadNudgeKind, blockStart: Date?, at now: Date) {
        self[kind].lastNotifiedAt = now
        if kind == .breakDue { notifiedBreakBlockStart = blockStart }
    }

    /// Bounds values read back from storage: steps within range, no snooze longer than one snooze, and no
    /// instant from the future (a clock set back, or a tampered preference).
    public func validated(now: Date) -> WorkloadNudgeState {
        func past(_ date: Date?) -> Date? { date.flatMap { $0 <= now ? $0 : nil } }
        func record(_ value: WorkloadKindRecord) -> WorkloadKindRecord {
            let latestSnooze = now.addingTimeInterval(TimeInterval(WorkloadPolicy.snoozeMinutes * 60))
            return WorkloadKindRecord(
                snoozedUntil: value.snoozedUntil.flatMap { $0 <= latestSnooze ? $0 : nil },
                recentSnoozes: Array(value.recentSnoozes.filter { $0 <= now }.suffix(Self.snoozeDaysKept)),
                adaptationSteps: min(max(value.adaptationSteps, 0), WorkloadPolicy.maximumAdaptationSteps),
                lastNotifiedAt: past(value.lastNotifiedAt)
            )
        }
        return WorkloadNudgeState(
            week: record(week),
            late: record(late),
            breakDue: record(breakDue),
            doneForTodayAt: past(doneForTodayAt),
            dayOffPlannedAt: past(dayOffPlannedAt),
            dayOffConcerns: dayOffConcerns,
            notifiedBreakBlockStart: past(notifiedBreakBlockStart)
        )
    }
}
