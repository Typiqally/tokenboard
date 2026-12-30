import Foundation
import TokenboardCore

/// Changes from ⚙︎ → Notifications.
package enum AlertMenuCommand: Equatable, Sendable {
    case toggle(AlertKind)
    /// `nil` is off.
    case spendThreshold(SpendThreshold?)
}

/// What the alerts look at, taken from each published state. Reading it never queries anything: alerts ride on the
/// refreshes the popover already runs, so Tokenboard stays quiet at rest.
package struct AlertObservation {
    package let now: Date
    package let calendar: Calendar
    /// Health is only meaningful once sources are resolved; before that every source reads as not granted.
    package let isReady: Bool
    package let health: TokenboardHealth
    /// Today's unpriced models, `nil` before the first summary.
    package let unpriced: [UnpricedUsageGroup]?
    /// Today in all token categories, `nil` while unknown or still yesterday's.
    package let today: TodaySpend?
    package let insightHistory: WorkInsightHistory?
    package let gitLines: GitLinesLoadState

    package struct TodaySpend {
        package let day: LocalDay
        package let knownUSD: Decimal
        package let unpricedTokens: Int64
        package let rates: [DisplayCurrency: Decimal]?
    }
}

/// Decides which alerts are due from each observation (through `AlertPolicy`), remembers what it reported, and
/// delivers through the shared hub. Nothing is judged until macOS is known to deliver, so an alert is never marked
/// reported while the permission prompt is open or permission is denied. A kind that is turned off is still observed,
/// silently, so turning it on later does not replay old news.
@MainActor
package final class AlertController {
    package private(set) var settings: AlertSettings

    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "alerts")
    private let preferences: AppPreferences
    package let notifications: NotificationHub
    private var memory: AlertMemory
    private var lastObservation: AlertObservation?
    /// Runs when the user presses an alert's action button.
    package var onCopyPricingPrompt: (@MainActor () async -> Void)?
    package var onShowRelease: (@MainActor (ReleaseVersion) -> Void)?

    package init(preferences: AppPreferences, notifications: NotificationHub) {
        self.preferences = preferences
        self.notifications = notifications
        settings = preferences.alertSettings
        memory = preferences.alertMemory
        notifications.onAlertAction = { [weak self] kind in await self?.performAction(for: kind) }
    }

    package func performAction(for kind: AlertKind) async {
        switch kind {
        case .unpricedModel: await onCopyPricingPrompt?()
        case .newVersion: if let version = memory.announcedVersion { onShowRelease?(version) }
        case .trackingStopped, .weeklyInsight, .spendThreshold: notifications.onOpen?()
        }
    }

    // MARK: Observing

    package func observe(_ observation: AlertObservation) {
        lastObservation = observation
        guard notifications.canDeliver else { return }
        let before = memory
        var due: [DueAlert] = []
        if observation.isReady {
            due += AlertPolicy.tracking(
                AlertPolicy.trackingProblems(observation.health),
                now: observation.now,
                memory: &memory
            )
        }
        if let unpriced = observation.unpriced,
           let alert = AlertPolicy.unpriced(Set(unpriced.map(UnpricedModelKey.init)), memory: &memory) {
            due.append(alert)
        }
        if let alert = weeklyInsight(observation) { due.append(alert) }
        if let alert = spend(observation, announce: true) { due.append(alert) }
        if memory != before { preferences.alertMemory = memory }
        deliver(due.filter { settings.isEnabled($0.kind) })
    }

    /// A check found a newer version. Like the other alerts it is judged only once macOS is known to deliver.
    func reportNewVersion(_ version: ReleaseVersion) {
        guard notifications.canDeliver, let alert = AlertPolicy.newVersion(version, memory: &memory) else { return }
        preferences.alertMemory = memory
        if settings.isEnabled(.newVersion) { deliver([alert]) }
    }

    /// Computes last week's report only in the one observation a week where it is due.
    private func weeklyInsight(_ observation: AlertObservation) -> DueAlert? {
        guard let day = AlertPolicy.insightReportDay(now: observation.now, calendar: observation.calendar, memory: memory),
              let history = observation.insightHistory,
              observation.gitLines != .loading else { return nil }
        let snapshot: GitLineSnapshot? = if case let .counted(snapshot) = observation.gitLines { snapshot } else { nil }
        let report = WorkInsightCalculator().report(
            history: history,
            endingOn: day,
            calendar: observation.calendar,
            lines: { snapshot?.changedLines(in: $0) }
        )
        return AlertPolicy.recordInsight(report, now: observation.now, calendar: observation.calendar, memory: &memory)
    }

    private func spend(_ observation: AlertObservation, announce: Bool) -> DueAlert? {
        guard let today = observation.today else { return nil }
        return AlertPolicy.spend(
            day: today.day,
            knownUSD: today.knownUSD,
            unpricedTokens: today.unpricedTokens,
            rates: today.rates,
            threshold: settings.spendThreshold,
            announce: announce,
            memory: &memory
        )
    }

    private func deliver(_ due: [DueAlert]) {
        guard !due.isEmpty else { return }
        let contents = due.map(AlertPresentation.content)
        Task { @MainActor [notifications] in
            for content in contents where !(await notifications.deliver(content)) {
                Self.logger.error("Alert not delivered: \(content.kind.rawValue, privacy: .public)")
            }
        }
    }

    // MARK: Settings

    package func apply(_ command: AlertMenuCommand) async {
        var next = settings
        switch command {
        case let .toggle(kind):
            switch kind {
            case .trackingStopped: next.trackingProblems.toggle()
            case .unpricedModel: next.unpricedModels.toggle()
            case .weeklyInsight: next.weeklyInsights.toggle()
            case .spendThreshold: next.spendThreshold = nil
            case .newVersion: next.newVersions.toggle()
            }
        case let .spendThreshold(threshold):
            next.spendThreshold = threshold
        }
        let turnsOn = AlertKind.allCases.contains { next.isEnabled($0) && !settings.isEnabled($0) }
            || (next.spendThreshold != nil && next.spendThreshold != settings.spendThreshold)
        if turnsOn {
            guard notifications.isAvailable, await notifications.requestAuthorization() else { return }
        }
        preferences.alertSettings = next
        settings = preferences.alertSettings
        // A threshold already passed today is recorded, not announced: the user is looking at the menu right now.
        if let observation = lastObservation, notifications.canDeliver {
            _ = spend(observation, announce: false)
            preferences.alertMemory = memory
        }
    }
}
