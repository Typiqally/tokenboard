import Foundation
import Observation
import TokenboardCore

/// Changes from ⚙︎ → Online Checks.
package enum OnlineCheckMenuCommand: Equatable, Sendable {
    case togglePrices
    case toggleNewVersions
    case checkNow
    case showRelease(ReleaseVersion)
}

/// The two things Tokenboard reads from the internet.
package protocol OnlineCheckFetching: Sendable {
    /// The published price list, unvalidated.
    func pricingCatalog() async throws -> Data
    func latestRelease() async throws -> ReleaseVersion
}

/// Reads the published price list and the newest version number from GitHub about once a day. Nothing is requested
/// before the user has seen the notice, or while both checks are off.
@MainActor
@Observable
package final class OnlineCheckController {
    package private(set) var settings: OnlineCheckSettings
    package private(set) var record: OnlineCheckRecord
    package private(set) var isDisclosed: Bool
    package private(set) var isChecking = false

    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "online")
    private let preferences: AppPreferences
    /// `nil` in tests and previews: they never go online.
    private let fetcher: (any OnlineCheckFetching)?
    /// `nil` in a bare development binary, which has no version to compare.
    private let currentVersion: ReleaseVersion?
    private let install: @Sendable (Data, Date) async throws -> PublishedCatalogResult
    private let now: @Sendable () -> Date
    private let clock: any IngestionClock
    private var isRunning = false
    private var schedule: Task<Void, Never>?
    private var check: Task<Void, Never>?

    /// Runs after a check found a version newer than this one.
    package var onNewVersion: (@MainActor (ReleaseVersion) -> Void)?

    package init(
        preferences: AppPreferences,
        fetcher: (any OnlineCheckFetching)?,
        currentVersion: ReleaseVersion?,
        now: @escaping @Sendable () -> Date,
        clock: any IngestionClock = ContinuousIngestionClock(),
        install: @escaping @Sendable (Data, Date) async throws -> PublishedCatalogResult
    ) {
        self.preferences = preferences
        self.fetcher = fetcher
        self.currentVersion = currentVersion
        self.now = now
        self.clock = clock
        self.install = install
        settings = preferences.onlineCheckSettings
        record = preferences.onlineCheckRecord
        isDisclosed = preferences.onlineCheckDisclosureVersion >= OnlineCheckDisclosure.version
    }

    package var isAvailable: Bool { fetcher != nil }
    package var needsDisclosure: Bool { isAvailable && !isDisclosed }
    package var canCheck: Bool { isAvailable && isDisclosed && !settings.isOffline }

    /// The newest known version, when it is newer than the running one.
    package var newVersion: ReleaseVersion? {
        guard settings.checksForNewVersions, let currentVersion, let latest = record.latestRelease,
              latest > currentVersion else { return nil }
        return latest
    }

    // MARK: Choices

    /// The user has seen what goes online and made a choice; only now may anything be requested.
    package func acknowledgeDisclosure(_ choice: OnlineCheckSettings? = nil) {
        guard isAvailable else { return }
        if let choice { store(choice) }
        preferences.onlineCheckDisclosureVersion = OnlineCheckDisclosure.version
        isDisclosed = true
        reschedule()
    }

    /// Turning a check on runs it right away; turning one off stops a request on its way and lets the other finish anew.
    package func update(_ next: OnlineCheckSettings) async {
        guard next != settings else { return }
        let turnsOn = (next.updatesPrices && !settings.updatesPrices)
            || (next.checksForNewVersions && !settings.checksForNewVersions)
        store(next)
        schedule?.cancel()
        let interrupted = check != nil
        await cancelCheck()
        if turnsOn || interrupted { await checkNow() }
        reschedule()
    }

    private func store(_ next: OnlineCheckSettings) {
        preferences.onlineCheckSettings = next
        settings = next
    }

    // MARK: Running

    package func start() {
        isRunning = true
        reschedule()
    }

    package func stop() async {
        isRunning = false
        let stopping = schedule
        reschedule()
        await cancelCheck()
        await stopping?.value
    }

    /// One sleeping task until the next check is due; nothing runs in between.
    private func reschedule() {
        schedule?.cancel()
        schedule = nil
        guard isRunning, canCheck else { return }
        schedule = Task { [weak self, clock] in
            while !Task.isCancelled, let wait = self?.secondsUntilDue() {
                if wait > 0 {
                    do { try await clock.sleep(for: .seconds(wait)) } catch { return }
                } else {
                    await self?.checkNow()
                }
            }
        }
    }

    private func secondsUntilDue() -> TimeInterval? {
        guard isRunning, canCheck else { return nil }
        let date = now()
        return record.nextDue(now: date).timeIntervalSince(date)
    }

    /// ⚙︎ → Check Now. The schedule follows its outcome, so a retry comes when the menu says it will.
    package func checkOnRequest() async {
        await checkNow()
        reschedule()
    }

    package func checkNow() async {
        if let check { return await check.value }
        guard isRunning, canCheck else { return }
        let task = Task { await performCheck() }
        check = task
        await task.value
        if check == task { check = nil }
    }

    private func cancelCheck() async {
        guard let check else { return }
        check.cancel()
        await check.value
        if self.check == check { self.check = nil }
    }

    private func performCheck() async {
        guard let fetcher else { return }
        isChecking = true
        defer { isChecking = false }
        // Stored first, so a crash during a check never turns into a request at every launch.
        let previousAttempt = record.lastAttempt
        record.lastAttempt = now()
        preferences.onlineCheckRecord = record

        var succeeded = true
        if settings.updatesPrices {
            succeeded = await attempt("price list") { [install, now] in
                let data = try await fetcher.pricingCatalog()
                try Task.checkCancellation()
                let result = try await install(data, now())
                Self.logger.notice("Price list checked: \(String(describing: result), privacy: .public)")
            } && succeeded
        }
        if settings.checksForNewVersions, currentVersion != nil, !Task.isCancelled {
            succeeded = await attempt("newest version") {
                let version = try await fetcher.latestRelease()
                try Task.checkCancellation()
                self.record.latestRelease = version
                Self.logger.notice("Newest version: \(version.description, privacy: .public)")
            } && succeeded
        }
        if Task.isCancelled {
            record.lastAttempt = previousAttempt
            preferences.onlineCheckRecord = record
            return
        }
        record.failures = succeeded ? 0 : record.failures + 1
        if succeeded { record.lastSuccess = now() }
        preferences.onlineCheckRecord = record
        if let newVersion { onNewVersion?(newVersion) }
    }

    private func attempt(_ name: String, _ work: @MainActor () async throws -> Void) async -> Bool {
        do {
            try await work()
            return true
        } catch {
            if !Task.isCancelled {
                Self.logger.error(
                    "Checking the \(name, privacy: .public) failed: \(String(describing: error), privacy: .public)"
                )
            }
            return false
        }
    }
}

/// The notice shown once before anything goes online, and the same words in the first-run window. Raise `version`
/// whenever what is requested or sent changes, so everyone is asked again.
package enum OnlineCheckDisclosure {
    package static let version = 1
    package static let title = "Let Tokenboard check GitHub?"
    package static let message = """
    About once a day, Tokenboard reads two public files from its GitHub page: the current model prices and the newest \
    version number. \
    Nothing about you or your usage is sent. GitHub sees your IP address, as with any website.

    New versions are never downloaded or installed for you. Change this at any time in \(SystemWording.current.settingsMenu) → Online Checks.
    """
    package static let allow = "Allow"
    package static let stayOffline = "Stay Offline"
}

extension AppPreferences {
    package enum OnlineCheckKey {
        package static let settings = "onlineChecks.settings.v1"
        package static let record = "onlineChecks.record.v1"
        package static let disclosureVersion = "onlineChecks.disclosureVersion"
    }

    package var onlineCheckSettings: OnlineCheckSettings {
        // Missing means never chosen; unreadable must not turn on what the user may have turned off.
        get {
            guard defaults.object(forKey: OnlineCheckKey.settings) != nil else { return .default }
            return decode(OnlineCheckSettings.self, forKey: OnlineCheckKey.settings) ?? .offline
        }
        set { encode(newValue, forKey: OnlineCheckKey.settings) }
    }

    package var onlineCheckRecord: OnlineCheckRecord {
        get { decode(OnlineCheckRecord.self, forKey: OnlineCheckKey.record) ?? OnlineCheckRecord() }
        set { encode(newValue, forKey: OnlineCheckKey.record) }
    }

    package var onlineCheckDisclosureVersion: Int {
        get { defaults.integer(forKey: OnlineCheckKey.disclosureVersion) }
        set { defaults.set(newValue, forKey: OnlineCheckKey.disclosureVersion) }
    }
}
