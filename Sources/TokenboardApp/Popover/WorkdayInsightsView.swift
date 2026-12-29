import SwiftUI
import TokenboardAppLogic
import TokenboardCore

/// The Insights tab: three rows of paired stats, each with a five-window mini chart and its change against the
/// user's typical, the last row pairing deep stretches with peak hours.
struct WorkdayInsightsView: View {
    let insights: WorkdayInsightsPresentation
    @Environment(\.densityColorScheme) private var densityColors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let learning = insights.learningMessage {
                Text(learning)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 4)
            }
            ForEach(Array(insights.pairs.enumerated()), id: \.offset) { index, pair in
                if index > 0 { Divider() }
                HStack(alignment: .top, spacing: 14) {
                    ForEach(pair) { cell($0) }
                }
                .padding(.vertical, 9)
            }
            Divider()
            HStack(alignment: .top, spacing: 14) {
                cell(insights.deepStretches)
                peakCell
            }
            .padding(.vertical, 9)
        }
    }

    private func cell(_ cell: WorkdayInsightCell) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            eyebrow(cell.title)
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(cell.valueTitle)
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    if let unit = cell.unitTitle {
                        Text(unit)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                InsightSparkline(bars: cell.bars)
                    .frame(width: 44, height: 18)
            }
            detail(cell)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(cell.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cell.accessibilityLabel)
    }

    private func detail(_ cell: WorkdayInsightCell) -> some View {
        let text: Text
        if let change = cell.changeTitle {
            let changeText = Text(change).fontWeight(.semibold).foregroundStyle(.primary)
            text = Text("\(cell.isUnusual ? changeText.underline(color: .secondary) : changeText) \(cell.detailTitle)")
        } else {
            text = Text(cell.detailTitle)
        }
        return text
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }

    @ViewBuilder
    private var peakCell: some View {
        VStack(alignment: .leading, spacing: 2) {
            eyebrow("Peak hours")
            if let peak = insights.peak {
                Text(peak.title)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                HStack(spacing: 1) {
                    ForEach(0..<24, id: \.self) { hour in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(peak.isPeak[hour]
                                ? densityColors.color(.dense)
                                : Color(nsColor: .labelColor).opacity(0.12 + 0.6 * peak.strengths[hour]))
                    }
                }
                .frame(height: 10)
                .padding(.top, 3)
            } else {
                Text("—")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Text("Under an hour of focus")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("The four hours with the most graded focus in these 7 days.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(insights.peak?.accessibilityLabel ?? "Peak hours, under an hour of focus")
    }

    private func eyebrow(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// Five weekly values as bars, this window bright and the earlier ones dim; gaps stay empty.
struct InsightSparkline: View {
    let bars: [Double?]

    var body: some View {
        GeometryReader { proxy in
            let count = max(bars.count, 1)
            let width = proxy.size.width / CGFloat(count)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, value in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color(nsColor: .labelColor).opacity(index == bars.count - 1 ? 0.9 : 0.25))
                        .frame(
                            width: max(width - 2, 1),
                            height: value.map { max(proxy.size.height * $0, 1.5) } ?? 0
                        )
                        .frame(width: width, height: proxy.size.height, alignment: .bottom)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The one-line note under the hero; clicking it opens the Insights tab.
struct WorkdayInsightNoteButton: View {
    let note: WorkdayInsightNote
    let open: () -> Void
    @Environment(\.densityColorScheme) private var densityColors

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                icon.font(.system(size: 11))
                Text(note.text)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(background, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help("Open Insights")
        .accessibilityLabel(note.text)
        .accessibilityHint("Opens Insights")
    }

    @ViewBuilder
    private var icon: some View {
        switch note.tone {
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
        case .positive:
            Image(systemName: "sparkle").foregroundStyle(densityColors.color(.dense))
        case .neutral:
            Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
    }

    private var background: Color {
        switch note.tone {
        case .warning: Color(nsColor: .systemOrange).opacity(0.14)
        case .positive, .neutral: Color(nsColor: .labelColor).opacity(0.07)
        }
    }
}
