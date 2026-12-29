import Foundation

/// The things besides workload reminders Tokenboard notifies about.
public enum AlertKind: String, CaseIterable, Codable, Sendable {
    /// A log folder or the database stopped being read as a whole, so the numbers silently stop moving.
    case trackingStopped
    /// A model in use has no price, so API-equivalent estimates leave it out.
    case unpricedModel
    /// Once a week: last week's one unusual insight, when there is one.
    case weeklyInsight
    /// Today's API equivalent passed the user's threshold.
    case spendThreshold
    /// GitHub lists a newer version of Tokenboard.
    case newVersion
}

/// A daily API-equivalent threshold, kept in the currency it was chosen in so the amount the user picked never drifts
/// with exchange rates.
public struct SpendThreshold: Codable, Hashable, Sendable {
    public let amount: Decimal
    public let currency: DisplayCurrency

    public init(amount: Decimal, currency: DisplayCurrency) {
        self.amount = amount
        self.currency = currency
    }

    /// The presets the ⚙︎ menu offers in `currency`. A native menu has no text field, so the steps are fixed and
    /// scaled to roughly the same spread in every currency.
    public static func choices(in currency: DisplayCurrency) -> [SpendThreshold] {
        let amounts: [Decimal] = switch currency {
        case .usd, .eur, .gbp: [10, 25, 50, 100, 250, 500]
        case .jpy: [1_000, 2_500, 5_000, 10_000, 25_000, 50_000]
        case .cny: [50, 100, 250, 500, 1_000, 2_500]
        }
        return amounts.map { SpendThreshold(amount: $0, currency: currency) }
    }
}

/// ⚙︎ → Notifications. Stored as one versioned JSON value; a key missing from older stored values takes its default.
public struct AlertSettings: Codable, Equatable, Sendable {
    public var trackingProblems: Bool
    public var unpricedModels: Bool
    public var weeklyInsights: Bool
    /// `nil` is off.
    public var spendThreshold: SpendThreshold?
    public var newVersions: Bool

    public static let `default` = AlertSettings()

    public init(
        trackingProblems: Bool = true,
        unpricedModels: Bool = true,
        weeklyInsights: Bool = true,
        spendThreshold: SpendThreshold? = nil,
        newVersions: Bool = true
    ) {
        self.trackingProblems = trackingProblems
        self.unpricedModels = unpricedModels
        self.weeklyInsights = weeklyInsights
        self.spendThreshold = spendThreshold
        self.newVersions = newVersions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AlertSettings.default
        trackingProblems = try container.decodeIfPresent(Bool.self, forKey: .trackingProblems) ?? defaults.trackingProblems
        unpricedModels = try container.decodeIfPresent(Bool.self, forKey: .unpricedModels) ?? defaults.unpricedModels
        weeklyInsights = try container.decodeIfPresent(Bool.self, forKey: .weeklyInsights) ?? defaults.weeklyInsights
        spendThreshold = try container.decodeIfPresent(SpendThreshold.self, forKey: .spendThreshold)
        newVersions = try container.decodeIfPresent(Bool.self, forKey: .newVersions) ?? defaults.newVersions
    }

    public func isEnabled(_ kind: AlertKind) -> Bool {
        switch kind {
        case .trackingStopped: trackingProblems
        case .unpricedModel: unpricedModels
        case .weeklyInsight: weeklyInsights
        case .spendThreshold: spendThreshold != nil
        case .newVersion: newVersions
        }
    }

    /// Any alert is on, so macOS permission is worth asking for.
    public var wantsNotifications: Bool { AlertKind.allCases.contains(where: isEnabled) }

    /// A threshold that is not positive is off.
    public func validated() -> AlertSettings {
        var copy = self
        if let threshold = spendThreshold, threshold.amount <= 0 { copy.spendThreshold = nil }
        return copy
    }
}

/// What stopped being tracked.
public enum AlertTrackingSource: Hashable, Sendable {
    case provider(Provider)
    case database

    var key: String {
        switch self {
        case let .provider(provider): provider.rawValue
        case .database: "database"
        }
    }
}

/// One model without a price.
public struct UnpricedModelKey: Hashable, Comparable, Sendable {
    public let provider: Provider
    /// `nil` when the logs carry no usable model name.
    public let modelID: String?

    public init(provider: Provider, modelID: String?) {
        self.provider = provider
        self.modelID = modelID
    }

    public init(_ group: UnpricedUsageGroup) {
        self.init(provider: group.provider, modelID: group.reason == .opaqueModel ? nil : group.observedModelID)
    }

    var key: String { "\(provider.rawValue)|\(modelID ?? "")" }

    public static func < (lhs: UnpricedModelKey, rhs: UnpricedModelKey) -> Bool { lhs.key < rhs.key }
}

/// One alert that is due.
public enum DueAlert: Equatable, Sendable {
    case trackingStopped(AlertTrackingSource, TokenboardHealthIssue)
    /// Sorted.
    case unpricedModels([UnpricedModelKey])
    case weeklyInsight(WorkInsightNote)
    /// `amount` is in the threshold's currency. `isPartial` when some of today's tokens have no price, so the real
    /// API equivalent is higher.
    case spendThreshold(SpendThreshold, amount: Decimal, isPartial: Bool)
    case newVersion(ReleaseVersion)

    public var kind: AlertKind {
        switch self {
        case .trackingStopped: .trackingStopped
        case .unpricedModels: .unpricedModel
        case .weeklyInsight: .weeklyInsight
        case .spendThreshold: .spendThreshold
        case .newVersion: .newVersion
        }
    }
}

/// What the alerts remember between launches, so each fires once on the change it reports and never again on launch.
public struct AlertMemory: Codable, Equatable, Sendable {
    public struct TrackingRecord: Codable, Equatable, Sendable {
        public var issue: String
        public var notifiedAt: Date
        /// False once the source recovered; kept so a problem that flaps back within the cooldown stays quiet.
        public var active: Bool
        /// When the source last read as fine again; the cooldown runs from here.
        public var recoveredAt: Date?
    }

    public var tracking: [String: TrackingRecord] = [:]
    /// Unpriced models already reported or present when the alert first looked, oldest first.
    public var knownUnpriced: [String] = []
    public var unpricedSeeded = false
    /// Start of the last local week whose insight was considered.
    public var insightWeekStart: Date?
    /// Local day (`LocalDay.value`) and threshold the spend alert last fired for.
    public var spendDay: String?
    public var spendThreshold: SpendThreshold?
    /// The last version reported.
    public var announcedVersion: ReleaseVersion?

    public init() {}
}

/// When alerts are due. Pure: everything it needs is passed in, and it only updates the memory it is given.
public enum AlertPolicy {
    /// A source that recovers and fails again with the same problem within this long is not reported again.
    public static let trackingCooldown: TimeInterval = 6 * 60 * 60
    /// Bound on remembered unpriced models.
    public static let knownUnpricedLimit = 500
    /// The weekly insight is not sent in the first hours of the week, when someone working late would get it.
    public static let insightEarliestHour = 6
    /// Two weekly insights are never closer than this, even if travelling moves the week's start.
    public static let insightMinimumSpacing: TimeInterval = 6 * 24 * 60 * 60

    // MARK: Tracking

    /// Health problems that mean a whole source stopped being recorded. A paused or skipped log file does not: the
    /// provider's other logs keep importing and the popover's status names it. Nor does a failed summary query or an
    /// invalid pricing update.
    public static func trackingProblems(_ health: TokenboardHealth) -> [AlertTrackingSource: TokenboardHealthIssue] {
        var problems: [AlertTrackingSource: TokenboardHealthIssue] = [:]
        for provider in Provider.allCases {
            if case let .warning(issue, _) = health.source(provider), stopsTracking(issue) {
                problems[.provider(provider)] = issue
            }
        }
        if case .recoveryRequired = health.database {
            problems[.database] = .integrityFailure
        }
        return problems
    }

    static func stopsTracking(_ issue: TokenboardHealthIssue) -> Bool {
        switch issue {
        case .staleBookmark, .missingRoot, .importFailure, .migrationFailure, .integrityFailure: true
        // Per file: the rest of the source keeps importing.
        case .unknownFormats, .truncatedLog, .replacedLog, .oversizedRecord, .unsafeSource, .missingStableIdentity: false
        case .applicationFailure, .invalidPricingCatalog: false
        }
    }

    /// Reports each source the moment it starts failing, or fails with a different problem. A source that is fine
    /// again is forgotten once it has stayed fine for the cooldown, so one healthy batch in a long outage never
    /// reports the outage twice, while the same problem returning much later is reported anew.
    public static func tracking(
        _ problems: [AlertTrackingSource: TokenboardHealthIssue],
        now: Date,
        memory: inout AlertMemory
    ) -> [DueAlert] {
        var due: [DueAlert] = []
        func withinCooldown(_ record: AlertMemory.TrackingRecord) -> Bool {
            record.active || now.timeIntervalSince(record.recoveredAt ?? record.notifiedAt) < trackingCooldown
        }
        for (key, record) in memory.tracking where record.active {
            if !problems.keys.contains(where: { $0.key == key }) {
                memory.tracking[key]?.active = false
                memory.tracking[key]?.recoveredAt = now
            }
        }
        for (source, issue) in problems.sorted(by: { $0.key.key < $1.key.key }) {
            if let record = memory.tracking[source.key], record.issue == issue.rawValue, withinCooldown(record) {
                memory.tracking[source.key]?.active = true
                memory.tracking[source.key]?.recoveredAt = nil
                continue
            }
            memory.tracking[source.key] = .init(issue: issue.rawValue, notifiedAt: now, active: true)
            due.append(.trackingStopped(source, issue))
        }
        memory.tracking = memory.tracking.filter { withinCooldown($0.value) }
        return due
    }

    // MARK: Unpriced models

    /// Reports models never seen unpriced before, in one alert. The first look only remembers what is there: those
    /// models are already listed under ⚙︎ → Pricing.
    public static func unpriced(_ current: Set<UnpricedModelKey>, memory: inout AlertMemory) -> DueAlert? {
        let known = Set(memory.knownUnpriced)
        let new = current.filter { !known.contains($0.key) }.sorted()
        memory.knownUnpriced += new.map(\.key)
        if memory.knownUnpriced.count > knownUnpricedLimit {
            memory.knownUnpriced.removeFirst(memory.knownUnpriced.count - knownUnpricedLimit)
        }
        guard memory.unpricedSeeded else {
            memory.unpricedSeeded = true
            return nil
        }
        return new.isEmpty ? nil : .unpricedModels(new)
    }

    // MARK: Weekly insight

    /// The last day of the finished week to report on, when this week's insight has not been considered yet.
    public static func insightReportDay(now: Date, calendar: Calendar, memory: AlertMemory) -> Date? {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now),
              calendar.component(.hour, from: now) >= insightEarliestHour || !calendar.isDate(now, inSameDayAs: week.start),
              memory.insightWeekStart.map({ $0 != week.start && now.timeIntervalSince($0) >= insightMinimumSpacing }) ?? true,
              let lastDay = calendar.date(byAdding: .day, value: -1, to: week.start) else { return nil }
        return lastDay
    }

    /// Marks this week's insight considered, whether or not it had anything to say.
    public static func recordInsight(
        _ report: WorkInsightReport?,
        now: Date,
        calendar: Calendar,
        memory: inout AlertMemory
    ) -> DueAlert? {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return nil }
        memory.insightWeekStart = week.start
        return report?.note.map(DueAlert.weeklyInsight)
    }

    // MARK: Spend

    /// Reports once per local day and threshold when today's known API equivalent reaches the threshold. Nothing is
    /// reported without a rate for the threshold's currency: a rate is never guessed.
    /// - Parameter announce: false records a threshold already passed without reporting it, for when the user has
    ///   just chosen it.
    public static func spend(
        day: LocalDay,
        knownUSD: Decimal,
        unpricedTokens: Int64,
        rates: [DisplayCurrency: Decimal]?,
        threshold: SpendThreshold?,
        announce: Bool = true,
        memory: inout AlertMemory
    ) -> DueAlert? {
        guard let threshold,
              !(memory.spendDay == day.value && memory.spendThreshold == threshold),
              let amount = CurrencyConverter.convert(usd: knownUSD, to: threshold.currency, rates: rates),
              amount >= threshold.amount else { return nil }
        memory.spendDay = day.value
        memory.spendThreshold = threshold
        return announce ? .spendThreshold(threshold, amount: amount, isPartial: unpricedTokens > 0) : nil
    }

    // MARK: New versions

    /// Reports each version once. The caller passes only versions newer than the running one; a tag published by
    /// mistake and withdrawn must not silence the real ones after it.
    public static func newVersion(_ version: ReleaseVersion, memory: inout AlertMemory) -> DueAlert? {
        guard memory.announcedVersion != version else { return nil }
        memory.announcedVersion = version
        return .newVersion(version)
    }
}
