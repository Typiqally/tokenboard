import Foundation

/// Fixed limits from occupational-health research. The guard may tighten toward them, never relax them
/// automatically. Sources are listed in DESIGN.md → Workload guard.
public enum WorkloadResearch {
    /// HSE's example: a 5–10 minute break after 50–60 minutes of continuous screen work.
    public static let defaultBreakRhythmMinutes = 60
    /// Personal break rhythms are clamped to this range.
    public static let breakRhythmRange = 50...90
    /// Snoozing never pushes a break past the upper end of HSE's 50–60 minute example, unless the user's own
    /// rhythm is already longer.
    public static let adaptedBreakCapMinutes = 60
    /// Default daily limit on work span.
    public static let dailySpanLimitMinutes = 8 * 60
    /// Above roughly 48 hours a week, output stops rising with hours (Pencavel).
    public static let weeklyLimitMinutes = 48 * 60
    /// 55 hours or more a week carries higher stroke and heart-disease risk (WHO/ILO 2021). Always warned.
    public static let weeklyHardWarningMinutes = 55 * 60
    /// Missing a weekly rest day hurt output (Pencavel).
    public static let consecutiveWorkDaysForRest = 7
    /// Local wall-clock minute after which any work counts as late.
    public static let lateClockMinute = 22 * 60
}

/// Tunables of the guard that are product decisions rather than research limits.
public enum WorkloadPolicy {
    /// Workdays the workload query reads. Baselines take the last 28 *work* days inside it, so a part-time
    /// rhythm (two days a week) still fills its sample; the window keeps the read bounded.
    public static let historyDayCount = 120
    public static let baselineDayCount = 28
    public static let learningDayCount = 10
    /// A day with less estimated focus than this is neither a baseline sample nor a work day.
    public static let minimumWorkDayFocusMinutes = 30
    /// Idle time of at least this many minutes is a real break and ends a continuous block.
    public static let breakGapMinutes = 10
    /// Idle time of at least this many minutes (lunch, errands) is removed from the work span.
    public static let spanGapMinutes = 60
    /// "Late" starts this long after the usual finish.
    public static let lateMarginMinutes = 60
    /// Work counts as still going on while the last activity ended at most this long ago.
    public static let stillWorkingMinutes = 30
    public static let minimumBlocksForRhythm = 5
    public static let usualWeekCount = 4
    public static let snoozeMinutes = 30
    /// Snoozing one kind on this many consecutive local days raises its personal threshold by `adaptationStep`.
    public static let adaptationConsecutiveDays = 3
    public static let adaptationStep = 1.1
    public static let maximumAdaptationSteps = 10
    /// Work after midnight belongs to the evening before it until this local hour, so a 00:30 finish reads as
    /// late rather than early, and "Done for today" holds through the night.
    public static let dayRolloverHour = 4
    /// Scale factor that makes the median absolute deviation a consistent estimator of a standard deviation.
    public static let madScale = 1.4826
    /// A day is heavy when its focus is more than this many robust standard deviations above the median.
    public static let heavyDayRobustZ = 2.0
}

/// The three kinds of nudge, in priority order.
public enum WorkloadNudgeKind: String, CaseIterable, Codable, Sendable {
    case week
    case late
    case breakDue = "break"
}

/// What makes a week heavy. "Plan a day off" dismisses the concerns present when it was chosen; a new one
/// (crossing 55h, or losing the rest day) brings the week nudge back.
public enum WorkloadWeekConcern: String, CaseIterable, Codable, Sendable {
    case overLimit
    case restDay
    case hardWarning
}

/// The user's workload choices from ⚙︎ → Workload.
public struct WorkloadSettings: Equatable, Codable, Sendable {
    public static let dailyLimitChoices = [6, 7, 8, 9, 10]
    public static let weeklyLimitChoices = [40, 45, 48, 55]

    public var breakReminders: Bool
    public var eveningWindDown: Bool
    /// `nil` is Auto: the research default.
    public var dailyLimitHours: Int?
    public var weeklyLimitHours: Int
    public var notifications: Bool
    /// Days the user normally works; the others are expected rest days.
    public var workingDays: Set<WorkWeekday>

    public init(
        breakReminders: Bool = true,
        eveningWindDown: Bool = true,
        dailyLimitHours: Int? = nil,
        weeklyLimitHours: Int = WorkloadResearch.weeklyLimitMinutes / 60,
        notifications: Bool = false,
        workingDays: Set<WorkWeekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    ) {
        self.breakReminders = breakReminders
        self.eveningWindDown = eveningWindDown
        self.dailyLimitHours = dailyLimitHours
        self.weeklyLimitHours = weeklyLimitHours
        self.notifications = notifications
        self.workingDays = workingDays
    }

    public static let `default` = WorkloadSettings()

    public var dailyLimitMinutes: Int { (dailyLimitHours ?? WorkloadResearch.dailySpanLimitMinutes / 60) * 60 }
    public var weeklyLimitMinutes: Int { weeklyLimitHours * 60 }

    /// Replaces any value outside the menu's choices with its default, so a tampered or stale preference can
    /// never set an unbounded limit.
    public func validated() -> WorkloadSettings {
        var result = self
        if let hours = dailyLimitHours, !Self.dailyLimitChoices.contains(hours) {
            result.dailyLimitHours = nil
        }
        if !Self.weeklyLimitChoices.contains(weeklyLimitHours) {
            result.weeklyLimitHours = WorkloadSettings.default.weeklyLimitHours
        }
        return result
    }
}

extension WorkWeekday {
    /// The weekday of `date` in `calendar`'s zone.
    public static func of(_ date: Date, calendar: Calendar) -> WorkWeekday {
        WorkWeekday(calendarWeekday: calendar.component(.weekday, from: date))
    }
}
