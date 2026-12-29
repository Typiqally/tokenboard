import Foundation
import os
import TokenboardAppLogic
import TokenboardCore

/// Lines from git: when they are read, and turning the setting on and off.
///
/// A read runs off the main actor in `GitLineService`, one at a time. It follows the history refresh but at most
/// every five minutes, runs at once on a day or zone change, and when the popover opens with data older than a
/// minute. A read that fails keeps the last good result on screen.
@MainActor
extension AppModel {
    static let gitLinesHistoryRefreshAge: TimeInterval = 5 * 60
    static let gitLinesPopoverRefreshAge: TimeInterval = 60
    nonisolated static let gitLinesLogger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "git-lines")

    /// Reads unless the last read is younger than `maximumAge`. A read requested while one runs is folded into a
    /// second read right after it when `maximumAge` is zero, so new repositories or a new day are never missed.
    func refreshGitLines(maximumAge: TimeInterval) {
        guard gitLineCountingEnabled, let gitLines, isReadyForSources,
              !isDatabaseRestoreInProgress, !isDatabaseRecoveryActionLocked else { return }
        if gitLinesReadTask != nil {
            if maximumAge == 0 { gitLinesRereadRequested = true }
            return
        }
        if let last = gitLinesLastReadAt, now().timeIntervalSince(last) < maximumAge { return }
        gitLinesReadGeneration &+= 1
        let generation = gitLinesReadGeneration
        gitLinesReadTask = Task { @MainActor [weak self] in
            var again = true
            while again {
                guard let self, self.gitLinesReadGeneration == generation else { return }
                self.gitLinesRereadRequested = false
                let requestedAt = self.now()
                let since = Self.gitLinesWindowStart(now: requestedAt, calendar: self.calendar)
                let result = await gitLines.read(since: since)
                guard self.gitLinesReadGeneration == generation, self.gitLineCountingEnabled else { return }
                self.applyGitLines(result, requestedAt: requestedAt)
                again = self.gitLinesRereadRequested
            }
            if let self, self.gitLinesReadGeneration == generation { self.gitLinesReadTask = nil }
        }
    }

    /// The days the Insights tab compares (the popover's seven days and the four earlier windows of the oldest),
    /// with one more day of margin so a zone change can still be cut from the same read.
    nonisolated static func gitLinesWindowStart(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        let days = WorkInsightPolicy.historyDayCount
        return calendar.date(byAdding: .day, value: -days, to: today)
            ?? today.addingTimeInterval(-TimeInterval(days) * 86_400)
    }

    private func applyGitLines(_ result: GitLineReadResult, requestedAt: Date) {
        var next = state
        switch result {
        case let .counted(snapshot):
            next.gitLines = .counted(snapshot)
            gitLinesLastReadAt = requestedAt
        case .unavailable:
            next.gitLines = .unavailable
            gitLinesLastReadAt = requestedAt
        case .failed:
            // The last good result stays; the next refresh tries again.
            return
        }
        commitState(next)
    }

    /// Turns line counting on or off. Off stops every git run, waits until no background resolution can write,
    /// and securely deletes the stored repository roots. On marks imported history for the one-time repository
    /// discovery, which the next import runs, then reads.
    func setGitLineCounting(_ enabled: Bool) async {
        guard let gitLines, enabled != gitLineCountingEnabled,
              !isDatabaseRestoreInProgress, !isDatabaseRecoveryActionLocked,
              state.lifecycle != .shuttingDown, state.lifecycle != .stopped else { return }
        preferences.gitLineCountingEnabled = enabled
        gitLineCountingEnabled = enabled
        var next = state
        next.gitLines = enabled ? .loading : .off
        commitState(next)
        gitLinesReadGeneration &+= 1
        let read = gitLinesReadTask
        read?.cancel()
        gitLinesReadTask = nil
        gitLinesLastReadAt = nil
        await read?.value
        await gitLines.setEnabled(enabled)
        guard enabled else {
            do {
                try await ledger.deleteRepositoryRoots()
            } catch {
                publishWarning(
                    .applicationFailure,
                    message: "Repository list could not be deleted: \(Self.errorDescription(error))"
                )
            }
            return
        }
        do {
            try await ledger.markRepositoryDiscoveryPending()
        } catch {
            Self.gitLinesLogger.error(
                "Repository discovery not scheduled: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
        refreshGitLines(maximumAge: 0)
        // The discovery pass runs after an import; start one once none is running.
        while let activity { await activity.task.value }
        await refresh()
    }

    /// With counting off, no repository path may stay: a restored backup can bring some back. They are securely
    /// deleted before anything scans. A failure is logged and retried on the next launch; it never blocks startup.
    func prepareGitLineCountingAtStartup() async {
        guard let gitLines else { return }
        await gitLines.setEnabled(gitLineCountingEnabled)
        guard !gitLineCountingEnabled else { return }
        do {
            guard try await ledger.hasRepositoryRoots() else { return }
            try await ledger.deleteRepositoryRoots()
            Self.gitLinesLogger.notice("Deleted repository roots stored while counting is off")
        } catch {
            Self.gitLinesLogger.error(
                "Repository roots purge failed: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }
}
