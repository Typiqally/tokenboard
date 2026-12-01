import Foundation

/// The last 35 local days of activity slices and the focus blocks cut from them. Slices are stored as instants;
/// days are cut when read, in the calendar the viewer is in.
public struct WorkloadHistory: Equatable, Sendable {
    public let interval: DateInterval
    /// When activity-slice recording began. Days before it are unknown, never rest days.
    public let coverageStart: Date?
    /// Slice starts with any provider's activity, ascending and unique.
    public let sliceStarts: [Date]
    public let focusBlocks: [WorkPatternFocusBlock]
    /// The zone `focusBlocks` were cut in.
    public let timeZoneIdentifier: String
    private let activity: [ActivitySliceRow]

    public init(
        interval: DateInterval,
        coverageStart: Date?,
        activity: [ActivitySliceRow],
        calendar: Calendar
    ) throws {
        let inside = activity.filter { interval.start <= $0.sliceStart && $0.sliceStart < interval.end }
        self.interval = interval
        self.coverageStart = coverageStart
        self.activity = inside
        self.sliceStarts = Array(Set(inside.map { Self.sliceStart($0.sliceStart) })).sorted()
        self.focusBlocks = try WorkPatternCalculator().focusBlocks(activity: inside, in: interval, calendar: calendar)
        self.timeZoneIdentifier = calendar.timeZone.identifier
    }

    /// The local days the workload guard reads: `WorkloadPolicy.historyDayCount` days ending with today.
    public static func interval(endingAt now: Date, calendar: Calendar) throws -> DateInterval {
        guard let today = calendar.dateInterval(of: .day, for: now),
              let start = calendar.date(
                  byAdding: .day,
                  value: -(WorkloadPolicy.historyDayCount - 1),
                  to: today.start
              ) else {
            throw UsageHistoryError.calendarArithmeticFailure
        }
        return DateInterval(start: start, end: today.end)
    }

    /// Focus blocks cut in `calendar`'s zone. After a zone change they are re-cut from the stored instants.
    public func focusBlocks(in calendar: Calendar) throws -> [WorkPatternFocusBlock] {
        guard calendar.timeZone.identifier != timeZoneIdentifier else { return focusBlocks }
        return try WorkPatternCalculator().focusBlocks(activity: activity, in: interval, calendar: calendar)
    }

    private static func sliceStart(_ date: Date) -> Date {
        let seconds = Double(WorkPatternCalculator.activitySliceMinutes * 60)
        return Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / seconds) * seconds)
    }
}

/// One local day's measures.
public struct WorkloadDay: Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let weekday: WorkWeekday
    /// False for days before activity-slice coverage began: their load is unknown.
    public let isCovered: Bool
    /// Estimated focus: the day's focus blocks.
    public let focusMinutes: Int
    /// First to last activity, minus idle gaps of `WorkloadPolicy.spanGapMinutes` or more.
    public let spanMinutes: Int
    public let firstActivity: Date?
    public let lastActivityEnd: Date?
    /// Local wall-clock minute of the last activity. Work before the rollover hour the next morning counts here,
    /// as minutes past 24:00.
    public let finishMinute: Int?
    public let blockMinutes: [Int]

    public var isWorkDay: Bool { focusMinutes >= WorkloadPolicy.minimumWorkDayFocusMinutes }
}

/// A run of activity without a real break.
public struct WorkloadBlock: Equatable, Sendable {
    public let start: Date
    public let lastActivityEnd: Date
}

enum WorkloadMeasures {
    static let sliceSeconds = TimeInterval(WorkPatternCalculator.activitySliceMinutes * 60)

    /// The `WorkloadPolicy.historyDayCount` local days ending with the day of `now`, oldest first.
    static func days(
        history: WorkloadHistory,
        now: Date,
        calendar: Calendar
    ) throws -> [WorkloadDay] {
        let todayStart = calendar.startOfDay(for: now)
        var starts: [Date] = []
        for offset in stride(from: WorkloadPolicy.historyDayCount - 1, through: 0, by: -1) {
            guard let start = calendar.date(byAdding: .day, value: -offset, to: todayStart) else {
                throw UsageHistoryError.calendarArithmeticFailure
            }
            starts.append(start)
        }
        guard let afterToday = calendar.date(byAdding: .day, value: 1, to: todayStart) else {
            throw UsageHistoryError.calendarArithmeticFailure
        }
        let ends = Array(starts.dropFirst()) + [afterToday]
        let blocks = try history.focusBlocks(in: calendar)
        let slices = history.sliceStarts
        let rollover = WorkloadPolicy.dayRolloverHour * 60

        var sliceIndex = slices.partitioningIndex { $0 >= starts[0] }
        var blockIndex = blocks.partitioningIndex { $0.start >= starts[0] }
        var daySlices: [[Date]] = []
        var dayBlocks: [[WorkPatternFocusBlock]] = []
        for end in ends {
            var dSlices: [Date] = []
            while sliceIndex < slices.count, slices[sliceIndex] < end {
                dSlices.append(slices[sliceIndex])
                sliceIndex += 1
            }
            var dBlocks: [WorkPatternFocusBlock] = []
            while blockIndex < blocks.count, blocks[blockIndex].start < end {
                dBlocks.append(blocks[blockIndex])
                blockIndex += 1
            }
            daySlices.append(dSlices)
            dayBlocks.append(dBlocks)
        }

        return starts.indices.map { index in
            let start = starts[index]
            let end = ends[index]
            let own = daySlices[index]
            let ownLate = own.lazy
                .map { minuteOfDay($0, calendar: calendar) }
                .filter { $0 >= rollover }
                .max()
            let nextEarly = index + 1 < daySlices.count
                ? daySlices[index + 1].lazy
                    .map { minuteOfDay($0, calendar: calendar) }
                    .filter { $0 < rollover }
                    .max()
                    .map { $0 + 24 * 60 }
                : nil
            let finish = [ownLate, nextEarly].compactMap { $0 }.max()
                .map { $0 + WorkPatternCalculator.activitySliceMinutes }
            let blockMinutes = dayBlocks[index].map(\.minuteCount)
            return WorkloadDay(
                start: start,
                end: end,
                weekday: .of(start, calendar: calendar),
                isCovered: history.coverageStart.map { end > $0 } ?? false,
                focusMinutes: blockMinutes.reduce(0, +),
                spanMinutes: spanMinutes(own),
                firstActivity: own.first,
                lastActivityEnd: own.last.map { $0.addingTimeInterval(sliceSeconds) },
                finishMinute: finish,
                blockMinutes: blockMinutes
            )
        }
    }

    /// First to last activity, with idle gaps of `spanGapMinutes` or more left out.
    static func spanMinutes(_ sortedSlices: [Date]) -> Int {
        guard var segmentStart = sortedSlices.first else { return 0 }
        let gap = TimeInterval(WorkloadPolicy.spanGapMinutes * 60)
        var previous = segmentStart
        var total: TimeInterval = 0
        for slice in sortedSlices.dropFirst() {
            if slice.timeIntervalSince(previous.addingTimeInterval(sliceSeconds)) >= gap {
                total += previous.addingTimeInterval(sliceSeconds).timeIntervalSince(segmentStart)
                segmentStart = slice
            }
            previous = slice
        }
        total += previous.addingTimeInterval(sliceSeconds).timeIntervalSince(segmentStart)
        return Int(total / 60)
    }

    /// The run of activity ending with the latest slice at or before `now`, without an idle gap of
    /// `breakGapMinutes` or more. Not cut at midnight. `nil` once the user has been idle that long.
    static func currentBlock(sortedSlices: [Date], now: Date) -> WorkloadBlock? {
        let lastIndex = sortedSlices.partitioningIndex { $0 > now } - 1
        guard lastIndex >= 0 else { return nil }
        let breakGap = TimeInterval(WorkloadPolicy.breakGapMinutes * 60)
        let lastEnd = sortedSlices[lastIndex].addingTimeInterval(sliceSeconds)
        guard now.timeIntervalSince(lastEnd) < breakGap else { return nil }
        var startIndex = lastIndex
        while startIndex > 0,
              sortedSlices[startIndex].timeIntervalSince(
                  sortedSlices[startIndex - 1].addingTimeInterval(sliceSeconds)
              ) < breakGap {
            startIndex -= 1
        }
        return WorkloadBlock(start: sortedSlices[startIndex], lastActivityEnd: lastEnd)
    }

    static func minuteOfDay(_ date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    /// Wall-clock minute on the work day: before the rollover hour, minutes continue past 24:00.
    static func scheduleMinute(_ date: Date, calendar: Calendar) -> Int {
        let minute = minuteOfDay(date, calendar: calendar)
        return minute < WorkloadPolicy.dayRolloverHour * 60 ? minute + 24 * 60 : minute
    }

    /// Start of the work day holding `date`: the latest rollover hour at or before it.
    static func workDayStart(containing date: Date, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let rollover = rolloverInstant(onDayStarting: dayStart, calendar: calendar)
        if date >= rollover { return rollover }
        let previous = calendar.date(byAdding: .day, value: -1, to: dayStart) ?? dayStart.addingTimeInterval(-86_400)
        return rolloverInstant(onDayStarting: previous, calendar: calendar)
    }

    /// The next rollover hour after the work day holding `date` began.
    static func workDayEnd(containing date: Date, calendar: Calendar) -> Date {
        let start = workDayStart(containing: date, calendar: calendar)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))
            ?? start.addingTimeInterval(86_400)
        return rolloverInstant(onDayStarting: nextDay, calendar: calendar)
    }

    /// The instant of a schedule minute (which may run past 24:00) on the work day starting at `workDayStart`.
    static func instant(scheduleMinute: Int, workDayStart: Date, calendar: Calendar) -> Date? {
        let dayStart = calendar.startOfDay(for: workDayStart)
        let dayOffset = scheduleMinute / (24 * 60)
        let minute = scheduleMinute % (24 * 60)
        guard let day = calendar.date(byAdding: .day, value: dayOffset, to: dayStart) else { return nil }
        return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day)
    }

    private static func rolloverInstant(onDayStarting dayStart: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: WorkloadPolicy.dayRolloverHour, minute: 0, second: 0, of: dayStart)
            ?? dayStart.addingTimeInterval(TimeInterval(WorkloadPolicy.dayRolloverHour * 3600))
    }
}

enum WorkloadStatistics {
    /// Linear-interpolated percentile (the common "type 7" definition) of ascending values.
    static func percentile(_ sorted: [Double], _ p: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let position = p * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, sorted.count - 1)
        let weight = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * weight
    }

    static func median(_ values: [Double]) -> Double? {
        percentile(values.sorted(), 0.5)
    }

    /// Median absolute deviation from the median.
    static func medianAbsoluteDeviation(_ values: [Double]) -> Double? {
        guard let median = median(values) else { return nil }
        return self.median(values.map { abs($0 - median) })
    }
}

extension Array {
    /// The first index whose element satisfies `predicate`, for a predicate that is false then true.
    func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
