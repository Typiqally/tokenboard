import SwiftUI
import TokenboardCore

/// The instant the popover is drawn for: `TimelineView`'s clock in the app, a fixed date in snapshot renders.
private struct WorkloadNowKey: EnvironmentKey {
    static let defaultValue = Date.distantPast
}

extension EnvironmentValues {
    var workloadNow: Date {
        get { self[WorkloadNowKey.self] }
        set { self[WorkloadNowKey.self] = newValue }
    }
}

/// Colours carry meaning only: neutral ink for amounts, orange for past a limit or above the typical band.
enum WorkloadPalette {
    static let track = Color(nsColor: .labelColor).opacity(0.1)
    static let band = Color(nsColor: .labelColor).opacity(0.2)
    static let fill = Color(nsColor: .labelColor).opacity(0.7)
    static let tick = Color(nsColor: .labelColor).opacity(0.5)
    static let warning = Color(nsColor: .systemOrange)
}

/// The selected day against the user's typical day and their limit, on the Pace page.
struct WorkloadPaceSection: View {
    @ObservedObject var workload: WorkloadGuardController
    let dayOffset: Int
    let calendar: Calendar
    @Environment(\.workloadNow) private var now

    var body: some View {
        let selectedDay = WorkdayPopoverPresentation.dayStart(offset: dayOffset, now: now, calendar: calendar)
        if let pace = workload.presentation(selectedDay: selectedDay, now: now)?.pace {
            VStack(alignment: .leading, spacing: 6) {
                label(pace).font(.system(size: 13))
                WorkloadMeter(
                    fill: pace.fillFraction,
                    band: pace.bandFractions,
                    isWarning: pace.isAboveTypical,
                    limit: pace.limitFraction
                )
                Text(pace.detail)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pace.accessibilityLabel)
        }
    }

    private func label(_ pace: WorkloadPacePresentation) -> Text {
        let emphasis = pace.emphasis ?? ""
        return Text("\(Text(emphasis).foregroundStyle(WorkloadPalette.warning))\(String(pace.label.dropFirst(emphasis.count)))")
    }
}

/// A thin track with an amount on it, the user's usual behind or beside it, and an orange tick at the limit.
struct WorkloadMeter: View {
    let fill: Double
    /// The typical range, behind the fill.
    var band: ClosedRange<Double>?
    /// The usual amount, as a neutral tick.
    var usual: Double?
    let isWarning: Bool
    let limit: Double

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(WorkloadPalette.track).frame(height: 6)
                if let band {
                    Capsule()
                        .fill(WorkloadPalette.band)
                        .frame(width: max(2, width * (band.upperBound - band.lowerBound)), height: 6)
                        .offset(x: width * band.lowerBound)
                }
                Capsule()
                    .fill(isWarning ? WorkloadPalette.warning : WorkloadPalette.fill)
                    .frame(width: fill > 0 ? max(6, width * fill) : 0, height: 6)
                if let usual { tick(WorkloadPalette.tick, at: usual, width: width) }
                tick(WorkloadPalette.warning, at: limit, width: width)
            }
            .frame(height: 12)
        }
        .frame(height: 12)
    }

    private func tick(_ color: Color, at fraction: Double, width: CGFloat) -> some View {
        Capsule()
            .fill(color)
            .frame(width: 2, height: 12)
            .offset(x: min(width - 2, width * fraction))
    }
}

/// Today's nudge with its action, or the quiet line about the block in progress: one row without a box.
struct WorkloadNudgeSection: View {
    @ObservedObject var workload: WorkloadGuardController
    let dayOffset: Int
    let calendar: Calendar
    @Environment(\.workloadNow) private var now

    var body: some View {
        let selectedDay = WorkdayPopoverPresentation.dayStart(offset: dayOffset, now: now, calendar: calendar)
        if let presentation = workload.presentation(selectedDay: selectedDay, now: now) {
            if let banner = presentation.banner {
                WorkloadNudgeRow(banner: banner) {
                    Task { await workload.performAction(for: banner.kind) }
                }
            } else if let line = presentation.blockLine {
                WorkloadBlockRow(line: line)
            }
        }
    }
}

struct WorkloadNudgeRow: View {
    let banner: WorkloadBannerPresentation
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: banner.symbol)
                .symbolVariant(.fill)
                .foregroundStyle(WorkloadPalette.warning)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(banner.rowTitle)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(banner.accessibilityLabel)
                .accessibilityAddTraits(.updatesFrequently)
            Button(banner.actionTitle, action: action)
                .buttonStyle(WorkloadActionButtonStyle())
                .fixedSize()
        }
        .font(.system(size: 13))
        .contentShape(Rectangle())
        .help("\(banner.title). \(banner.message)")
        .accessibilityElement(children: .contain)
    }
}

struct WorkloadBlockRow: View {
    let line: WorkloadBlockLinePresentation

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock").frame(width: 16)
            Text(line.rowTitle).monospacedDigit()
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(minHeight: 26)
        .contentShape(Rectangle())
        .help(line.text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.accessibilityLabel)
    }
}

/// The week's work so far, on its row of the front page.
struct WorkloadWeekValue: View {
    @ObservedObject var workload: WorkloadGuardController
    @Environment(\.workloadNow) private var now

    var body: some View {
        if let week = workload.presentation(selectedDay: now, now: now)?.week {
            Text(week.value)
                .foregroundStyle(week.warning == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(WorkloadPalette.warning))
                .accessibilityLabel(week.accessibilityLabel)
        }
    }
}

/// The week's work against the usual week and the weekly limit, on the This week page.
struct WorkloadWeekSection: View {
    @ObservedObject var workload: WorkloadGuardController
    @Environment(\.workloadNow) private var now

    var body: some View {
        if let week = workload.presentation(selectedDay: now, now: now)?.week {
            VStack(alignment: .leading, spacing: 6) {
                WorkdayPageHeadline(text: week.value)
                WorkloadMeter(
                    fill: week.fillFraction,
                    usual: week.usualFraction,
                    isWarning: week.isOverLimit,
                    limit: week.limitFraction
                )
                HStack(spacing: 8) {
                    Text(week.detail).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let warning = week.warning {
                        Text(warning).foregroundStyle(WorkloadPalette.warning)
                    }
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(week.accessibilityLabel)
        }
    }
}

private struct WorkloadActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(
                Capsule().fill(Color(nsColor: .labelColor).opacity(configuration.isPressed ? 0.24 : 0.12))
            )
            .contentShape(Capsule())
    }
}
