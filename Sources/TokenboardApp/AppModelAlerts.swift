import Foundation
import TokenboardAppLogic
import TokenboardCore

extension AppModel {
    /// Asks macOS once, at launch, when any notification is on, then delivers anything already due.
    func prepareNotifications() async {
        await notifications.prepare(
            requestingPermission: workload.settings.notifications || alerts.settings.wantsNotifications
        )
        await workload.evaluate()
        observeAlerts(state)
    }

    /// Picks up a permission the user changed in System Settings while Tokenboard ran; called when the popover opens.
    func refreshNotificationPermission() async {
        guard await notifications.refreshPermission() else { return }
        await workload.evaluate()
        observeAlerts(state)
    }

    /// Hands each committed state to the alerts. Cheap: comparisons against what was reported, plus last week's
    /// insight report once a week.
    func observeAlerts(_ state: AppPublishedState) {
        let date = now()
        alerts.observe(AlertObservation(
            now: date,
            calendar: calendar,
            isReady: state.lifecycle == .ready,
            health: state.health,
            unpriced: lastSummary?.unpricedUsage,
            today: todaySpend(state.allTokenTodaySnapshot, at: date),
            insightHistory: state.insightHistory,
            gitLines: state.gitLines
        ))
    }

    private func todaySpend(_ snapshot: UsageHistorySnapshot?, at date: Date) -> AlertObservation.TodaySpend? {
        guard let snapshot, snapshot.tokenScope == .all, snapshot.currentInterval.contains(date) else { return nil }
        return AlertObservation.TodaySpend(
            day: LocalDay(date: snapshot.currentInterval.start, calendar: calendar),
            knownUSD: snapshot.breakdown.knownAPIEquivalentUSD,
            unpricedTokens: snapshot.breakdown.unpricedTokens,
            rates: snapshot.breakdown.exchangeRates?.rates
        )
    }
}
