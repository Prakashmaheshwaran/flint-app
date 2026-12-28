import SwiftUI
import FlintCore

struct ScheduleWeekView: View {
    @ObservedObject var vm: SchedulesViewModel
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var overlapsOnly = false
    @State private var dailyLimitCount: Int?
    @Environment(\.scenePhase) private var scenePhase

    private func refreshLimits() {
        dailyLimitCount = FlintLimitsController().limitsIfAvailable()?.filter(\.enabled).count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if vm.readFailed {
                        RuleReadFailureCard(list: .schedules, retry: refresh)
                    } else {
                        let week = ScheduleWeek(rules: vm.rules, timeline: vm.timeline)
                        ScheduleWeekHeading(week: week)
                        if let count = dailyLimitCount {
                            if count > 0 {
                                Text(count == 1
                                    ? "One daily limit also applies independently. It resets at midnight in its saved time zone."
                                    : "\(count) daily limits run independently. Each resets at midnight in its saved time zone.")
                                    .flintSecondary(15)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            Text("Daily limits couldn’t be loaded. They may still apply. Check Limits or pull to refresh.")
                                .flintSecondary(15)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if vm.listFailure != nil || !vm.armFailures.isEmpty {
                            Label("Some schedules need attention. Check Rules for details.", systemImage: "exclamationmark.triangle")
                                .font(FlintFont.text(15, weight: .semibold))
                                .foregroundStyle(FlintBrand.emberText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if week.days.count != 7 || !week.unresolved.isEmpty {
                            Label("Some times couldn’t be calculated. Check these schedules in Rules.", systemImage: "exclamationmark.triangle")
                                .flintSection()
                            if !week.unresolved.isEmpty { Text(week.unresolved.joined(separator: ", ")).flintSecondary(15) }
                            Button("Try again", action: refresh).buttonStyle(GhostButtonStyle())
                        }
                        if !week.pending.isEmpty {
                            Text("Later times are hidden until pending changes take effect for \(week.pending.joined(separator: ", ")).")
                                .flintSecondary(15)
                        }
                        if week.overlapDays > 0 {
                            Toggle("Only days with overlaps", isOn: $overlapsOnly)
                                .font(FlintFont.text(16, weight: .medium))
                                .foregroundStyle(FlintBrand.bone)
                                .tint(FlintBrand.emberText)
                                .frame(minHeight: 44)
                        }
                        ForEach(week.days) { day in
                            if !overlapsOnly || week.overlapDays == 0 || day.hasOverlap {
                                ScheduleDayCard(day: day, now: vm.timeline.now)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .refreshable {
                refresh()
                refreshLimits()
            }
            .background(FlintGroundBackground(fadeHeight: 220, glow: 0.10))
            .navigationTitle("Next 7 days")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.foregroundStyle(FlintBrand.emberText)
                }
            }
        }
        .onAppear {
            refresh()
            refreshLimits()
        }
        .onChange(of: scenePhase) { if $0 == .active { refreshLimits() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in refreshLimits() }
    }
}

struct ScheduleWeekHeading: View {
    let week: ScheduleWeek

    private var summary: String {
        if week.days.count != 7 || !week.unresolved.isEmpty { return "Partial schedule" }
        switch week.scheduledDays {
        case 0: return !week.pending.isEmpty ? "Changes pending" : "No times planned"
        case 1: return "1 day scheduled"
        default: return "\(week.scheduledDays) days scheduled"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("From \(week.startingAt) · \(week.location) time")
                .flintEyebrow(FlintBrand.emberText)
                .fixedSize(horizontal: false, vertical: true)
            Text(summary)
                .flintTitle(27)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(week.overlapDays > 0
                ? "Schedules can overlap even when they cover different apps. Each keeps its own end time."
                : "Only enabled schedules appear here. Check Today for current protection.")
                .font(FlintFont.text(15, relativeTo: .body))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum ScheduleDayBarMetrics {
    static func showsBar(for typeSize: DynamicTypeSize) -> Bool {
        !typeSize.isAccessibilitySize
    }

    static func elapsedFraction(for day: ScheduleWeek.Day, now: Date?) -> Double? {
        guard day.window.duration > 0 else { return nil }
        let reference = now ?? day.visibleFrom
        guard reference > day.window.start, reference < day.window.end else { return nil }
        return min(max(reference.timeIntervalSince(day.window.start) / day.window.duration, 0), 1)
    }
}

struct ScheduleDayCard: View {
    let day: ScheduleWeek.Day
    var now: Date? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var overlapIconSize: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var dotIconSize: CGFloat = 7
    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 15

    var body: some View {
        FlintCard {
            VStack(alignment: .leading, spacing: 13) {
                Text(day.title)
                    .font(FlintFont.text(18, weight: .bold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if day.entries.isEmpty {
                    Text("No times to show").flintSecondary(14)
                } else {
                    if ScheduleDayBarMetrics.showsBar(for: typeSize) {
                        bar
                    }
                    if day.hasOverlap {
                        Label("Overlap · \(day.overlapTimes.joined(separator: ", "))",
                              systemImage: "square.on.square")
                            .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(day.entries) { item in
                        FlintHairline().accessibilityHidden(true)
                        entry(item)
                    }
                }
            }
        }
    }

    private var bar: some View {
        let elapsed = ScheduleDayBarMetrics.elapsedFraction(for: day, now: now)
        return VStack(spacing: 5) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(FlintBrand.bone(0.09))
                        .overlay(alignment: .leading) {
                            if let elapsed, elapsed > 0 {
                                Rectangle()
                                    .fill(FlintBrand.bone(0.22))
                                    .frame(width: max(1, proxy.size.width * elapsed))
                            }
                        }
                        .clipShape(Capsule())
                        .frame(height: 7)
                    ForEach(day.periods) { period in
                        let start = period.window.start.timeIntervalSince(day.window.start) / day.window.duration
                        let width = period.window.duration / day.window.duration
                        Rectangle()
                            .fill(period.overlapping ? FlintBrand.emberText : FlintBrand.ember)
                            .frame(width: max(1, proxy.size.width * width), height: period.overlapping ? 14 : 7)
                            .offset(x: proxy.size.width * start)
                    }
                    ForEach(day.ticks, id: \.self) { tick in
                        Rectangle().fill(FlintBrand.mist.opacity(0.52))
                            .frame(width: 1, height: 14)
                            .offset(x: proxy.size.width * tick)
                    }
                    if let elapsed, elapsed > 0 {
                        let tickX = min(max(0, proxy.size.width * elapsed - 1), max(0, proxy.size.width - 2))
                        Capsule()
                            .fill(FlintBrand.bone)
                            .frame(width: 2, height: 14)
                            .offset(x: tickX)
                    }
                }
                .frame(width: proxy.size.width, height: 14, alignment: .leading)
                .clipped()
            }
            .frame(height: 14)
            HStack {
                Text("00:00")
                Spacer()
                Text("24:00")
            }
            .overlay {
                if day.ticks.count == 3 {
                    GeometryReader { proxy in
                        Text("12:00")
                            .fixedSize()
                            .position(x: proxy.size.width * day.ticks[1], y: proxy.size.height / 2)
                    }
                }
            }
            .font(FlintFont.text(11, weight: .medium, relativeTo: .caption2))
            .monospacedDigit()
            .foregroundStyle(FlintBrand.mist)
        }
        .accessibilityHidden(true)
    }

    private func entry(_ item: ScheduleWeek.Entry) -> some View {
        let name = Text(item.name)
            .font(FlintFont.text(16, weight: .semibold, relativeTo: .body))
            .foregroundStyle(FlintBrand.bone)
            .fixedSize(horizontal: false, vertical: true)
        let timing = Text(item.once ? "\(item.time) · once" : item.time)
            .font(FlintFont.text(14, weight: .medium, relativeTo: .subheadline))
            .monospacedDigit()
            .foregroundStyle(FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: item.overlaps ? "square.on.square" : "circle.fill")
                .font(.system(size: min(item.overlaps ? overlapIconSize : dotIconSize, 22), weight: .semibold))
                .foregroundStyle(item.overlaps ? FlintBrand.emberText : FlintBrand.mist)
                .frame(width: min(iconColumnWidth, 26))
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 10) { name.fixedSize(); Spacer(minLength: 0); timing.fixedSize() }
                }
                VStack(alignment: .leading, spacing: 3) { name; timing }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.overlaps ? "Overlaps another schedule" : "")
    }
}
