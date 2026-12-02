import Foundation
import OSLog
import TokenboardCore

/// Changes from ⚙︎ → Workload.
enum WorkloadMenuCommand: Equatable {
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
final class WorkloadGuardController: ObservableObject {
    /// The evaluation timer never fires sooner than this after it is armed, so a deadline that is due now
    /// cannot spin.
    static let minimumTimerDelay: TimeInterval = 30

    @Published private(set) var settings: WorkloadSettings
    @Published private(set) var state: WorkloadNudgeState
    @Published private(set) var history: WorkloadHistory?
    /// The user turned notifications on but macOS did not allow them.
    @Published private(set) var notificationsDenied = false
    /// Clicking a delivered reminder opens the popover; set by the status item.
    var onOpenRequested: (@MainActor () -> Void)?
    /// When the timer will next evaluate; `nil` while idle.
    private(set) var scheduledEvaluation: Date?

    private static let logger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "workload")
    private let preferences: AppPreferences
    private let now: @Sendable () -> Date
    private var calendar: Calendar
    private let makeNotifier: @MainActor () -> (any WorkloadNotifying)?
    private var resolvedNotifier: (any WorkloadNotifying)??
    private let screenLock: any ScreenLockMonitoring
    private var timer: Task<Void, Never>?
    private var revision = 0
    private var cache: (key: CacheKey, assessment: WorkloadAssessment?)?
    private var isEvaluating = false

    init(
        preferences: AppPreferences,
        now: @escaping @Sendable () -> Date,
        calendar: Calendar,
        makeNotifier: @escaping @MainActor () -> (any WorkloadNotifying)? = { SystemWorkloadNotifier() },
        screenLock: (any ScreenLockMonitoring)? = nil
    ) {
        self.preferences = preferences
        self.now = now
        self.calendar = calendar
        self.makeNotifier = makeNotifier
        self.screenLock = screenLock ?? DistributedScreenLockMonitor()
        settings = preferences.workloadSettings
        state = preferences.workloadState(now: now())
        if settings.notifications { startScreenLockMonitor() }
    }

    /// Reminders are on by default. The first launch with them on asks macOS for permission once; a refusal shows
    /// in the Workload menu and nothing is delivered until the user allows it in System Settings.
    func prepareNotifications() async {
        guard let notifier else { return }
        notifier.setResponseHandler { [weak self] response in
            Task { @MainActor [weak self] in await self?.handle(response) }
        }
        guard settings.notifications else { return }
        switch await notifier.permission() {
        case .allowed: notificationsDenied = false
        case .denied: notificationsDenied = true
        case .notDetermined: notificationsDenied = !(await notifier.requestAuthorization())
        }
        await evaluate()
    }

    func handle(_ response: WorkloadNotificationResponse) async {
        switch response {
        case let .action(kind): await performAction(for: kind)
        case .open: onOpenRequested?()
        }
    }

    var notificationsAvailable: Bool { notifier != nil }

    // MARK: Reading

    /// The assessment at `date`, recomputed at most once a minute or when an input changes.
    func assessment(at date: Date) -> WorkloadAssessment? {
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

    func presentation(selectedDay: Date, now date: Date) -> WorkloadPresentation? {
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
    func historyDidLoad(_ history: WorkloadHistory?, calendar: Calendar) async {
        self.calendar = calendar
        if let history { self.history = history }
        invalidate()
        await evaluate()
    }

    /// The single action of the nudge on screen.
    func performAction(for kind: WorkloadNudgeKind) async {
        let date = now()
        guard let nudge = assessment(at: date)?.active.first(where: { $0.kind == kind }) else { return }
        state.applyAction(for: nudge, now: date, calendar: calendar)
        preferences.setWorkloadState(state)
        invalidate()
        await evaluate()
    }

    func apply(_ command: WorkloadMenuCommand) async {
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
                guard let notifier else { return }
                guard await notifier.requestAuthorization() else {
                    notificationsDenied = true
                    return
                }
                notificationsDenied = false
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
    func evaluate() async {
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
        guard settings.notifications, !isEvaluating, !screenLock.isLocked, let notifier else { return }
        let blockStart = assessment.today.block?.start
        let due = assessment.active.filter {
            !state.hasNotified($0.kind, blockStart: blockStart, now: date, calendar: calendar)
        }
        guard !due.isEmpty else { return }
        isEvaluating = true
        defer { isEvaluating = false }
        for nudge in due {
            let banner = WorkloadPresentation.banner(nudge, settings: settings)
            let delivered = await notifier.deliver(WorkloadNotificationContent(
                identifier: "workload.\(nudge.kind.rawValue)",
                kind: nudge.kind,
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
    }

    private var notifier: (any WorkloadNotifying)? {
        if let resolvedNotifier { return resolvedNotifier }
        let notifier = makeNotifier()
        resolvedNotifier = .some(notifier)
        return notifier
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
