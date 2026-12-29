import SwiftUI
import TokenboardAppLogic
import TokenboardCore

struct OnboardingView: View {
    static let commonSources: [Provider] = [.claudeCode, .codex]
    static let otherSources = Provider.allCases.filter { !commonSources.contains($0) }

    let model: AppModel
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
