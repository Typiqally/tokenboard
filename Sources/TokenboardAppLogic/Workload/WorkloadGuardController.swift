import Foundation
import Observation
import TokenboardCore

/// Changes from ⚙︎ → Workload.
package enum WorkloadMenuCommand: Equatable, Sendable {
    case toggleBreakReminders
    case toggleEveningWindDown
    /// `nil` is Auto.
    case dailyLimit(Int?)
    case weeklyLimit(Int)
    case toggleNotifications
    case toggleWorkingDay(WorkWeekday)
}

/// Owns the workload guard at runtime: its preferences, the latest 35-day history, the nudge actions, opt-in
/// notifications, and a single one-shot timer that runs only while a block is in progress.
@MainActor
@Observable
package final class WorkloadGuardController {
    /// The evaluation timer never fires sooner than this after it is armed, so a deadline that is due now
    /// cannot spin.
    package static let minimumTimerDelay: TimeInterval = 30

    package private(set) var settings: WorkloadSettings
    package private(set) var state: WorkloadNudgeState
    package private(set) var history: WorkloadHistory?
    /// When the timer will next evaluate; `nil` while idle.
    package private(set) var scheduledEvaluation: Date?

    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "workload")
    private let preferences: AppPreferences
    private let now: @Sendable () -> Date
    private var calendar: Calendar
    package let notifications: NotificationHub
    private let screenLock: any ScreenLockMonitoring
    private var timer: Task<Void, Never>?
    private var revision = 0
    /// Filled while views read, so it is not observed; `revision` tells them when it is out of date.
    @ObservationIgnored private var cache: (key: CacheKey, assessment: WorkloadAssessment?)?
    private var isEvaluating = false
    @ObservationIgnored private var settingsObservers: [@MainActor (WorkloadSettings) -> Void] = []

    package init(
        preferences: AppPreferences,
        now: @escaping @Sendable () -> Date,
        calendar: Calendar,
        notifications: NotificationHub,
        screenLock: any ScreenLockMonitoring
    ) {
        self.preferences = preferences
        self.now = now
        self.calendar = calendar
        self.notifications = notifications
        self.screenLock = screenLock
        settings = preferences.workloadSettings
        state = preferences.workloadState(now: now())
        if settings.notifications { startScreenLockMonitor() }
        notifications.onWorkloadAction = { [weak self] kind in await self?.performAction(for: kind) }
    }

    /// Reminders are on by default. The first launch with them on asks macOS for permission once (through the hub);
    /// a refusal shows in the ⚙︎ menu and nothing is delivered until the user allows it in System Settings.
    package func prepareNotifications() async {
        await notifications.prepare(requestingPermission: settings.notifications)
        await evaluate()
    }

    /// The user turned notifications on but macOS did not allow them.
    package var notificationsDenied: Bool { notifications.denied }
    package var notificationsAvailable: Bool { notifications.isAvailable }

    // MARK: Reading

    /// The assessment at `date`, recomputed at most once a minute or when an input changes.
    package func assessment(at date: Date) -> WorkloadAssessment? {
        let key = CacheKey(
            revision: revision,
            minute: Int(date.timeIntervalSince1970 / 60),
            zone: calendar.timeZone.identifier,
            firstWeekday: calendar.firstWeekday
        )
        if let cache, cache.key == key { return cache.assessment }
        let assessment = history.flatMap { history in
            do {
                return try WorkloadGuard.evaluate(
                    history: history,
                    settings: settings,
                    state: state,
                    now: date,
                    calendar: calendar
                )
            } catch {
                Self.logger.error("Workload evaluation failed: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
        cache = (key, assessment)
        return assessment
    }

    package func presentation(selectedDay: Date, now date: Date) -> WorkloadPresentation? {
        assessment(at: date).map {
            WorkloadPresentation.make(
                assessment: $0,
                settings: settings,
                selectedDay: selectedDay,
                now: date,
                calendar: calendar
            )
        }
    }

    // MARK: Inputs

    /// Called with each popover snapshot refresh. `nil` keeps the last history (the query failed).
    /// - Returns: what sends the reminders now due. An import must not wait for it: a desktop whose notification
    ///   service is broken takes many seconds to say so.
    @discardableResult
    package func historyDidLoad(_ history: WorkloadHistory?, calendar: Calendar) -> Task<Void, Never> {
        self.calendar = calendar
        if let history { self.history = history }
        invalidate()
        return Task { await evaluate() }
    }

    /// The single action of the nudge on screen.
    package func performAction(for kind: WorkloadNudgeKind) async {
        let date = now()
        guard let nudge = assessment(at: date)?.active.first(where: { $0.kind == kind }) else { return }
        state.applyAction(for: nudge, now: date, calendar: calendar)
        preferences.setWorkloadState(state)
        invalidate()
        await evaluate()
    }

    /// Runs `observer` now and after every change of the settings or of what the assessment is made from, for what is
    /// drawn without SwiftUI, such as the menu bar.
    package func observeSettings(_ observer: @escaping @MainActor (WorkloadSettings) -> Void) {
        settingsObservers.append(observer)
        observer(settings)
    }

    package func apply(_ command: WorkloadMenuCommand) async {
        var next = settings
        switch command {
        case .toggleBreakReminders: next.breakReminders.toggle()
        case .toggleEveningWindDown: next.eveningWindDown.toggle()
        case let .dailyLimit(hours): next.dailyLimitHours = hours
        case let .weeklyLimit(hours): next.weeklyLimitHours = hours
        case let .toggleWorkingDay(day):
            if next.workingDays.contains(day) { next.workingDays.remove(day) } else { next.workingDays.insert(day) }
        case .toggleNotifications:
            if next.notifications {
                next.notifications = false
                screenLock.stop()
            } else {
                guard notifications.isAvailable, await notifications.requestAuthorization() else { return }
                next = settings
                next.notifications = true
                startScreenLockMonitor()
            }
        }
        preferences.workloadSettings = next
        settings = preferences.workloadSettings
        invalidate()
        await evaluate()
    }

    // MARK: Evaluation

    /// Re-evaluates now: delivers a due notification and re-arms the timer.
    package func evaluate() async {
        let date = now()
        guard let assessment = assessment(at: date) else {
            arm(nil)
            return
        }
        arm(assessment.nextEvaluation)
        await notifyIfDue(assessment, at: date)
    }

    /// Eligibility is per kind: a week reminder already sent (or a dismissed week nudge) never holds back the
    /// day's break or late reminder, even though the popover shows only the top nudge.
    private func notifyIfDue(_ assessment: WorkloadAssessment, at date: Date) async {
        guard settings.notifications, !isEvaluating, !screenLock.isLocked, notifications.isAvailable else { return }
        let blockStart = assessment.today.block?.start
        let due = assessment.active.filter {
            !state.hasNotified($0.kind, blockStart: blockStart, now: date, calendar: calendar)
        }
        guard !due.isEmpty else { return }
        isEvaluating = true
        defer { isEvaluating = false }
        for nudge in due {
            let banner = WorkloadPresentation.banner(nudge, settings: settings)
            let delivered = await notifications.deliver(NotificationContent(
                identifier: "workload.\(nudge.kind.rawValue)",
                kind: .workload(nudge.kind),
                title: banner.title,
                body: banner.message
            ))
            guard delivered else { continue }
            state.recordNotification(nudge.kind, blockStart: blockStart, at: date)
            preferences.setWorkloadState(state)
        }
    }

    /// One one-shot timer at the next moment the outcome can change, armed only while a block is in progress.
    private func arm(_ deadline: Date?) {
        timer?.cancel()
        timer = nil
        scheduledEvaluation = deadline
        guard let deadline else { return }
        let delay = max(deadline.timeIntervalSince(now()), Self.minimumTimerDelay)
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.evaluate()
        }
    }

    private func invalidate() {
        revision &+= 1
        cache = nil
        // Last, so an observer that asks for the assessment gets the new one.
        settingsObservers.forEach { $0(settings) }
    }

    private func startScreenLockMonitor() {
        screenLock.start { [weak self] locked in
            guard !locked else { return }
            Task { await self?.evaluate() }
        }
    }

    private struct CacheKey: Equatable {
        let revision: Int
        let minute: Int
        let zone: String
        let firstWeekday: Int
    }
}
