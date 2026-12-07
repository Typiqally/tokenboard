import Foundation

public struct UsageQueryService: Sendable {
    private let ledger: any LedgerStore

    public init(ledger: any LedgerStore) {
        self.ledger = ledger
    }

    public func summary(
        period: CalendarPeriod,
        now: Date,
        calendar: Calendar,
        tokenScope: UsageTokenScope = .all
    ) async throws -> UsageSummary {
        let interval = period.interval(containing: now, calendar: calendar)
        let rows = try await ledger.usageRows(in: interval, calendar: calendar)
        let activityRows = try await ledger.agentActivityRows(in: interval, calendar: calendar)
        let pricing = try await ledger.pricingSnapshot()
        let resolver = try PriceResolver(pricing: pricing)
        let allAnalysis = try resolver.analyze(rows: rows.filter { UsageTokenScope.all.includes($0.metric) })
        let analysis = tokenScope == .all ? allAnalysis : try resolver.analyze(
            rows: rows.filter { tokenScope.includes($0.metric) }
        )
        let resolution = analysis.resolution
        return UsageSummary(
            period: period,
            tokenTotal: resolution.tokenTotal,
            knownAPIEquivalentUSD: resolution.knownUSD,
            unpricedTokens: resolution.unpricedTokens,
            unpricedUsage: analysis.unpricedUsage,
            exchangeRates: pricing.latestExchangeRates,
            tokenScope: tokenScope,
            allTokenUnpricedTokens: allAnalysis.resolution.unpricedTokens,
            agentActivity: try AgentActivitySummary(activityRows: activityRows, usageRows: rows)
        )
    }

    public func history(
        range: UsageHistoryRange,
        now: Date,
        calendar: Calendar,
        provider: Provider? = nil,
        tokenScope: UsageTokenScope = .all
    ) async throws -> UsageHistorySnapshot {
        let snapshots = try await history(
            ranges: [range],
            now: now,
            calendar: calendar,
            provider: provider,
            tokenScope: tokenScope
        )
        guard let snapshot = snapshots[range] else {
            throw UsageHistoryError.calendarArithmeticFailure
        }
        return snapshot
    }

    public func history(
        ranges: [UsageHistoryRange],
        now: Date,
        calendar: Calendar,
        provider: Provider? = nil,
        tokenScope: UsageTokenScope = .all
    ) async throws -> [UsageHistoryRange: UsageHistorySnapshot] {
        let requestedRanges = Set(ranges)
        guard !requestedRanges.isEmpty else { return [:] }
        guard let today = calendar.dateInterval(of: .day, for: now) else {
            throw UsageHistoryError.calendarArithmeticFailure
        }

        var intervalsByRange: [UsageHistoryRange: HistoryIntervals] = [:]
        for range in requestedRanges {
            intervalsByRange[range] = try historyIntervals(
                range: range,
                today: today,
                calendar: calendar
            )
        }
        guard let queryStart = intervalsByRange.values.map(\.previous.start).min() else {
            throw UsageHistoryError.calendarArithmeticFailure
        }

        let queryInterval = DateInterval(start: queryStart, end: today.end)
        let queriedRows = try await ledger.usageRows(in: queryInterval, calendar: calendar)
        let allTokenRows = queriedRows.filter { provider == nil || $0.provider == provider }
        let rows = allTokenRows.filter { tokenScope.includes($0.metric) }
        let pricing = try await ledger.pricingSnapshot()
        let priceResolver = try PriceResolver(pricing: pricing)
        let agentActivityRows = try await ledger.agentActivityRows(in: queryInterval, calendar: calendar)
            .filter { provider == nil || $0.provider == provider }

        let hourlyCoverageStart = try await ledger.hourlyUsageCoverageStart()
        let hourlyRows: [HourlyUsageRow]
        if hourlyCoverageStart != nil {
            guard let hourlyQueryStart = intervalsByRange.values.map(\.current.start).min() else {
                throw UsageHistoryError.calendarArithmeticFailure
            }
            let queriedHourlyRows = try await ledger.hourlyUsageRows(
                in: DateInterval(start: hourlyQueryStart, end: today.end),
                calendar: calendar
            )
            hourlyRows = queriedHourlyRows.filter {
                (provider == nil || $0.provider == provider) && tokenScope.includes($0.metric)
            }
        } else {
            hourlyRows = []
        }
        let activityCoverageStart = try await ledger.activitySliceCoverageStart()
        let activityRows: [ActivitySliceRow]
        if activityCoverageStart != nil {
            let queriedActivityRows = try await ledger.activitySliceRows(
                in: queryInterval,
                calendar: calendar
            )
            activityRows = queriedActivityRows.filter {
                provider == nil || $0.provider == provider
            }
        } else {
            activityRows = []
        }
        let density = try await densityProfile(
            activityCoverageStart: activityCoverageStart,
            intervalsByRange: intervalsByRange,
            end: today.end,
            provider: provider,
            now: now,
            calendar: calendar
        )

        var snapshots: [UsageHistoryRange: UsageHistorySnapshot] = [:]
        for range in requestedRanges {
            guard let intervals = intervalsByRange[range] else {
                throw UsageHistoryError.calendarArithmeticFailure
            }
            let previousStartDay = LocalDay(
                date: intervals.previous.start,
                calendar: calendar
            ).value
            let currentStartDay = LocalDay(
                date: intervals.current.start,
                calendar: calendar
            ).value
            let rangeRows = rows.filter { $0.localDay.value >= previousStartDay }
            let currentRows = rangeRows.filter { $0.localDay.value >= currentStartDay }
            let previousRows = rangeRows.filter { $0.localDay.value < currentStartDay }
            let currentHourlyRows = hourlyRows.filter {
                $0.hourStart >= intervals.current.start
            }
            let rangeActivityRows = activityRows.filter {
                $0.sliceStart >= intervals.previous.start
            }
            let currentActivity = rangeActivityRows.filter {
                $0.sliceStart >= intervals.current.start
            }
            let previousActivity = rangeActivityRows.filter {
                $0.sliceStart < intervals.current.start
            }
            let currentAgentActivity = agentActivityRows.filter { $0.localDay.value >= currentStartDay }
            snapshots[range] = try historySnapshot(
                range: range,
                intervals: intervals,
                currentRows: currentRows,
                currentAllTokenRows: allTokenRows.filter { $0.localDay.value >= currentStartDay },
                previousRows: previousRows,
                currentHourlyRows: currentHourlyRows,
                currentAgentActivity: currentAgentActivity,
                currentActivity: currentActivity,
                previousActivity: previousActivity,
                activityCoverageStart: activityCoverageStart,
                density: density,
                now: now,
                calendar: calendar,
                provider: provider,
                pricing: pricing,
                priceResolver: priceResolver,
                tokenScope: tokenScope
            )
        }
        return snapshots
    }

    /// Tool calls per quarter hour for the current intervals, the ones focus is estimated for, and the baseline
    /// days before them. One indexed range read bounded by the longest requested range; ungraded when there is no
    /// focus to grade or tool calls were never counted.
    private func densityProfile(
        activityCoverageStart: Date?,
        intervalsByRange: [UsageHistoryRange: HistoryIntervals],
        end: Date,
        provider: Provider?,
        now: Date,
        calendar: Calendar
    ) async throws -> WorkDensityProfile {
        guard activityCoverageStart != nil,
              let start = intervalsByRange.values.map(\.current.start).min(),
              start < end else {
            return .ungraded
        }
        return try await densityProfile(
            in: DateInterval(start: start, end: end),
            provider: provider,
            now: now,
            calendar: calendar
        ).profile
    }

    /// The one way a density profile is read, so a day grades the same in every view: the tool calls of
    /// `interval` and of the baseline days before it. Also returns the rows read, for callers that need them.
    private func densityProfile(
        in interval: DateInterval,
        provider: Provider?,
        now: Date,
        calendar: Calendar
    ) async throws -> (profile: WorkDensityProfile, quarterHours: [AgentActivityQuarterHour]) {
        guard let coverageStart = try await ledger.agentActivityCoverageStart(.toolCalls) else {
            return (.ungraded, [])
        }
        let lookback = try WorkDensityProfile.lookbackStart(for: interval.start, calendar: calendar)
        let readStart = max(lookback, coverageStart)
        let quarterHours = try await ledger.agentActivityQuarterHours(
            .toolCalls,
            in: DateInterval(start: readStart, end: max(interval.end, readStart))
        )
        let profile = WorkDensityProfile(
            coverageStart: coverageStart,
            quarterHours: quarterHours,
            provider: provider,
            now: now,
            calendar: calendar
        )
        return (profile, quarterHours)
    }

    /// The workload guard's input: one bounded read of the last 35 local days of activity slices, with their
    /// focus blocks. Run with the popover's snapshot refreshes, never per render.
    public func workloadHistory(now: Date, calendar: Calendar) async throws -> WorkloadHistory {
        let interval = try WorkloadHistory.interval(endingAt: now, calendar: calendar)
        let coverageStart = try await ledger.activitySliceCoverageStart()
        let activity = coverageStart == nil
            ? []
            : try await ledger.activitySliceRows(in: interval, calendar: calendar)
        return try WorkloadHistory(
            interval: interval,
            coverageStart: coverageStart,
            activity: activity,
            calendar: calendar
        )
    }

    /// The Insights tab's input: one bounded read of the last `WorkInsightPolicy.historyDayCount` local days of
    /// activity slices, hourly tokens, and tool calls and typed prompts per quarter hour, across all providers and
    /// all tokens. Run with the popover's snapshot refreshes, never per render.
    public func insightHistory(now: Date, calendar: Calendar) async throws -> WorkInsightHistory {
        let interval = try WorkInsightHistory.interval(endingAt: now, calendar: calendar)
        let sliceCoverage = try await ledger.activitySliceCoverageStart()
        let toolCallCoverage = try await ledger.agentActivityCoverageStart(.toolCalls)
        let (density, toolCallsWithLookback) = try await densityProfile(
            in: interval,
            provider: nil,
            now: now,
            calendar: calendar
        )
        let intervalStart = Int64(interval.start.timeIntervalSince1970.rounded(.down))
        let toolCalls = toolCallsWithLookback.filter { $0.bucketStart >= intervalStart }
        let promptCoverage = try await ledger.humanPromptCoverageStart()
        let prompts = promptCoverage == nil
            ? [] : try await ledger.agentActivityQuarterHours(.tasks, in: interval)
        let tokenCoverage = try await ledger.hourlyUsageCoverageStart()
        let hourly = tokenCoverage == nil ? [] : try await ledger.hourlyUsageRows(in: interval, calendar: calendar)
        let activity = sliceCoverage == nil ? [] : try await ledger.activitySliceRows(in: interval, calendar: calendar)

        var tokensByHour: [Date: Int64] = [:]
        for row in hourly where UsageTokenScope.all.includes(row.metric) {
            tokensByHour[row.hourStart] = try checkedAdd(tokensByHour[row.hourStart, default: 0], row.quantity)
        }
        let focusCoverage: Date? = if let sliceCoverage, let toolCallCoverage {
            max(sliceCoverage, toolCallCoverage)
        } else {
            nil
        }
        return WorkInsightHistory(
            interval: interval,
            focusBlocks: try WorkPatternCalculator().focusBlocks(
                activity: activity,
                in: interval,
                calendar: calendar,
                density: density
            ),
            timeZoneIdentifier: calendar.timeZone.identifier,
            focusCoverageStart: focusCoverage,
            tokenCoverageStart: tokenCoverage,
            promptCoverageStart: promptCoverage,
            tokensByHour: tokensByHour,
            toolCallsByQuarterHour: try Self.sumByBucket(toolCalls),
            promptsByQuarterHour: try Self.sumByBucket(prompts)
        )
    }

    private static func sumByBucket(_ rows: [AgentActivityQuarterHour]) throws -> [Int64: Int64] {
        var sums: [Int64: Int64] = [:]
        for row in rows {
            let (sum, overflow) = sums[row.bucketStart, default: 0].addingReportingOverflow(row.quantity)
            guard !overflow else { throw LedgerError.quantityOverflow }
            sums[row.bucketStart] = sum
        }
        return sums
    }

    private func historyIntervals(
        range: UsageHistoryRange,
        today: DateInterval,
        calendar: Calendar
    ) throws -> HistoryIntervals {
        guard let currentStart = calendar.date(
            byAdding: .day,
            value: -(range.dayCount - 1),
            to: today.start
        ), let previousStart = calendar.date(
            byAdding: .day,
            value: -range.dayCount,
            to: currentStart
        ) else {
            throw UsageHistoryError.calendarArithmeticFailure
        }
        return HistoryIntervals(
            current: DateInterval(start: currentStart, end: today.end),
            previous: DateInterval(start: previousStart, end: currentStart)
        )
    }

    private func historySnapshot(
        range: UsageHistoryRange,
        intervals: HistoryIntervals,
        currentRows: [DailyUsageRow],
        currentAllTokenRows: [DailyUsageRow],
        previousRows: [DailyUsageRow],
        currentHourlyRows: [HourlyUsageRow],
        currentAgentActivity: [AgentActivityRow],
        currentActivity: [ActivitySliceRow],
        previousActivity: [ActivitySliceRow],
        activityCoverageStart: Date?,
        density: WorkDensityProfile,
        now: Date,
        calendar: Calendar,
        provider: Provider?,
        pricing: PricingSnapshot,
        priceResolver: PriceResolver,
        tokenScope: UsageTokenScope
    ) throws -> UsageHistorySnapshot {
        let breakdown = try usageBreakdown(
            rows: currentRows,
            pricing: pricing,
            priceResolver: priceResolver
        )
        let previousTotal = try tokenTotal(in: previousRows)
        let delta = breakdown.tokenTotal - previousTotal
        let percentChange: Decimal? = if previousTotal == 0 {
            nil
        } else {
            Decimal(delta) * 100 / Decimal(previousTotal)
        }

        let points = if range == .today {
            try hourlyPoints(
                rows: currentHourlyRows,
                dailyRows: currentRows,
                interval: intervals.current,
                calendar: calendar,
                pricing: pricing,
                priceResolver: priceResolver
            )
        } else {
            try dailyPoints(
                rows: currentRows,
                allTokenRows: currentAllTokenRows,
                agentActivityRows: currentAgentActivity,
                interval: intervals.current,
                calendar: calendar,
                pricing: pricing,
                priceResolver: priceResolver
            )
        }

        let workPatterns: WorkPatternSnapshot? = if let activityCoverageStart {
            try WorkPatternCalculator().make(
                currentRows: currentHourlyRows,
                currentActivity: currentActivity,
                previousActivity: previousActivity,
                currentInterval: intervals.current,
                previousInterval: intervals.previous,
                coverageStart: activityCoverageStart,
                now: now,
                calendar: calendar,
                density: density
            )
        } else {
            nil
        }

        return UsageHistorySnapshot(
            range: range,
            provider: provider,
            currentInterval: intervals.current,
            previousInterval: intervals.previous,
            points: points,
            comparison: UsageComparison(
                currentTokenTotal: breakdown.tokenTotal,
                previousTokenTotal: previousTotal,
                tokenDelta: delta,
                percentChange: percentChange
            ),
            breakdown: breakdown,
            workPatterns: workPatterns,
            tokenScope: tokenScope,
            agentActivity: try AgentActivitySummary(activityRows: currentAgentActivity, usageRows: currentAllTokenRows)
        )
    }

    private func hourlyPoints(
        rows: [HourlyUsageRow],
        dailyRows: [DailyUsageRow],
        interval: DateInterval,
        calendar: Calendar,
        pricing: PricingSnapshot,
        priceResolver: PriceResolver
    ) throws -> [UsageHistoryPoint] {
        var rowsByHour = Dictionary(grouping: rows, by: \.hourStart)
        var recordedTotals: [UsageRowKey: Int64] = [:]
        for row in rows {
            let key = UsageRowKey(row)
            recordedTotals[key] = try checkedAdd(recordedTotals[key, default: 0], row.quantity)
        }

        for dailyRow in dailyRows {
            let key = UsageRowKey(dailyRow)
            let recorded = recordedTotals[key, default: 0]
            guard recorded <= dailyRow.quantity else {
                throw UsageHistoryError.negativeQuantity
            }
            let baseline = dailyRow.quantity - recorded
            guard baseline > 0 else { continue }
            rowsByHour[interval.start, default: []].append(HourlyUsageRow(
                hourStart: interval.start,
                localDay: dailyRow.localDay,
                provider: dailyRow.provider,
                observedModelID: dailyRow.observedModelID,
                metric: dailyRow.metric,
                aggregation: dailyRow.aggregation,
                quantity: baseline
            ))
        }

        var points: [UsageHistoryPoint] = []
        // The same periods the ledger cut, so a 30-minute DST hour or a repeated hour lines up exactly.
        for period in LocalPeriod.periods(.hour, covering: interval, calendar: calendar) {
            let hourStart = period.start
            let hourRows = rowsByHour[hourStart, default: []].map(\.dailyRow)
            let breakdown = hourRows.isEmpty
                ? nil
                : try usageBreakdown(
                    rows: hourRows,
                    pricing: pricing,
                    priceResolver: priceResolver
                )
            points.append(UsageHistoryPoint(
                localDay: LocalDay(date: hourStart, calendar: calendar),
                hourStart: hourStart,
                tokenTotal: breakdown?.tokenTotal ?? 0,
                breakdown: breakdown
            ))
        }
        return points
    }

    private func dailyPoints(
        rows: [DailyUsageRow],
        allTokenRows: [DailyUsageRow],
        agentActivityRows: [AgentActivityRow],
        interval: DateInterval,
        calendar: Calendar,
        pricing: PricingSnapshot,
        priceResolver: PriceResolver
    ) throws -> [UsageHistoryPoint] {
        let rowsByDay = Dictionary(grouping: rows, by: { $0.localDay.value })
        // Activity coverage describes all recorded requests, independent of the token display filter.
        let allTokenRowsByDay = Dictionary(grouping: allTokenRows, by: { $0.localDay.value })
        let agentActivityByDay = Dictionary(grouping: agentActivityRows, by: { $0.localDay.value })

        var points: [UsageHistoryPoint] = []
        for period in LocalPeriod.periods(.day, covering: interval, calendar: calendar) {
            let day = LocalDay(date: period.start, calendar: calendar)
            let dayRows = rowsByDay[day.value] ?? []
            let dayActivity = agentActivityByDay[day.value] ?? []
            let allDayRows = allTokenRowsByDay[day.value] ?? []
            let breakdown = dayRows.isEmpty
                ? nil
                : try usageBreakdown(
                    rows: dayRows,
                    pricing: pricing,
                    priceResolver: priceResolver
                )
            points.append(UsageHistoryPoint(
                localDay: day,
                tokenTotal: breakdown?.tokenTotal ?? 0,
                breakdown: breakdown,
                agentActivity: allDayRows.isEmpty && dayActivity.isEmpty
                    ? nil
                    : try AgentActivitySummary(activityRows: dayActivity, usageRows: allDayRows)
            ))
        }
        return points
    }

    private func usageBreakdown(
        rows: [DailyUsageRow],
        pricing: PricingSnapshot,
        priceResolver: PriceResolver
    ) throws -> UsageBreakdown {
        let resolution = try priceResolver.resolve(rows: rows)
        return UsageBreakdown(
            tokenTotal: resolution.tokenTotal,
            knownAPIEquivalentUSD: resolution.knownUSD,
            unpricedTokens: resolution.unpricedTokens,
            exchangeRates: pricing.latestExchangeRates,
            providers: try providerBreakdown(rows),
            models: try modelBreakdown(rows),
            tokenTypes: try tokenTypeBreakdown(rows)
        )
    }

    private func providerBreakdown(
        _ rows: [DailyUsageRow]
    ) throws -> [ProviderUsageBreakdown] {
        var totals: [Provider: Int64] = [:]
        for row in rows where row.aggregation == .additive {
            totals[row.provider] = try checkedAdd(totals[row.provider, default: 0], row.quantity)
        }
        return totals.map(ProviderUsageBreakdown.init)
            .sorted {
                if $0.tokenTotal != $1.tokenTotal { return $0.tokenTotal > $1.tokenTotal }
                return $0.provider.rawValue < $1.provider.rawValue
            }
    }

    private func modelBreakdown(
        _ rows: [DailyUsageRow]
    ) throws -> [ModelUsageBreakdown] {
        var totals: [ModelBreakdownKey: Int64] = [:]
        for row in rows where row.aggregation == .additive {
            let key = ModelBreakdownKey(provider: row.provider, observedModelID: row.observedModelID)
            totals[key] = try checkedAdd(totals[key, default: 0], row.quantity)
        }
        return totals.map {
            ModelUsageBreakdown(
                provider: $0.key.provider,
                observedModelID: $0.key.observedModelID,
                tokenTotal: $0.value
            )
        }.sorted {
            if $0.tokenTotal != $1.tokenTotal { return $0.tokenTotal > $1.tokenTotal }
            if $0.provider != $1.provider { return $0.provider.rawValue < $1.provider.rawValue }
            return $0.observedModelID < $1.observedModelID
        }
    }

    private func tokenTypeBreakdown(
        _ rows: [DailyUsageRow]
    ) throws -> [TokenTypeUsageBreakdown] {
        var totals: [UsageTokenCategory: Int64] = [:]
        for row in rows where row.aggregation == .additive {
            guard let category = row.metric.tokenCategory else { continue }
            totals[category] = try checkedAdd(totals[category, default: 0], row.quantity)
        }
        return UsageTokenCategory.allCases.map {
            TokenTypeUsageBreakdown(category: $0, tokenTotal: totals[$0, default: 0])
        }
    }

    private func tokenTotal(in rows: [DailyUsageRow]) throws -> Int64 {
        try rows.reduce(into: Int64.zero) { total, row in
            guard row.aggregation == .additive else { return }
            total = try checkedAdd(total, row.quantity)
        }
    }

    private func checkedAdd(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        guard rhs >= 0 else { throw UsageHistoryError.negativeQuantity }
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { throw UsageHistoryError.tokenTotalOverflow }
        return result
    }
}

private struct ModelBreakdownKey: Hashable {
    let provider: Provider
    let observedModelID: String
}

private struct HistoryIntervals {
    let current: DateInterval
    let previous: DateInterval
}

private struct UsageRowKey: Hashable {
    let provider: Provider
    let observedModelID: String
    let metric: UsageMetric

    init(_ row: DailyUsageRow) {
        provider = row.provider
        observedModelID = row.observedModelID
        metric = row.metric
    }

    init(_ row: HourlyUsageRow) {
        provider = row.provider
        observedModelID = row.observedModelID
        metric = row.metric
    }
}

private extension HourlyUsageRow {
    var dailyRow: DailyUsageRow {
        DailyUsageRow(
            localDay: localDay,
            provider: provider,
            observedModelID: observedModelID,
            metric: metric,
            aggregation: aggregation,
            quantity: quantity
        )
    }
}
