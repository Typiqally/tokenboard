import AppKit
import SwiftUI
import TokenboardAppLogic
import TokenboardCore

struct DatabaseRecoveryView: View {
    let model: AppModel
    var quit: @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
    @State private var confirmedBackup: DatabaseBackup?

    var actionState: DatabaseRecoveryActionState { DatabaseRecoveryActionState(model: model) }

    var body: some View {
        if let screen = DatabaseRecoveryPresentation.make(model: model) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(screen.headline)
                        .font(.title.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(screen.explanation)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let backup = screen.backup {
                    LabeledContent("Latest backup", value: backup)
                }
                if let note = screen.note {
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
                if screen.isWorking { ProgressView().controlSize(.small) }
                if let next = screen.next {
                    Button { perform(next) } label: {
                        Text(next.title).fontWeight(.semibold).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                HStack {
                    Button(DatabaseRecoveryPresentation.showFiles) { model.revealLocalData() }
                        .disabled(!screen.canShowFiles)
                    if screen.offersQuit {
                        Button(DatabaseRecoveryPresentation.Action.quit.title) { quit() }.disabled(!screen.canQuit)
                    }
                }
            }
            .alert(item: $confirmedBackup) { backup in
                let prompt = DatabaseRecoveryPresentation.confirmation(for: backup)
                return Alert(
                    title: Text(prompt.title),
                    message: Text(prompt.message),
                    primaryButton: .destructive(Text(prompt.confirm)) {
                        Task { await model.restoreBackup(backup) }
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }

    private func perform(_ action: DatabaseRecoveryPresentation.Action) {
        switch action {
        case let .restore(backup): confirmedBackup = backup
        case .retryPreservation: Task { await model.retryDatabasePreservation() }
        case .quit: quit()
        }
    }
}
