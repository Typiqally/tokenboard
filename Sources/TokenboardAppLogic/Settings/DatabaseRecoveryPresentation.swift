import Foundation
import TokenboardCore

/// What the recovery screen says and offers, from the damaged ledger until the app is opened again.
package struct DatabaseRecoveryPresentation: Equatable, Sendable {
    package enum Action: Equatable, Sendable {
        case restore(DatabaseBackup)
        case retryPreservation
        case quit

        package var title: String {
            switch self {
            case .restore: "Restore Latest Backup…"
            case .retryPreservation: "Retry"
            case .quit: "Quit Tokenboard"
            }
        }
    }

    package static let windowTitle = "Database Recovery"
    package static let showFiles = "Show Files"

    package let headline: String
    package let explanation: String
    /// When the latest backup was made.
    package let backup: String?
    /// What came of the last attempt, or that there is nothing to go back to.
    package let note: String?
    /// The one step that leads on, if there is one.
    package let next: Action?
    package let isWorking: Bool
    package let canShowFiles: Bool
    /// Quit beside the other actions; left out where it is `next`.
    package let offersQuit: Bool
    package let canQuit: Bool

    /// `nil` while the ledger is fine.
    @MainActor
    package static func make(model: AppModel) -> DatabaseRecoveryPresentation? {
        guard case .recoveryRequired = model.health.database else { return nil }
        let settings = model.settingsState
        let actions = DatabaseRecoveryActionState(model: model)
        func screen(
            _ headline: String, _ explanation: String, backup: String? = nil, note: String? = nil, next: Action?
        ) -> DatabaseRecoveryPresentation {
            DatabaseRecoveryPresentation(
                headline: headline, explanation: explanation, backup: backup, note: note, next: next,
                isWorking: model.isDatabaseRestoreInProgress, canShowFiles: actions.canReveal,
                offersQuit: next != .quit, canQuit: actions.canQuit
            )
        }
        let status = settings.statusMessage.map(sentence)
        guard !model.isDatabaseRestoreInProgress else {
            return screen("Restoring your history…", status ?? "This takes a moment.", next: nil)
        }
        switch settings.databaseRecoveryDisposition {
        case .none:
            let latest = settings.recoveryBackups.first
            return screen(
                "Your history needs repair",
                "Tokenboard's database did not pass its check, so nothing is read or changed until you decide.",
                backup: latest.map { date($0, month: .abbreviated) },
                note: status ?? (latest == nil && settings.hasLoadedRecoveryBackups
                    ? "There is no backup to go back to. Your tools' own logs are untouched." : nil),
                next: latest.map(Action.restore)
            )
        case .requiresRelaunch:
            return screen("Open Tokenboard again", status ?? "Quit and reopen Tokenboard.", next: .quit)
        case .preservationRetryRequired:
            return screen("One step is left", status ?? "Try again to finish.", next: .retryPreservation)
        case .preservationFailed:
            return screen("Your history needs a look", status ?? "Quit and reopen Tokenboard.", next: .quit)
        }
    }

    package static func confirmation(for backup: DatabaseBackup) -> ConfirmationPrompt {
        ConfirmationPrompt(
            title: "Restore the backup from \(date(backup, month: .wide))?",
            message: "It replaces Tokenboard's damaged database. The logs of your tools stay as they are.",
            confirm: "Restore",
            isDestructive: true
        )
    }

    private static func date(_ backup: DatabaseBackup, month: Date.FormatStyle.Symbol.Month) -> String {
        backup.modificationDate.formatted(.dateTime.day().month(month).hour().minute())
    }

    private static func sentence(_ status: String) -> String {
        status.hasSuffix(".") || status.hasSuffix("…") ? status : status + "."
    }
}

package struct DatabaseRecoveryActionState: Equatable {
    package let canReveal: Bool
    package let canRestore: Bool
    package let canQuit: Bool
    package let canRetryPreservation: Bool

    package init(canReveal: Bool, canRestore: Bool, canQuit: Bool, canRetryPreservation: Bool = false) {
        self.canReveal = canReveal
        self.canRestore = canRestore
        self.canQuit = canQuit
        self.canRetryPreservation = canRetryPreservation
    }

    @MainActor
    package init(model: AppModel) {
        let isIdle = !model.isDatabaseRestoreInProgress
        let needsRetry = model.databaseRecoveryPreservationRetryRequired
        self.init(
            canReveal: isIdle,
            canRestore: isIdle && !model.isDatabaseRecoveryActionLocked && !model.settingsState.recoveryBackups.isEmpty,
            canQuit: isIdle && !needsRetry,
            canRetryPreservation: isIdle && needsRetry
        )
    }
}
