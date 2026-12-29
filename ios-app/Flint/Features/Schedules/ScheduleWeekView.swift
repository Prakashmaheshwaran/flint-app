import SwiftUI
import FlintCore

struct ScheduleWeekView: View {
    @ObservedObject var vm: SchedulesViewModel
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var overlapsOnly = false
    @State private var dailyLimits: [FlintLimitRule]?
    @State private var openLimits: [FlintOpenLimitRule]?
    @State private var currentTimeZone: TimeZone = .current
    @State private var dismissedTimeZoneID: String? = FlintTravelTimeZoneDismissal.dismissedZoneID()
    @State private var editDelayState: FlintEditDelayReadState = .absent
    @State private var showTravelTimeZoneSheet = false
    @Environment(\.scenePhase) private var scenePhase

    private var dailyLimitCount: Int? {
        dailyLimits?.filter(\.enabled).count
    }

    private var travelTimeZoneSummary: FlintTravelTimeZoneSummary {
        FlintTravelTimeZoneSummary.evaluate(
            schedules: vm.readFailed ? nil : vm.rules,
            limits: dailyLimits,
            openLimits: openLimits,
            at: vm.timeline.now,
            currentTimeZone: currentTimeZone
        )
    }

    private func refreshLimits() {
        dailyLimits = FlintLimitsController().limitsIfAvailable()
        openLimits = FlintOpenLimitsController().rulesIfAvailable()
        currentTimeZone = .current
        dismissedTimeZoneID = FlintTravelTimeZoneDismissal.dismissedZoneID()
        editDelayState = FlintEditDelayStore().readState()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if vm.readFailed {
                        RuleReadFailureCard(list: .schedules, retry: refresh)
                    } else {
                        let week = ScheduleWeek(
                            rules: vm.rules,
                            timeline: vm.timeline,
                            locale: locale,
                            isOccurrenceSkipped: { rule, window in
                                vm.timeline[rule]?.skipped == window
                            }
                        )
                        ScheduleWeekHeading(week: week)
                        if case let .mismatch(mismatch) = travelTimeZoneSummary,
                           travelTimeZoneSummary.shouldShowBanner(dismissedZoneID: dismissedTimeZoneID) {
                            TravelTimeZoneBanner(
                                mismatch: mismatch,
                                onReview: { showTravelTimeZoneSheet = true },
                                onDismiss: {
                                    FlintTravelTimeZoneDismissal.dismiss(for: mismatch.currentTimeZoneID)
                                    dismissedTimeZoneID = mismatch.currentTimeZoneID
                                }
                            )
                        }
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
        .sheet(isPresented: $showTravelTimeZoneSheet) {
            switch travelTimeZoneSummary {
            case let .mismatch(mismatch):
                TravelTimeZoneSheet(
                    mismatch: mismatch,
                    editDelayState: editDelayState,
                    onRebase: { ids, target, confirmImmediateHardcore in
                        let outcome = vm.rebaseIdleTimeZone(
                            ruleIDs: ids,
                            to: target,
                            confirmImmediateHardcore: confirmImmediateHardcore
                        )
                        refresh()
                        refreshLimits()
                        return outcome
                    }
                )
            case .aligned:
                TravelTimeZoneAlignedSheet()
            case .unavailable:
                TravelTimeZoneUnavailableSheet()
            }
        }
        .onAppear {
            refresh()
            refreshLimits()
        }
        .onChange(of: scenePhase) { if $0 == .active { refreshLimits() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            refresh()
            refreshLimits()
        }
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

struct ScheduleDayAxisLabels: Equatable {
    let start: String
    let midday: String
    let end: String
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

    static func uses24HourClock(for locale: Locale) -> Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "HH"
        var inQuote = false
        for character in format {
            if character == "'" {
                inQuote.toggle()
            } else if !inQuote && (character == "a" || character == "h" || character == "K") {
                return false
            }
        }
        return true
    }

    static func axisLabels(for locale: Locale) -> ScheduleDayAxisLabels {
        if uses24HourClock(for: locale) {
            return ScheduleDayAxisLabels(start: "00:00", midday: "12:00", end: "24:00")
        }
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
        calendar.timeZone = utc
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = utc
        formatter.setLocalizedDateFormatFromTemplate("j")

        let midnightDate = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 0, minute: 0))
            ?? Date(timeIntervalSince1970: 0)
        let noonDate = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12, minute: 0))
            ?? Date(timeIntervalSince1970: 12 * 3_600)
        let normalize: (String) -> String = {
            $0.replacingOccurrences(of: "\u{202F}", with: " ")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let midnight = normalize(formatter.string(from: midnightDate))
        let noon = normalize(formatter.string(from: noonDate))
        return ScheduleDayAxisLabels(start: midnight, midday: noon, end: midnight)
    }
}

struct ScheduleDayCard: View {
    let day: ScheduleWeek.Day
    var now: Date? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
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
                    if day.hasHandover {
                        Label("Back-to-back · \(day.handoverTimes.joined(separator: ", "))",
                              systemImage: "arrow.right")
                            .font(FlintFont.text(14, weight: .medium, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Back-to-back schedule handover at \(day.handoverTimes.joined(separator: ", ")), no gap.")
                            .accessibilityIdentifier("scheduleWeek.day.handover")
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
        let axisLabels = ScheduleDayBarMetrics.axisLabels(for: locale)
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
                    ForEach(day.handovers) { handover in
                        if handover.at > day.window.start && handover.at < day.window.end {
                            let fraction = handover.at.timeIntervalSince(day.window.start) / day.window.duration
                            let seamX = min(max(0, proxy.size.width * fraction - 0.75), max(0, proxy.size.width - 1.5))
                            Rectangle()
                                .fill(FlintBrand.card)
                                .frame(width: 1.5, height: 7)
                                .offset(x: seamX)
                        }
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
                Text(axisLabels.start)
                Spacer()
                Text(axisLabels.end)
            }
            .overlay {
                if day.ticks.count == 3 {
                    GeometryReader { proxy in
                        Text(axisLabels.midday)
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

    static func entryAccessibilityValue(for item: ScheduleWeek.Entry) -> String {
        if item.isSkipped { return "" }
        if item.overlaps { return "Overlaps another schedule" }
        if let at = item.handsOffAt { return "Hands off to next schedule at \(at), no gap" }
        return ""
    }

    static func skippedEntryAccessibilityLabel(for item: ScheduleWeek.Entry) -> String {
        "\(item.name), \(item.time), skipped for this day"
    }

    private func entry(_ item: ScheduleWeek.Entry) -> some View {
        let name = Text(item.name)
            .font(FlintFont.text(16, weight: .semibold, relativeTo: .body))
            .foregroundStyle(item.isSkipped ? FlintBrand.mist : FlintBrand.bone)
            .fixedSize(horizontal: false, vertical: true)
        let timing = Text(item.once ? "\(item.time) · once" : item.time)
            .font(FlintFont.text(14, weight: .medium, relativeTo: .subheadline))
            .monospacedDigit()
            .foregroundStyle(item.isSkipped ? FlintBrand.stone : FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)
        let skippedTag = Text("Skipped")
            .font(FlintFont.text(12, weight: .semibold, relativeTo: .caption))
            .foregroundStyle(FlintBrand.mist)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule(style: .continuous).fill(FlintBrand.bone(0.06)))
            .overlay(Capsule(style: .continuous).strokeBorder(FlintBrand.border))
            .fixedSize(horizontal: false, vertical: true)
        let iconName = item.isSkipped ? "circle.dashed" : (item.overlaps ? "square.on.square" : "circle.fill")
        let iconColor = item.isSkipped ? FlintBrand.stone : (item.overlaps ? FlintBrand.emberText : FlintBrand.mist)
        let iconSize = item.isSkipped || item.overlaps ? overlapIconSize : dotIconSize

        let row = HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: iconName)
                .font(.system(size: min(iconSize, 22), weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: min(iconColumnWidth, 26))
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 10) {
                        name.fixedSize()
                        if item.isSkipped { skippedTag.fixedSize() }
                        Spacer(minLength: 0)
                        timing.fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    name
                    timing
                    if item.isSkipped { skippedTag }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        return Group {
            if item.isSkipped {
                row
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.skippedEntryAccessibilityLabel(for: item))
                    .accessibilityIdentifier("scheduleWeek.entry.skipped")
            } else {
                row
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(Self.entryAccessibilityValue(for: item))
            }
        }
    }
}
