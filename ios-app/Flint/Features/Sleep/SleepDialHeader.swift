import SwiftUI
import FlintCore

/// The top of the Sleep screen (M11): a 24-hour dial with the night drawn from bedtime (moon)
/// to wake (ember), the hours of quiet inside it, and the two times as tappable cards.
struct SleepDialHeader: View {
    @ObservedObject var vm: SleepModeViewModel
    @State private var editing: Field?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    private enum Field: Identifiable { case bedtime, wake; var id: Self { self } }

    var body: some View {
        VStack(spacing: 20) {
            dial
            timeCardLayout {
                timeCard("Bedtime", vm.config.schedule.startHour, vm.config.schedule.startMinute) { editing = .bedtime }
                timeCard("Wake", vm.config.schedule.endHour, vm.config.schedule.endMinute) { editing = .wake }
            }
        }
        .sheet(item: $editing) { field in
            TimePickerSheet(
                title: field == .bedtime ? String(localized: "Bedtime") : String(localized: "Wake"),
                time: Binding(
                    get: { field == .bedtime ? vm.bedtime : vm.wake },
                    set: { if field == .bedtime { vm.bedtime = $0 } else { vm.wake = $0 } }
                )
            )
        }
    }

    private var timeCardLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    private var dial: some View {
        VStack(spacing: 16) {
            dialFace
            if SleepDialHeaderLayout.showsDurationBelowDial(for: dynamicTypeSize) { quietDuration }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep window")
        .accessibilityValue(Text(SleepPresentation.dialValue(vm.config.schedule)))
    }

    private var quietDuration: some View {
        VStack(spacing: 4) {
            Text(SleepPresentation.duration(vm.config.schedule))
                .font(FlintFont.display(36, relativeTo: .largeTitle))
                .monospacedDigit()
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
            Text("of quiet")
                .flintSecondary(12)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }

    private var dialFace: some View {
        let s = vm.config.schedule
        let startFrac = Double(s.startHour * 60 + s.startMinute) / 1440
        let endFrac = Double(s.endHour * 60 + s.endMinute) / 1440
        return ZStack {
            Circle().stroke(FlintBrand.bone(0.08), lineWidth: 18)
            NightArc(start: startFrac, end: endFrac)
                .stroke(SleepDialKnobStyle.nightArcColor, style: StrokeStyle(lineWidth: 18, lineCap: .round))
            knob(
                at: startFrac,
                fill: SleepDialKnobStyle.bedtimeFill(for: colorScheme),
                stroke: SleepDialKnobStyle.bedtimeStroke(for: colorScheme),
                strokeWidth: SleepDialKnobStyle.strokeWidth(for: colorScheme)
            ) {
                Image(systemName: "moon.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(SleepDialKnobStyle.nightArcColor)
                    .accessibilityHidden(true)
            }
            knob(
                at: endFrac,
                fill: SleepDialKnobStyle.wakeFill(for: colorScheme),
                stroke: SleepDialKnobStyle.wakeStroke(for: colorScheme),
                strokeWidth: SleepDialKnobStyle.strokeWidth(for: colorScheme)
            ) { EmptyView() }
            if !SleepDialHeaderLayout.showsDurationBelowDial(for: dynamicTypeSize) {
                ForEach([0, 6, 12, 18], id: \.self) { hour in
                    Text(hour, format: .number.precision(.integerLength(2)))
                        .font(FlintFont.text(11))
                        .foregroundStyle(FlintBrand.stone)
                        .offset(point(Double(hour) / 24, radius: 74))
                }
                quietDuration
            }
        }
        .frame(width: 240, height: 240)
        .padding(14) // Keep the end knobs inside the row's measured bounds.
        .accessibilityHidden(true)
    }

    private func knob<Icon: View>(
        at frac: Double,
        fill: Color,
        stroke: Color,
        strokeWidth: CGFloat,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        ZStack {
            Circle()
                .fill(fill)
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(stroke, lineWidth: strokeWidth))
            icon()
        }
        .offset(point(frac, radius: 104))
    }

    private func point(_ frac: Double, radius: CGFloat) -> CGSize {
        let angle = frac * 2 * .pi - .pi / 2
        return CGSize(width: cos(angle) * radius, height: sin(angle) * radius)
    }

    private func timeCard(_ label: LocalizedStringKey, _ hour: Int, _ minute: Int, action: @escaping () -> Void) -> some View {
        let time = SleepPresentation.clock(hour, minute)
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(FlintFont.text(12))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                Text(time)
                    .font(FlintFont.display(26, relativeTo: .title2))
                    .monospacedDigit()
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.bone(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(time))
        .accessibilityHint("Change the time")
    }
}

/// Layout breakpoint for moving the quiet-duration label below the 24-hour Sleep dial
/// before enlarged type collides with the `00`/`06`/`12`/`18` hour numerals.
enum SleepDialHeaderLayout {
    static func showsDurationBelowDial(for typeSize: DynamicTypeSize) -> Bool {
        typeSize >= .xxLarge
    }
}

/// Adaptive Sleep dial knob styling so bedtime moon and wake marker keep contrast in Light and Dark modes.
enum SleepDialKnobStyle {
    // E11-Sleep.dc.html's night arc and moon glyph; retained per design review.
    static let nightArcColor = Color(hex: 0x3A3F5C)

    static func bedtimeFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? FlintBrand.bone : Color.white
    }

    static func bedtimeStroke(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .clear : nightArcColor
    }

    static func wakeFill(for colorScheme: ColorScheme) -> Color {
        FlintBrand.ember
    }

    static func wakeStroke(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .clear : FlintBrand.emberText.opacity(0.55)
    }

    static func strokeWidth(for colorScheme: ColorScheme) -> CGFloat {
        colorScheme == .dark ? 0 : 1
    }
}

/// Locale-aware presentation only; schedule/tier behavior remains in SleepModeController.
enum SleepPresentation {
    private static func calendar(_ locale: Locale) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    static func weekdayName(_ weekday: Int, locale: Locale = .current) -> String {
        guard (1...7).contains(weekday) else { return String(localized: "Unknown day", locale: locale) }
        return calendar(locale).standaloneWeekdaySymbols[weekday - 1]
    }

    static func weekdaySymbol(_ weekday: Int, locale: Locale = .current) -> String {
        guard (1...7).contains(weekday) else { return "?" }
        return calendar(locale).veryShortStandaloneWeekdaySymbols[weekday - 1]
    }

    static func daysSummary(_ schedule: FlintSchedule, locale: Locale = .current) -> String {
        if schedule.daysOfWeek.isEmpty || schedule.daysOfWeek == Set(1...7) {
            return String(localized: "Every night", locale: locale)
        }
        let formatter = ListFormatter()
        formatter.locale = locale
        let names = schedule.daysOfWeek.sorted().map { weekdayName($0, locale: locale) }
        let days = formatter.string(from: names) ?? names.joined(separator: ", ")
        return String(localized: "\(days) nights", locale: locale)
    }

    static func clock(_ hour: Int, _ minute: Int, locale: Locale = .current) -> String {
        guard (0...23).contains(hour), (0...59).contains(minute) else {
            return String(localized: "Invalid time", locale: locale)
        }
        let calendar = calendar(locale)
        let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute))!
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func timeSummary(_ schedule: FlintSchedule, locale: Locale = .current) -> String {
        let start = clock(schedule.startHour, schedule.startMinute, locale: locale)
        let end = clock(schedule.endHour, schedule.endMinute, locale: locale)
        return schedule.startMinuteOfDay >= schedule.endMinuteOfDay
            ? String(localized: "\(start) → \(end) next morning", locale: locale)
            : String(localized: "\(start) → \(end)", locale: locale)
    }

    static func spokenTimeZoneName(_ timeZoneID: String, locale: Locale = .current) -> String {
        FlintTimeZoneFormatting.spokenName(timeZoneID, locale: locale)
    }

    static func spokenTimeSummary(
        _ schedule: FlintSchedule,
        timeZoneID: String,
        locale: Locale = .current
    ) -> String {
        let start = clock(schedule.startHour, schedule.startMinute, locale: locale)
        let end = clock(schedule.endHour, schedule.endMinute, locale: locale)
        let window = schedule.startMinuteOfDay >= schedule.endMinuteOfDay
            ? String(localized: "\(start) to \(end) next morning", locale: locale)
            : String(localized: "\(start) to \(end)", locale: locale)
        let zone = spokenTimeZoneName(timeZoneID, locale: locale)
        guard !zone.isEmpty else { return window }
        return String(localized: "\(window), \(zone)", locale: locale)
    }

    static func duration(_ schedule: FlintSchedule, locale: Locale = .current,
                         style: DateComponentsFormatter.UnitsStyle = .abbreviated) -> String {
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar(locale)
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = style
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: TimeInterval(schedule.windowMinutes * 60))
            ?? String(localized: "\(schedule.windowMinutes) minutes", locale: locale)
    }

    static func dialValue(_ schedule: FlintSchedule, locale: Locale = .current) -> String {
        let bedtime = clock(schedule.startHour, schedule.startMinute, locale: locale)
        let wake = clock(schedule.endHour, schedule.endMinute, locale: locale)
        let duration = duration(schedule, locale: locale, style: .full)
        return String(localized: "Bedtime \(bedtime). Wake \(wake). \(duration) of quiet.", locale: locale)
    }

    /// The assist level with the night rule's SAVED tier (ADR-012 PC-82: the tier is saved
    /// independently of the level). An unknown tier is left out rather than guessed.
    static func assistSummary(_ level: FlintSleepAssistLevel, tier: BreakLevel?) -> String {
        formatAssistSummary(level, tier: tier, separator: " · ")
    }

    static func spokenAssistSummary(_ level: FlintSleepAssistLevel, tier: BreakLevel?) -> String {
        formatAssistSummary(level, tier: tier, separator: ", ")
    }

    static func spokenSavedRuleTitle(name: String, tier: BreakLevel) -> String {
        "\(name), \(tierName(tier))"
    }

    static func spokenAllowedGroupPickerLabel(name: String, appCount: Int) -> String {
        "\(name), \(appCount) \(appCount == 1 ? "app" : "apps")"
    }

    private static func formatAssistSummary(
        _ level: FlintSleepAssistLevel,
        tier: BreakLevel?,
        separator: String
    ) -> String {
        let name: String
        switch level {
        case .off: return String(localized: "Sleep Assist off")
        case .windDown: name = String(localized: "Wind Down")
        case .fullAssist: name = String(localized: "Full Assist")
        }
        guard let tier else { return name }
        return "\(name)\(separator)\(tierName(tier))"
    }

    static func tierName(_ tier: BreakLevel) -> String {
        switch tier {
        case .easy: return String(localized: "Easy")
        case .harder: return String(localized: "Harder")
        case .hardcore: return String(localized: "Hardcore")
        }
    }
}

/// Clockwise arc on a 24-hour dial from `start` to `end` (fractions of a day, 0 at the top).
private struct NightArc: Shape {
    let start: Double
    let end: Double
    func path(in rect: CGRect) -> Path {
        let span = (end - start + 1).truncatingRemainder(dividingBy: 1)
        var p = Path()
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                 startAngle: .radians(start * 2 * .pi - .pi / 2),
                 endAngle: .radians((start + span) * 2 * .pi - .pi / 2), clockwise: false)
        return p
    }
}
