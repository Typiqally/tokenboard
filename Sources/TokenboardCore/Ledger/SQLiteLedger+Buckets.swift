import CSQLite
import Foundation
import os

/// Usage and agent activity are stored as UTC quarter-hour buckets and cut into the days and hours of the
/// calendar a read passes in, so the zone the user is in when viewing decides every day boundary.
struct UsageBucketRow: Equatable, Sendable {
    let bucketStart: Int64
    let provider: Provider
    let observedModelID: String
    let metric: UsageMetric
    let quantity: Int64
}

struct ActivitySliceEntry: Hashable, Sendable {
    let sliceStart: Int64
    let provider: Provider
}

extension SQLiteLedger {
    static let activitySliceSeconds: Int64 = 300
    private static let bucketBackfillMetadataKey = "instant_buckets_backfilled"
    /// The end of the bucket range holding day-only history placed at noon, which has no real time of day.
    static let dayOnlyHistoryEndMetadataKey = "day_only_history_end"
    private static let logger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "ledger")

    // MARK: - Reads

    public func usageRows(in interval: DateInterval?, calendar: Calendar) throws -> [DailyUsageRow] {
        var days = LocalDayCache(calendar: calendar)
        return try usageAggregates(.day, in: interval, calendar: calendar).map { start, key, quantity in
            DailyUsageRow(
                localDay: days.day(for: start),
                provider: key.provider,
                observedModelID: key.observedModelID,
                metric: key.metric,
                aggregation: key.metric.aggregation,
                quantity: quantity
            )
        }
    }

    public func hourlyUsageRows(in interval: DateInterval?, calendar: Calendar) async throws -> [HourlyUsageRow] {
        var days = LocalDayCache(calendar: calendar)
        return try usageAggregates(.hour, in: interval, calendar: calendar).map { start, key, quantity in
            HourlyUsageRow(
                hourStart: start,
                localDay: days.day(for: start),
                provider: key.provider,
                observedModelID: key.observedModelID,
                metric: key.metric,
                aggregation: key.metric.aggregation,
                quantity: quantity
            )
        }
    }

    public func agentActivityRows(in interval: DateInterval?, calendar: Calendar) async throws -> [AgentActivityRow] {
        let connection = try requiredConnection()
        guard let periods = try periods(.day, in: interval, table: "agent_activity_buckets", calendar: calendar) else {
            return []
        }
        let statement = try prepare(
            """
            WITH periods(period_start, period_end) AS (
              SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]') FROM json_each(?)
            )
            SELECT periods.period_start, b.provider, b.observed_model_id, b.counter,
                   CASE WHEN b.counter = 'context_peak' THEN MAX(b.quantity) ELSE SUM(b.quantity) END
            FROM periods CROSS JOIN agent_activity_buckets AS b
            WHERE b.bucket_start >= periods.period_start AND b.bucket_start < periods.period_end
            GROUP BY periods.period_start, b.provider, b.observed_model_id, b.counter
            ORDER BY periods.period_start, b.provider, b.observed_model_id, b.counter;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(Self.periodsJSON(periods), to: statement, at: 1, using: connection)
        var days = LocalDayCache(calendar: calendar)
        var rows: [AgentActivityRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            guard let provider = Provider(rawValue: try requiredText(statement, at: 1)),
                  let counter = AgentActivityCounter(rawValue: try requiredText(statement, at: 3)) else {
                throw LedgerError.corruptData("agent activity enum value is invalid")
            }
            rows.append(AgentActivityRow(
                localDay: days.day(for: Self.date(sqlite3_column_int64(statement, 0))),
                provider: provider,
                observedModelID: try requiredText(statement, at: 2),
                counter: counter,
                quantity: sqlite3_column_int64(statement, 4)
            ))
        }
    }

    public func agentActivityQuarterHours(
        _ counter: AgentActivityCounter,
        in interval: DateInterval
    ) async throws -> [AgentActivityQuarterHour] {
        guard counter.aggregation == .sum else {
            throw LedgerError.corruptData("quarter-hour activity reads only summed counters")
        }
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            SELECT bucket_start, provider, SUM(quantity) FROM agent_activity_buckets
            WHERE counter = ? AND bucket_start >= ? AND bucket_start < ?
            GROUP BY bucket_start, provider
            ORDER BY bucket_start, provider;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(counter.rawValue, to: statement, at: 1, using: connection)
        try bind(epochSeconds(interval.start), to: statement, at: 2, using: connection)
        try bind(epochSeconds(interval.end), to: statement, at: 3, using: connection)
        var rows: [AgentActivityQuarterHour] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            guard let provider = Provider(rawValue: try requiredText(statement, at: 1)) else {
                throw LedgerError.corruptData("agent activity provider is invalid")
            }
            let quantity = sqlite3_column_int64(statement, 2)
            guard quantity >= 0 else { throw LedgerError.corruptData("agent activity quantity is invalid") }
            rows.append(AgentActivityQuarterHour(
                bucketStart: sqlite3_column_int64(statement, 0),
                provider: provider,
                quantity: quantity
            ))
        }
    }

    public func agentActivityCoverageStart(_ counter: AgentActivityCounter) async throws -> Date? {
        let connection = try requiredConnection()
        let statement = try prepare(
            // Walks the primary key in time order and stops at the first match, instead of scanning for MIN.
            """
            SELECT bucket_start FROM agent_activity_buckets
            WHERE counter = ? AND quantity > 0
            ORDER BY bucket_start LIMIT 1;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(counter.rawValue, to: statement, at: 1, using: connection)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw failure(result, using: connection) }
        return Self.date(sqlite3_column_int64(statement, 0))
    }

    /// From when task counts count only human prompts: the first counted task, or the v15 mark when the ledger
    /// counted tasks before injected messages were excluded, whichever is later.
    public func humanPromptCoverageStart() async throws -> Date? {
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            SELECT MAX(
              (SELECT bucket_start FROM agent_activity_buckets
               WHERE counter = 'tasks' AND quantity > 0 ORDER BY bucket_start LIMIT 1),
              COALESCE(
                (SELECT CAST(CAST(value AS TEXT) AS INTEGER) FROM app_metadata
                 WHERE key = 'human_prompts_counted_from'),
                0
              )
            );
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else { throw failure(result, using: connection) }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return Self.date(sqlite3_column_int64(statement, 0))
    }

    /// Whether an adapter has ever counted a task, tool call or changed line. Request and context counters are
    /// derived from usage and do not count: until an adapter reports activity, those values are unknown, not zero.
    public func hasCountedAgentActivity() throws -> Bool {
        let connection = try requiredConnection()
        return try connection.queryStrings(
            """
            SELECT EXISTS(
              SELECT 1 FROM agent_activity_buckets
              WHERE counter IN ('tasks', 'tool_calls', 'lines_added', 'lines_removed') AND quantity > 0
            );
            """
        ) == ["1"]
    }

    public func activitySliceRows(in interval: DateInterval?, calendar: Calendar) async throws -> [ActivitySliceRow] {
        let connection = try requiredConnection()
        let statement: OpaquePointer
        if let interval {
            statement = try prepare(
                """
                SELECT DISTINCT slice_start, provider FROM activity_slices
                WHERE slice_start >= ? AND slice_start < ?
                ORDER BY slice_start, provider;
                """,
                using: connection
            )
            try bind(epochSeconds(interval.start), to: statement, at: 1, using: connection)
            try bind(epochSeconds(interval.end), to: statement, at: 2, using: connection)
        } else {
            statement = try prepare(
                "SELECT DISTINCT slice_start, provider FROM activity_slices ORDER BY slice_start, provider;",
                using: connection
            )
        }
        defer { sqlite3_finalize(statement) }
        var days = LocalDayCache(calendar: calendar)
        var rows: [ActivitySliceRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            guard let provider = Provider(rawValue: try requiredText(statement, at: 1)) else {
                throw LedgerError.corruptData("activity slice provider is invalid")
            }
            let sliceStart = Self.date(sqlite3_column_int64(statement, 0))
            rows.append(ActivitySliceRow(
                sliceStart: sliceStart,
                localDay: try days.day(containing: sliceStart),
                provider: provider
            ))
        }
    }

    /// Sums usage buckets into the local days or hours of `calendar` inside SQLite, so a long range never loads
    /// every bucket into memory.
    private func usageAggregates(
        _ unit: LocalPeriod.Unit,
        in interval: DateInterval?,
        calendar: Calendar
    ) throws -> [(start: Date, key: UsageAggregateKey, quantity: Int64)] {
        let connection = try requiredConnection()
        guard let periods = try periods(unit, in: interval, table: "usage_buckets", calendar: calendar) else {
            return []
        }
        let statement = try prepare(
            """
            WITH periods(period_start, period_end) AS (
              SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]') FROM json_each(?)
            )
            SELECT periods.period_start, b.provider, b.observed_model_id, b.metric, SUM(b.quantity)
            FROM periods CROSS JOIN usage_buckets AS b
            WHERE b.bucket_start >= periods.period_start AND b.bucket_start < periods.period_end
            GROUP BY periods.period_start, b.provider, b.observed_model_id, b.metric
            ORDER BY periods.period_start, b.provider, b.observed_model_id, b.metric;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(Self.periodsJSON(periods), to: statement, at: 1, using: connection)
        var rows: [(start: Date, key: UsageAggregateKey, quantity: Int64)] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            guard let provider = Provider(rawValue: try requiredText(statement, at: 1)),
                  let metric = UsageMetric(rawValue: try requiredText(statement, at: 3)) else {
                throw LedgerError.corruptData("usage bucket enum value is invalid")
            }
            let quantity = sqlite3_column_int64(statement, 4)
            guard quantity >= 0 else { throw LedgerError.corruptData("usage bucket quantity is invalid") }
            rows.append((
                Self.date(sqlite3_column_int64(statement, 0)),
                UsageAggregateKey(provider: provider, observedModelID: try requiredText(statement, at: 2), metric: metric),
                quantity
            ))
        }
    }

    /// The local periods to cut `interval` into, or, for all time, the periods spanning the stored buckets that
    /// fall inside `UsageTimestampPolicy`, so one corrupt instant cannot stretch a read over centuries.
    /// `nil` means there is nothing to read.
    private func periods(
        _ unit: LocalPeriod.Unit,
        in interval: DateInterval?,
        table: String,
        calendar: Calendar
    ) throws -> [LocalPeriod]? {
        if let interval {
            return LocalPeriod.periods(unit, covering: interval, calendar: calendar)
        }
        let readable = UsageTimestampPolicy.readableRange(now: now())
        let connection = try requiredConnection()
        let statement = try prepare(
            "SELECT MIN(bucket_start), MAX(bucket_start) FROM \(table) WHERE bucket_start >= ? AND bucket_start < ?;",
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(epochSeconds(readable.start), to: statement, at: 1, using: connection)
        try bind(epochSeconds(readable.end), to: statement, at: 2, using: connection)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw failure(sqlite3_errcode(connection.handle), using: connection)
        }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        let first = Self.date(sqlite3_column_int64(statement, 0))
        let last = Self.date(sqlite3_column_int64(statement, 1) + UsageBucket.seconds)
        return LocalPeriod.periods(unit, covering: DateInterval(start: first, end: last), calendar: calendar)
    }

    private static func periodsJSON(_ periods: [LocalPeriod]) -> String {
        var json = "["
        json.reserveCapacity(periods.count * 26)
        for (index, period) in periods.enumerated() {
            if index > 0 { json += "," }
            json += "[\(Int64(period.start.timeIntervalSince1970.rounded(.down))),"
            json += "\(Int64(period.end.timeIntervalSince1970.rounded(.down)))]"
        }
        return json + "]"
    }

    private static func date(_ epochSeconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(epochSeconds))
    }

    // MARK: - Writes

    static func usageBuckets(_ usage: [NormalizedUsage]) throws -> [UsageBucketRow] {
        var quantities: [UsageBucketKey: Int64] = [:]
        for entry in usage {
            let bucket = UsageBucket.start(of: entry.timestamp)
            for (metric, quantity) in entry.metrics {
                let key = UsageBucketKey(
                    bucketStart: bucket,
                    provider: entry.provider,
                    observedModelID: entry.observedModelID,
                    metric: metric
                )
                let (total, overflow) = quantities[key, default: 0].addingReportingOverflow(quantity)
                guard !overflow else { throw LedgerError.quantityOverflow }
                quantities[key] = total
            }
        }
        return quantities.map { key, quantity in
            UsageBucketRow(
                bucketStart: key.bucketStart,
                provider: key.provider,
                observedModelID: key.observedModelID,
                metric: key.metric,
                quantity: quantity
            )
        }
        .sorted {
            ($0.bucketStart, $0.provider.rawValue, $0.observedModelID, $0.metric.rawValue)
                < ($1.bucketStart, $1.provider.rawValue, $1.observedModelID, $1.metric.rawValue)
        }
    }

    static func activitySlices(_ observations: [ActivityObservation]) -> [ActivitySliceEntry] {
        Set(observations.map { observation in
            let seconds = Int64(observation.timestamp.timeIntervalSince1970.rounded(.down))
            let start = seconds - ((seconds % activitySliceSeconds) + activitySliceSeconds) % activitySliceSeconds
            return ActivitySliceEntry(sliceStart: start, provider: observation.provider)
        })
        .sorted { ($0.sliceStart, $0.provider.rawValue) < ($1.sliceStart, $1.provider.rawValue) }
    }

    func upsertUsageBucket(_ row: UsageBucketRow, using connection: SQLiteConnection) throws {
        let statement = try prepare(
            """
            INSERT INTO usage_buckets(bucket_start, provider, observed_model_id, metric, aggregation, quantity)
            VALUES(?, ?, ?, ?, ?, ?)
            ON CONFLICT(bucket_start, provider, observed_model_id, metric)
            DO UPDATE SET quantity = quantity + excluded.quantity;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(row.bucketStart, to: statement, at: 1, using: connection)
        try bind(row.provider.rawValue, to: statement, at: 2, using: connection)
        try bind(row.observedModelID, to: statement, at: 3, using: connection)
        try bind(row.metric.rawValue, to: statement, at: 4, using: connection)
        try bind(row.metric.aggregation.rawValue, to: statement, at: 5, using: connection)
        try bind(row.quantity, to: statement, at: 6, using: connection)
        try stepDone(statement, using: connection)
    }

    func upsertAgentActivityBucket(_ row: AgentActivityBucketRow, using connection: SQLiteConnection) throws {
        guard row.bucketStart % UsageBucket.seconds == 0 else {
            throw LedgerError.corruptData("agent activity bucket is not aligned")
        }
        let combinedQuantity = switch row.counter.aggregation {
        case .sum: "quantity + excluded.quantity"
        case .maximum: "max(quantity, excluded.quantity)"
        }
        let statement = try prepare(
            """
            INSERT INTO agent_activity_buckets(bucket_start, provider, observed_model_id, counter, quantity)
            VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(bucket_start, provider, observed_model_id, counter)
            DO UPDATE SET quantity = \(combinedQuantity);
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(row.bucketStart, to: statement, at: 1, using: connection)
        try bind(row.provider.rawValue, to: statement, at: 2, using: connection)
        try bind(row.observedModelID, to: statement, at: 3, using: connection)
        try bind(row.counter.rawValue, to: statement, at: 4, using: connection)
        try bind(row.quantity, to: statement, at: 5, using: connection)
        try stepDone(statement, using: connection)
    }

    /// Activity slices are keyed by their UTC start. Their `local_day` and `time_zone` columns predate instant
    /// storage and are written in UTC only to satisfy the schema; reads never use them.
    func insertActivitySlice(_ slice: ActivitySliceEntry, using connection: SQLiteConnection) throws {
        let statement = try prepare(
            """
            INSERT OR IGNORE INTO activity_slices(slice_start, local_day, time_zone, provider)
            VALUES(?, ?, ?, ?);
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        let utcDay = LocalDay(date: Self.date(slice.sliceStart), calendar: Self.utcCalendar)
        try bind(slice.sliceStart, to: statement, at: 1, using: connection)
        try bind(utcDay.value, to: statement, at: 2, using: connection)
        try bind(utcDay.timeZoneIdentifier, to: statement, at: 3, using: connection)
        try bind(slice.provider.rawValue, to: statement, at: 4, using: connection)
        try stepDone(statement, using: connection)
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    // MARK: - One-time copy of day-keyed history

    /// Copies history recorded before instant buckets, exactly once and atomically.
    ///
    /// Hourly rows are exact instants and keep their hour. Usage that only a daily row knows about (everything
    /// before hourly storage, and the part of the day hourly storage began on) is placed at local noon of the
    /// day and zone it was recorded in, which keeps it on that date for any viewer within twelve hours of that
    /// zone. Daily agent activity is placed the same way. Every token and counter is preserved.
    func copyDayKeyedHistoryIntoBucketsOnce(using connection: SQLiteConnection) throws {
        guard try !hasMetadata(Self.bucketBackfillMetadataKey, using: connection) else { return }
        try connection.beginTransaction()
        do {
            try connection.execute(
                """
                INSERT INTO usage_buckets(bucket_start, provider, observed_model_id, metric, aggregation, quantity)
                SELECT (hour_start / 900) * 900, provider, observed_model_id, metric, aggregation, SUM(quantity)
                FROM hourly_usage
                WHERE true
                GROUP BY (hour_start / 900) * 900, provider, observed_model_id, metric, aggregation
                ORDER BY 1
                ON CONFLICT(bucket_start, provider, observed_model_id, metric)
                DO UPDATE SET quantity = quantity + excluded.quantity;
                """
            )
            var noons = NoonBuckets()
            let residuals = try prepare(
                """
                WITH hourly AS (
                  SELECT local_day, time_zone, provider, observed_model_id, metric, SUM(quantity) AS quantity
                  FROM hourly_usage
                  GROUP BY local_day, time_zone, provider, observed_model_id, metric
                )
                SELECT daily.local_day, daily.time_zone, daily.provider, daily.observed_model_id, daily.metric,
                       daily.quantity - COALESCE(hourly.quantity, 0)
                FROM daily_usage AS daily
                LEFT JOIN hourly
                  ON hourly.local_day = daily.local_day AND hourly.time_zone = daily.time_zone
                 AND hourly.provider = daily.provider AND hourly.observed_model_id = daily.observed_model_id
                 AND hourly.metric = daily.metric
                WHERE daily.quantity - COALESCE(hourly.quantity, 0) > 0;
                """,
                using: connection
            )
            var residualRows: [UsageBucketRow] = []
            do {
                defer { sqlite3_finalize(residuals) }
                while true {
                    let result = sqlite3_step(residuals)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW else { throw failure(result, using: connection) }
                    guard let provider = Provider(rawValue: try requiredText(residuals, at: 2)),
                          let metric = UsageMetric(rawValue: try requiredText(residuals, at: 4)) else {
                        throw LedgerError.corruptData("daily usage enum value is invalid")
                    }
                    residualRows.append(UsageBucketRow(
                        bucketStart: try noons.bucket(
                            day: try requiredText(residuals, at: 0),
                            zone: try requiredText(residuals, at: 1)
                        ),
                        provider: provider,
                        observedModelID: try requiredText(residuals, at: 3),
                        metric: metric,
                        quantity: sqlite3_column_int64(residuals, 5)
                    ))
                }
            }
            for row in residualRows {
                try upsertUsageBucket(row, using: connection)
            }
            if let lastDayOnly = residualRows.map(\.bucketStart).max() {
                try insertMetadata(
                    Self.dayOnlyHistoryEndMetadataKey,
                    text: String(lastDayOnly + UsageBucket.seconds),
                    using: connection
                )
            }

            let activity = try prepare(
                """
                SELECT local_day, time_zone, provider, observed_model_id, counter, quantity
                FROM daily_agent_activity ORDER BY local_day, time_zone, provider, observed_model_id, counter;
                """,
                using: connection
            )
            var activityRows: [AgentActivityBucketRow] = []
            do {
                defer { sqlite3_finalize(activity) }
                while true {
                    let result = sqlite3_step(activity)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW else { throw failure(result, using: connection) }
                    guard let provider = Provider(rawValue: try requiredText(activity, at: 2)),
                          let counter = AgentActivityCounter(rawValue: try requiredText(activity, at: 4)) else {
                        throw LedgerError.corruptData("agent activity enum value is invalid")
                    }
                    activityRows.append(AgentActivityBucketRow(
                        bucketStart: try noons.bucket(
                            day: try requiredText(activity, at: 0),
                            zone: try requiredText(activity, at: 1)
                        ),
                        provider: provider,
                        observedModelID: try requiredText(activity, at: 3),
                        counter: counter,
                        quantity: sqlite3_column_int64(activity, 5)
                    ))
                }
            }
            for row in activityRows {
                try upsertAgentActivityBucket(row, using: connection)
            }

            try insertMetadata(Self.bucketBackfillMetadataKey, text: "1", using: connection)
            try connection.commitTransaction()
            if noons.unknownZoneDayCount > 0 {
                Self.logger.warning(
                    "Placed \(noons.unknownZoneDayCount, privacy: .public) stored days with an unknown time zone at UTC noon"
                )
            }
        } catch {
            try? connection.rollbackTransaction()
            throw error
        }
    }

    private func insertMetadata(_ key: String, text: String, using connection: SQLiteConnection) throws {
        let statement = try prepare("INSERT INTO app_metadata(key, value) VALUES(?, ?);", using: connection)
        defer { sqlite3_finalize(statement) }
        try bind(key, to: statement, at: 1, using: connection)
        try bind(Data(text.utf8), to: statement, at: 2, using: connection)
        try stepDone(statement, using: connection)
    }

    private func hasMetadata(_ key: String, using connection: SQLiteConnection) throws -> Bool {
        let statement = try prepare("SELECT 1 FROM app_metadata WHERE key = ?;", using: connection)
        defer { sqlite3_finalize(statement) }
        try bind(key, to: statement, at: 1, using: connection)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw failure(sqlite3_errcode(connection.handle), using: connection)
        }
    }
}

/// Places day-only legacy history at local noon of the day and zone it was recorded in, which keeps it on that
/// date for any viewer within twelve hours of that zone. A zone this system no longer knows falls back to UTC
/// noon instead of failing every launch; such days are counted and logged.
struct NoonBuckets {
    private var cache: [String: Int64] = [:]
    private(set) var unknownZoneDayCount = 0

    mutating func bucket(day: String, zone: String) throws -> Int64 {
        let cacheKey = "\(day)|\(zone)"
        if let cached = cache[cacheKey] { return cached }
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard GregorianDay.isValid(day), parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let dayOfMonth = Int(parts[2]) else {
            throw LedgerError.corruptData("stored local day is invalid")
        }
        var calendar = Calendar(identifier: .gregorian)
        if let timeZone = TimeZone(identifier: zone) {
            calendar.timeZone = timeZone
        } else {
            calendar.timeZone = TimeZone(identifier: "UTC")!
            unknownZoneDayCount += 1
        }
        guard let noon = calendar.date(from: DateComponents(year: year, month: month, day: dayOfMonth, hour: 12)) else {
            throw LedgerError.corruptData("stored local day is invalid")
        }
        let bucket = UsageBucket.start(of: noon)
        cache[cacheKey] = bucket
        return bucket
    }
}

/// `LocalDay` builds a calendar per call, which dominates long reads; rows share a handful of period starts.
private struct LocalDayCache {
    let calendar: Calendar
    private var byStart: [Date: LocalDay] = [:]
    private var lastDay: (interval: DateInterval, day: LocalDay)?

    init(calendar: Calendar) {
        self.calendar = calendar
    }

    /// The local day of a period start returned by an aggregate query.
    mutating func day(for start: Date) -> LocalDay {
        if let cached = byStart[start] { return cached }
        let day = LocalDay(date: start, calendar: calendar)
        byStart[start] = day
        return day
    }

    /// The local day holding an arbitrary instant, for rows read in time order.
    mutating func day(containing date: Date) throws -> LocalDay {
        if let lastDay, lastDay.interval.start <= date, date < lastDay.interval.end { return lastDay.day }
        guard let interval = calendar.dateInterval(of: .day, for: date) else {
            throw LedgerError.corruptData("could not calculate a local day")
        }
        let day = LocalDay(date: date, calendar: calendar)
        lastDay = (interval, day)
        return day
    }
}

private struct UsageBucketKey: Hashable {
    let bucketStart: Int64
    let provider: Provider
    let observedModelID: String
    let metric: UsageMetric
}

struct UsageAggregateKey: Hashable {
    let provider: Provider
    let observedModelID: String
    let metric: UsageMetric
}
