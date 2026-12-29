import SwiftUI
import TokenboardCore

enum OnboardingCopy {
    static let privacy = "Only token counts, model IDs, and timestamps are read. Conversation content is never retained."
    static let sourceChoice = "Choose a folder for each tool you use. One is enough, and you can add more later."
    static let coverageNote = "Tokenboard cannot recover conversations deleted before this first import."
}

struct OnboardingActionState: Equatable {
    let canStartHistoricalImport: Bool
    let canSelectSources: Bool

    init(state: AppPublishedState) {
        canStartHistoricalImport = state.canStartHistoricalImport
        canSelectSources = state.lifecycle == .ready && !state.isImporting
    }
}

struct OnboardingView: View {
    static let commonSources: [Provider] = [.claudeCode, .codex]
    static let otherSources = Provider.allCases.filter { !commonSources.contains($0) }

    @ObservedObject var model: AppModel
    @State private var showsOtherSources: Bool

    init(model: AppModel) {
        self.model = model
        _showsOtherSources = State(initialValue: Self.otherSources.contains(where: model.hasActiveGrant))
    }

    var actionState: OnboardingActionState {
        OnboardingActionState(state: model.state)
    }

    var body: some View {
        Form {
            Section {
                Text(OnboardingCopy.privacy)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                ForEach(Self.commonSources, id: \.self, content: sourceRow)
                DisclosureGroup("Other tools", isExpanded: $showsOtherSources) {
                    ForEach(Self.otherSources, id: \.self, content: sourceRow)
                }
            } header: {
                Text("History folders")
            } footer: {
                Text(OnboardingCopy.sourceChoice)
            }

            Section {
                Text(OnboardingCopy.coverageNote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.online.isAvailable {
                OnlineChecksSection(online: model.online)
            }

            HStack {
                Spacer()
                Button("Start Historical Import") {
                    Task { await model.startHistoricalImport() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!actionState.canStartHistoricalImport)
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 520)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func sourceRow(_ provider: Provider) -> some View {
        let title = provider.displayName
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(sourceDetail(provider))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(model.hasActiveGrant(for: provider) ? "Change" : "Grant") {
                Task { await model.chooseSource(provider) }
            }
            .disabled(model.isSourceMutationInProgress)
            .disabled(!actionState.canSelectSources)
            .accessibilityLabel(
                model.hasActiveGrant(for: provider)
                    ? "Change \(title) folder"
                    : "Grant \(title) folder access"
            )
        }
    }

    private func sourceDetail(_ provider: Provider) -> String {
        guard model.hasActiveGrant(for: provider) else { return "Usually ~/\(provider.defaultLogDirectory)" }
        let count = model.sourceFileCounts[provider, default: 0]
        return count == 1 ? "1 log found" : "\(count) logs found"
    }
}

/// What goes online, with the choice, before Start Historical Import allows it.
private struct OnlineChecksSection: View {
    @ObservedObject var online: OnlineCheckController

    var body: some View {
        Section {
            Toggle("Update model prices", isOn: choice(\.updatesPrices))
            Toggle("Check for new versions", isOn: choice(\.checksForNewVersions))
        } header: {
            Text("Online checks")
        } footer: {
            Text(OnlineCheckDisclosure.message)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choice(_ check: WritableKeyPath<OnlineCheckSettings, Bool>) -> Binding<Bool> {
        Binding {
            online.settings[keyPath: check]
        } set: { isOn in
            var next = online.settings
            next[keyPath: check] = isOn
            Task { await online.update(next) }
        }
    }
}
