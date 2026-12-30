import SwiftUI
import TokenboardAppLogic
import TokenboardCore

/// The tools found on this Mac, switched on, and one button that starts reading them.
struct OnboardingView: View {
    static let width: CGFloat = 360
    /// More tools than this scroll; the last one in sight is cut in half, which shows that there are more.
    private static let listHeight: CGFloat = 242
    private static let scrollsAbove = 5

    let firstRun: FirstRun

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(firstRun.headline)
                    .font(.title.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text(firstRun.explanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 14)

            if firstRun.tools.count > Self.scrollsAbove {
                ScrollView { tools }.frame(height: Self.listHeight)
            } else {
                tools
            }
            addFolder.padding(.vertical, 8)

            if firstRun.offersOnlineChecks {
                Divider().padding(.vertical, 8)
                online
            }
            if let problem = firstRun.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
            Button {
                Task { await firstRun.start() }
            } label: {
                Text(FirstRunCopy.start).fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!firstRun.canStart)
            .padding(.vertical, 12)
            Text(FirstRunCopy.coverage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: Self.width)
        .accessibilityElement(children: .contain)
    }

    private var tools: some View {
        VStack(spacing: 0) {
            ForEach(firstRun.tools) { tool in
                row {
                    if let maker = tool.maker {
                        ModelLogoView(maker: maker)
                    } else {
                        Circle().fill(.tertiary).frame(width: 7, height: 7).accessibilityHidden(true)
                    }
                } text: {
                    Text(tool.title)
                    Text(tool.folder)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(tool.folder)
                } isOn: {
                    Binding { tool.isOn } set: { firstRun.set(tool.provider, isOn: $0) }
                }
                .disabled(!firstRun.canChange)
            }
        }
    }

    private var addFolder: some View {
        Menu {
            ForEach(firstRun.choices, id: \.self) { provider in
                Button("\(provider.displayName)…") { Task { await firstRun.chooseFolder(for: provider) } }
            }
        } label: {
            Label(firstRun.addFolderTitle, systemImage: "folder")
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(!firstRun.canChange)
    }

    private var online: some View {
        row {
            Image(systemName: "arrow.clockwise").foregroundStyle(.secondary).accessibilityHidden(true)
        } text: {
            Text(FirstRunCopy.online)
            Text(FirstRunCopy.onlineDetail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } isOn: {
            Binding { firstRun.checksOnline } set: { isOn in Task { await firstRun.setChecksOnline(isOn) } }
        }
    }

    private func row(
        @ViewBuilder mark: () -> some View,
        @ViewBuilder text: () -> some View,
        isOn: () -> Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn()) {
            HStack(spacing: 10) {
                mark().frame(width: 16)
                VStack(alignment: .leading, spacing: 1) { text() }
                Spacer(minLength: 8)
            }
        }
        .toggleStyle(.switch)
        .padding(.vertical, 6)
    }
}
