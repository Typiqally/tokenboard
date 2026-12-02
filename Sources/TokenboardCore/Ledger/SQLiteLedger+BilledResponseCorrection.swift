import CSQLite
import Foundation
import os

/// What one source's history, imported before responses were recorded, counted more than once: the copies to
/// subtract, and the responses it counted first, to record.
public struct BilledResponseCorrection: Equatable, Sendable {
    public var claims: [BilledResponseClaim] = []
    /// Usage of copies the old import counted; its usage-derived activity counters are subtracted with it.
    public var extraUsage: [NormalizedUsage] = []
    /// Tasks, tool calls and changed lines the old import counted on copied lines.
    public var extraActivity: [AgentActivityObservation] = []

    public init() {}

    /// The source's project detail counted copies and is rebuilt from its log.
    public var resetsProjectDetail: Bool { !extraUsage.isEmpty }
}

/// The one-time correction of history imported before billed responses were recorded: copies the old import
/// counted are subtracted from where they provably sit, and the responses counted first are recorded.
extension SQLiteLedger {
    private static let billedResponseLogger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "billed-responses")

    /// Number of sources per provider whose history from before billed responses were recorded is not corrected.
    public func billedResponseCorrectionPendingCountsByProvider() async throws -> [Provider: Int] {
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            SELECT provider, COUNT(*) FROM source_checkpoints
            WHERE billed_responses_recorded_from_offset > 0
            GROUP BY provider ORDER BY provider;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        var counts: [Provider: Int] = [:]
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return counts }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            guard let provider = Provider(rawValue: try requiredText(statement, at: 0)) else {
                throw LedgerError.corruptData("billed response correction provider is invalid")
            }
            counts[provider] = Int(sqlite3_column_int64(statement, 1))
        }
    }

    /// Stops waiting for history a complete correction pass could not read, such as deleted logs. Sources still
    /// waiting for their agent-activity backfill are kept: the correction cannot run before it. Their counts stay
    /// as imported. Returns the number of sources released.
    @discardableResult
    public func releaseUncorrectedBilledResponses(provider: Provider) async throws -> Int {
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            UPDATE source_checkpoints SET billed_responses_recorded_from_offset = 0
            WHERE provider = ? AND billed_responses_recorded_from_offset > 0
              AND agent_activity_counted_from_offset = 0 AND adapter_activity_counted_from_offset = 0;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(provider.rawValue, to: statement, at: 1, using: connection)
        try stepDone(statement, using: connection)
        return Int(sqlite3_changes(connection.handle))
    }

    /// Subtracts the copies one source's old import counted, records the responses it counted first, and marks
    /// the source corrected, in one transaction and only while its prefix is still `expectedPrefixEnd`.
    ///
    /// Each copy is subtracted only where it provably sits and never below zero. Tasks, tool calls and lines were
    /// first counted after usage moved to quarter-hour buckets, so they sit in the response's quarter hour. Usage
    /// and its request and context counters sit there too unless the frozen pre-bucket tables (`hourly_usage`,
    /// `daily_agent_activity`) hold a row for that response's hour or day, in which case the copy is in that row's
    /// bucket or the quarter hour and is taken from those two, keeping the hour or day total exact. A copy whose
    /// placement is ambiguous (several legacy rows, or day-only usage) stays counted and is logged.
    public func commitBilledResponseCorrection(
        _ correction: BilledResponseCorrection,
        fingerprint: String,
        expectedPrefixEnd: Int64
    ) async throws {
        let connection = try requiredConnection()
        guard isOpaqueDigest(fingerprint), let source = BilledResponseSource(fingerprint: fingerprint) else {
            throw LedgerValidationError.invalidCheckpointFingerprint
        }
        for claim in correction.claims where claim.owner.source != source {
            throw LedgerValidationError.invalidBilledResponseOwner
        }
        for entry in correction.extraUsage where !ModelIdentifierPolicy.isContentSafe(entry.observedModelID) {
            throw LedgerValidationError.invalidObservedModelID
        }
        for entry in correction.extraActivity where !ModelIdentifierPolicy.isContentSafe(entry.observedModelID) {
            throw LedgerValidationError.invalidObservedModelID
        }

        var unplaced: Int64 = 0
        try connection.beginTransaction()
        do {
            let marker = try prepare(
                """
                UPDATE source_checkpoints SET billed_responses_recorded_from_offset = 0
                WHERE fingerprint = ? AND billed_responses_recorded_from_offset = ?
                  AND billed_responses_recorded_from_offset > 0;
                """,
                using: connection
            )
            defer { sqlite3_finalize(marker) }
            try bind(fingerprint, to: marker, at: 1, using: connection)
            try bind(expectedPrefixEnd, to: marker, at: 2, using: connection)
            try stepDone(marker, using: connection)
            guard sqlite3_changes(connection.handle) == 1 else { throw LedgerError.staleBilledResponseCorrection }

            try insertBilledResponseClaims(correction.claims, using: connection)
            var placement = LegacyPlacement()
            for usage in correction.extraUsage {
                unplaced += try subtractCopy(usage, placement: &placement, using: connection)
            }
            for observation in correction.extraActivity {
                let bucket = UsageBucket.start(of: observation.timestamp)
                for (counter, quantity) in observation.delta.quantities where quantity > 0 {
                    let key = ActivityKey(bucket: bucket, provider: observation.provider, model: observation.observedModelID, counter: counter)
                    unplaced += try subtract(quantity, from: [bucket], activity: key, using: connection)
                }
            }
            if correction.resetsProjectDetail {
                try resetProjectDetail(of: fingerprint, using: connection)
            }
            try connection.commitTransaction()
        } catch {
            try? connection.rollbackTransaction()
            throw error
        }
        if unplaced > 0 {
            Self.billedResponseLogger.notice(
                "Left \(unplaced, privacy: .public) copied tokens and counters counted: their legacy placement is ambiguous"
            )
        }
    }

    /// Subtracts one copied response's tokens and usage-derived counters. Returns what could not be placed.
    private func subtractCopy(
        _ usage: NormalizedUsage,
        placement: inout LegacyPlacement,
        using connection: SQLiteConnection
    ) throws -> Int64 {
        var unplaced: Int64 = 0
        let quarter = UsageBucket.start(of: usage.timestamp)
        for (metric, quantity) in usage.metrics where quantity > 0 {
            let key = UsageKey(provider: usage.provider, model: usage.observedModelID, metric: metric)
            guard let buckets = try placement.usageBuckets(
                for: key,
                at: usage.timestamp,
                amount: quantity,
                ledger: self,
                using: connection
            ) else {
                unplaced += quantity
                continue
            }
            unplaced += try subtract(quantity, from: buckets, usage: key, using: connection)
        }
        let tokenTotal = usage.tokenTotal
        guard tokenTotal > 0 else { return unplaced }
        // The peak is a maximum, which a copy of the same response at the same instant never raised.
        for (counter, quantity) in [
            (AgentActivityCounter.requests, Int64(1)),
            (.contextTokens, usage.contextTokens),
            (.activityTokens, tokenTotal)
        ] where quantity > 0 {
            let key = ActivityKey(bucket: quarter, provider: usage.provider, model: usage.observedModelID, counter: counter)
            guard let buckets = try placement.activityBuckets(
                for: key,
                at: usage.timestamp,
                amount: quantity,
                ledger: self,
                using: connection
            ) else {
                unplaced += quantity
                continue
            }
            unplaced += try subtract(quantity, from: buckets, activity: key, using: connection)
        }
        return unplaced
    }

    /// Takes `amount` from the buckets in order, each at most down to zero; empty rows are deleted. Returns the
    /// part no bucket held.
    private func subtract(
        _ amount: Int64,
        from buckets: [Int64],
        usage key: UsageKey,
        using connection: SQLiteConnection
    ) throws -> Int64 {
        try subtract(
            amount,
            from: buckets,
            table: "usage_buckets",
            column: "metric",
            provider: key.provider,
            model: key.model,
            name: key.metric.rawValue,
            using: connection
        )
    }

    private func subtract(
        _ amount: Int64,
        from buckets: [Int64],
        activity key: ActivityKey,
        using connection: SQLiteConnection
    ) throws -> Int64 {
        try subtract(
            amount,
            from: buckets,
            table: "agent_activity_buckets",
            column: "counter",
            provider: key.provider,
            model: key.model,
            name: key.counter.rawValue,
            using: connection
        )
    }

    /// `table` and `column` are constants from the two callers above; every value is bound.
    private func subtract(
        _ amount: Int64,
        from buckets: [Int64],
        table: String,
        column: String,
        provider: Provider,
        model: String,
        name: String,
        using connection: SQLiteConnection
    ) throws -> Int64 {
        var remaining = amount
        let condition = "bucket_start = ? AND provider = ? AND observed_model_id = ? AND \(column) = ?"
        let select = try prepare("SELECT quantity FROM \(table) WHERE \(condition);", using: connection)
        defer { sqlite3_finalize(select) }
        let update = try prepare("UPDATE \(table) SET quantity = quantity - ? WHERE \(condition);", using: connection)
        defer { sqlite3_finalize(update) }
        let delete = try prepare("DELETE FROM \(table) WHERE \(condition) AND quantity = 0;", using: connection)
        defer { sqlite3_finalize(delete) }
        for bucket in buckets where remaining > 0 {
            sqlite3_reset(select)
            try bindKey(select, from: 1, bucket: bucket, provider: provider, model: model, name: name, using: connection)
            let current: Int64
            switch sqlite3_step(select) {
            case SQLITE_ROW: current = sqlite3_column_int64(select, 0)
            case SQLITE_DONE: continue
            default: throw failure(sqlite3_errcode(connection.handle), using: connection)
            }
            let taken = min(max(current, 0), remaining)
            guard taken > 0 else { continue }
            sqlite3_reset(update)
            try bind(taken, to: update, at: 1, using: connection)
            try bindKey(update, from: 2, bucket: bucket, provider: provider, model: model, name: name, using: connection)
            try stepDone(update, using: connection)
            sqlite3_reset(delete)
            try bindKey(delete, from: 1, bucket: bucket, provider: provider, model: model, name: name, using: connection)
            try stepDone(delete, using: connection)
            remaining -= taken
        }
        return remaining
    }

    private func bindKey(
        _ statement: OpaquePointer,
        from index: Int32,
        bucket: Int64,
        provider: Provider,
        model: String,
        name: String,
        using connection: SQLiteConnection
    ) throws {
        try bind(bucket, to: statement, at: index, using: connection)
        try bind(provider.rawValue, to: statement, at: index + 1, using: connection)
        try bind(model, to: statement, at: index + 2, using: connection)
        try bind(name, to: statement, at: index + 3, using: connection)
    }

    /// The source's project detail counted copies; dropping it lets the next replay rebuild it from the log,
    /// which still exists in full, under the once-per-response rule.
    private func resetProjectDetail(of fingerprint: String, using connection: SQLiteConnection) throws {
        for sql in [
            "DELETE FROM project_usage_buckets WHERE session_id = ?;",
            "DELETE FROM project_detail_checkpoints WHERE fingerprint = ?;"
        ] {
            let statement = try prepare(sql, using: connection)
            defer { sqlite3_finalize(statement) }
            try bind(fingerprint, to: statement, at: 1, using: connection)
            try stepDone(statement, using: connection)
        }
    }
}

private struct UsageKey: Hashable {
    let provider: Provider
    let model: String
    let metric: UsageMetric
}

private struct ActivityKey: Hashable {
    let bucket: Int64
    let provider: Provider
    let model: String
    let counter: AgentActivityCounter
}

/// Finds where the old import put a copy, from the day- and hour-keyed tables every import wrote before usage
/// moved to quarter-hour buckets (v9). Those tables are frozen since, so a response with no legacy row for its
/// day was imported after v9 and sits in its own quarter hour.
private struct LegacyPlacement {
    private var noons = NoonBuckets()

    /// The buckets to take a copied usage metric from, in order, or `nil` when its placement is ambiguous.
    mutating func usageBuckets(
        for key: UsageKey,
        at timestamp: Date,
        amount: Int64,
        ledger: isolated SQLiteLedger,
        using connection: SQLiteConnection
    ) throws -> [Int64]? {
        let quarter = UsageBucket.start(of: timestamp)
        let days = try ledger.legacyDays(
            table: "daily_usage",
            column: "metric",
            name: key.metric.rawValue,
            provider: key.provider,
            model: key.model,
            containing: timestamp,
            using: connection
        )
        guard !days.isEmpty else { return [quarter] }
        let hours = try ledger.legacyHours(key.provider, key.model, key.metric, covering: timestamp, using: connection)
        if hours.isEmpty {
            // No hour row covers it: it was imported after v9 when the day's hourly rows hold all its usage, and
            // may sit in a day-only residual at noon otherwise.
            for day in days {
                let residual = try ledger.legacyDayResidual(day, key.provider, key.model, key.metric, using: connection)
                if residual != 0 { return nil }
            }
            return [quarter]
        }
        guard hours.count == 1, let hour = hours.first else { return nil }
        let legacy = (hour.start / UsageBucket.seconds) * UsageBucket.seconds
        guard legacy != quarter else { return [quarter] }
        return hour.quantity >= amount ? [legacy, quarter] : [quarter]
    }

    /// The buckets to take a copied usage-derived counter from, in order, or `nil` when its placement is
    /// ambiguous. Day-keyed activity was placed at local noon of its day and zone.
    mutating func activityBuckets(
        for key: ActivityKey,
        at timestamp: Date,
        amount: Int64,
        ledger: isolated SQLiteLedger,
        using connection: SQLiteConnection
    ) throws -> [Int64]? {
        let days = try ledger.legacyDays(
            table: "daily_agent_activity",
            column: "counter",
            name: key.counter.rawValue,
            provider: key.provider,
            model: key.model,
            containing: timestamp,
            using: connection
        )
        guard !days.isEmpty else { return [key.bucket] }
        let noonBuckets = Set(try days.map { try noons.bucket(day: $0.day, zone: $0.zone) })
        guard noonBuckets.count == 1, let legacy = noonBuckets.first else { return nil }
        guard legacy != key.bucket else { return [key.bucket] }
        let frozen = days.reduce(Int64(0)) { $0 + $1.quantity }
        return frozen >= amount ? [legacy, key.bucket] : [key.bucket]
    }
}

private struct LegacyDay {
    let day: String
    let zone: String
    let quantity: Int64
}

private struct LegacyHour {
    let start: Int64
    let quantity: Int64
}

private extension SQLiteLedger {
    private static let legacyUTC: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Legacy day rows of one series whose local day, in the zone they were recorded in, contains `timestamp`.
    func legacyDays(
        table: String,
        column: String,
        name: String,
        provider: Provider,
        model: String,
        containing timestamp: Date,
        using connection: SQLiteConnection
    ) throws -> [LegacyDay] {
        let candidates = [-86_400.0, 0, 86_400].map {
            LocalDay(date: timestamp.addingTimeInterval($0), calendar: Self.legacyUTC).value
        }
        let statement = try prepare(
            """
            SELECT local_day, time_zone, quantity FROM \(table)
            WHERE local_day IN (?, ?, ?) AND provider = ? AND observed_model_id = ? AND \(column) = ?;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        for (offset, day) in candidates.enumerated() {
            try bind(day, to: statement, at: Int32(offset + 1), using: connection)
        }
        try bind(provider.rawValue, to: statement, at: 4, using: connection)
        try bind(model, to: statement, at: 5, using: connection)
        try bind(name, to: statement, at: 6, using: connection)
        var rows: [LegacyDay] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            let day = try requiredText(statement, at: 0)
            let zone = try requiredText(statement, at: 1)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone) ?? TimeZone(identifier: "UTC")!
            guard LocalDay(date: timestamp, calendar: calendar).value == day else { continue }
            rows.append(LegacyDay(day: day, zone: zone, quantity: sqlite3_column_int64(statement, 2)))
        }
    }

    /// The part of a legacy day row its hour rows do not hold, which v9 placed at that day's noon.
    func legacyDayResidual(
        _ day: LegacyDay,
        _ provider: Provider,
        _ model: String,
        _ metric: UsageMetric,
        using connection: SQLiteConnection
    ) throws -> Int64 {
        let statement = try prepare(
            """
            SELECT ? - COALESCE(SUM(quantity), 0) FROM hourly_usage
            WHERE local_day = ? AND time_zone = ? AND provider = ? AND observed_model_id = ? AND metric = ?;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(day.quantity, to: statement, at: 1, using: connection)
        try bind(day.day, to: statement, at: 2, using: connection)
        try bind(day.zone, to: statement, at: 3, using: connection)
        try bind(provider.rawValue, to: statement, at: 4, using: connection)
        try bind(model, to: statement, at: 5, using: connection)
        try bind(metric.rawValue, to: statement, at: 6, using: connection)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw failure(sqlite3_errcode(connection.handle), using: connection)
        }
        return sqlite3_column_int64(statement, 0)
    }

    /// Legacy hour rows of one series whose hour contains `timestamp`, one per distinct hour start.
    func legacyHours(
        _ provider: Provider,
        _ model: String,
        _ metric: UsageMetric,
        covering timestamp: Date,
        using connection: SQLiteConnection
    ) throws -> [LegacyHour] {
        let instant = Int64(timestamp.timeIntervalSince1970.rounded(.down))
        let statement = try prepare(
            """
            SELECT hour_start, SUM(quantity) FROM hourly_usage
            WHERE hour_start > ? AND hour_start <= ? AND provider = ? AND observed_model_id = ? AND metric = ?
            GROUP BY hour_start;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(instant - 3_600, to: statement, at: 1, using: connection)
        try bind(instant, to: statement, at: 2, using: connection)
        try bind(provider.rawValue, to: statement, at: 3, using: connection)
        try bind(model, to: statement, at: 4, using: connection)
        try bind(metric.rawValue, to: statement, at: 5, using: connection)
        var rows: [LegacyHour] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            rows.append(LegacyHour(start: sqlite3_column_int64(statement, 0), quantity: sqlite3_column_int64(statement, 1)))
        }
    }
}
