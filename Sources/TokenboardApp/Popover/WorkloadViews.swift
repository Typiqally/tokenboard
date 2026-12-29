import SwiftUI
import TokenboardAppLogic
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
    static let track = Color(nsColor: .labelColor).opacity(0.08)
    static let band = Color(nsColor: .labelColor).opacity(0.16)
    static let fill = Color(nsColor: .labelColor).opacity(0.62)
    static let tick = Color(nsColor: .labelColor).opacity(0.36)
    static let warning = Color(nsColor: .systemOrange)
}

/// Pace meter, then the nudge banner or the quiet block line, between the hero and the timeline.
struct WorkloadDaySection: View {
    @ObservedObject var workload: WorkloadGuardController
    let dayOffset: Int
    let calendar: Calendar
    @Environment(\.workloadNow) private var now

    var body: some View {
        let selectedDay = WorkdayPopoverPresentation.dayStart(offset: dayOffset, now: now, calendar: calendar)
        if let presentation = workload.presentation(selectedDay: selectedDay, now: now) {
            VStack(alignment: .leading, spacing: 0) {
                WorkloadPaceMeter(pace: presentation.pace)
                    .padding(.horizontal, WorkdayPopoverMetrics.inset)
                    .padding(.top, -4)
                    .padding(.bottom, 14)
                if let banner = presentation.banner {
                    WorkloadNudgeBanner(banner: banner) {
                        Task { await workload.performAction(for: banner.kind) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                } else if let line = presentation.blockLine {
                    WorkloadBlockLine(line: line)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
            }
        }
    }
}

struct WorkloadPaceMeter: View {
    let pace: WorkloadPacePresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(WorkloadPalette.track).frame(height: 6)
                    if let band = pace.bandFractions {
                        Capsule()
                            .fill(WorkloadPalette.band)
                            .frame(width: max(2, width * (band.upperBound - band.lowerBound)), height: 6)
                            .offset(x: width * band.lowerBound)
                    }
                    Capsule()
                        .fill(pace.isAboveTypical ? WorkloadPalette.warning : WorkloadPalette.fill)
                        .opacity(pace.bandFractions == nil ? 0.5 : 1)
                        .frame(width: max(pace.fillFraction > 0 ? 3 : 0, width * pace.fillFraction), height: 6)
                    Rectangle()
                        .fill(WorkloadPalette.warning.opacity(0.8))
                        .frame(width: 1.5, height: 12)
                        .offset(x: min(width - 1.5, width * pace.limitFraction))
                }
                .frame(height: 12)
            }
            .frame(height: 12)
            HStack(spacing: 6) {
                label
                Spacer(minLength: 6)
                Text(pace.detail)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
        }
        .help(pace.accessibilityLabel)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pace.accessibilityLabel)
    }

    private var label: Text {
        guard let emphasis = pace.emphasis, pace.label.hasPrefix(emphasis) else {
            return Text(pace.label).foregroundStyle(.secondary)
        }
        let rest = String(pace.label.dropFirst(emphasis.count))
        return Text("\(Text(emphasis).foregroundStyle(WorkloadPalette.warning))\(Text(rest).foregroundStyle(.secondary))")
    }
}

struct WorkloadNudgeBanner: View {
    let banner: WorkloadBannerPresentation
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: banner.symbol)
                .font(.system(size: 13))
                .foregroundStyle(WorkloadPalette.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(banner.title).fontWeight(.semibold)
                Text(banner.message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(banner.accessibilityLabel)
            .accessibilityAddTraits(.updatesFrequently)
            Button(banner.actionTitle, action: action)
                .buttonStyle(WorkloadActionButtonStyle())
                .fixedSize()
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 9)
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(WorkloadPalette.warning.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(WorkloadPalette.warning.opacity(0.28))
        )
        .accessibilityElement(children: .contain)
    }
}

struct WorkloadBlockLine: View {
    let line: WorkloadBlockLinePresentation

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock")
                .foregroundStyle(.tertiary)
            Text(line.text)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 9).fill(WorkloadPalette.track))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.accessibilityLabel)
    }
}

/// "This week" load under the week strip.
struct WorkloadWeekLine: View {
    @ObservedObject var workload: WorkloadGuardController
    @Environment(\.workloadNow) private var now

    var body: some View {
        if let week = workload.presentation(selectedDay: now, now: now)?.week {
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    titleRow(week, detail: week.detail)
                    titleRow(week, detail: week.compactDetail)
                }
                .font(.system(size: 12))
                .monospacedDigit()
                .lineLimit(1)
                GeometryReader { proxy in
                    let width = proxy.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(WorkloadPalette.track).frame(height: 5)
                        Capsule()
                            .fill(week.isOverLimit ? WorkloadPalette.warning : WorkloadPalette.fill)
                            .frame(width: max(week.fillFraction > 0 ? 3 : 0, width * week.fillFraction), height: 5)
                        if let usual = week.usualFraction {
                            Rectangle()
                                .fill(WorkloadPalette.tick)
                                .frame(width: 1.5, height: 11)
                                .offset(x: min(width - 1.5, width * usual))
                        }
                        Rectangle()
                            .fill(WorkloadPalette.warning)
                            .frame(width: 1.5, height: 11)
                            .offset(x: min(width - 1.5, width * week.limitFraction))
                    }
                    .frame(height: 11)
                }
                .frame(height: 11)
            }
            .padding(.top, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(week.accessibilityLabel)
        }
    }

    private func titleRow(_ week: WorkloadWeekPresentation, detail: String) -> some View {
        HStack(spacing: 6) {
            title(week)
            Spacer(minLength: 6)
            Text(detail).foregroundStyle(.tertiary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func title(_ week: WorkloadWeekPresentation) -> some View {
        HStack(spacing: 0) {
            Text("This week ")
            Text(week.value).fontWeight(.semibold)
            if week.lacksRestDay {
                Text(", ").foregroundStyle(.secondary)
                Text("no rest day").foregroundStyle(WorkloadPalette.warning)
            }
        }
    }
}

private struct WorkloadActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .labelColor).opacity(configuration.isPressed ? 0.24 : 0.14))
            )
            .contentShape(Rectangle())
    }
}
