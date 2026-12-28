import SwiftUI
import FlintCore

/// App-owned focus sessions: period total, labelled comparison chart with spoken values,
/// week strip, and dated duration rows. Unavailable data stays distinct from zero.
struct FocusHistorySection: View {
    @ObservedObject var history: FocusHistoryModel
    var range: InsightsRange = .week
    @Environment(\.dynamicTypeSize) private var typeSize

    private var allDays: [FlintHistoryDay] { history.summary?.days ?? [] }
    private var days: [FlintHistoryDay] {
        range == .week ? allDays : Array(allDays.suffix(1))
    }

    private var hasValues: Bool {
        history.summary.map { $0.availability == .value || $0.availability == .degraded } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                VStack(alignment: .leading, spacing: 16) {
                    if hasValues {
                        periodHeader
                    }
                    comparison
                    if hasValues {
                        FlintHairline()
                        bars
                        Text("Measured on this phone. Nothing is uploaded.")
                            .font(FlintFont.text(12))
                            .foregroundStyle(FlintBrand.stone)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let summary = history.summary, summary.availability == .degraded {
                        Text(FocusHistoryText.degraded)
                            .flintSecondary(13)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if history.isPreview { Text("DEBUG · Seeded preview events").flintSecondary(12) }
                }
            }
            .accessibilityIdentifier("history.section")

            if !allDays.isEmpty {
                weekSection
            }
            if hasValues {
                datedRowsSection
            }
        }
    }

    // MARK: Accessibility helpers

    static func periodHeaderAccessibilityLabel(range: InsightsRange, total: TimeInterval?) -> String {
        "\(range == .week ? "7-day focused total" : "Focused today"), \(FocusHistoryText.spokenDuration(total))"
    }

    static func spokenComparisonSentence(today: TimeInterval?, difference: TimeInterval?) -> String {
        var line = "You focused \(FocusHistoryText.spokenDuration(today)) today"
        if let diff = difference {
            line += ", \(FocusHistoryText.spokenDuration(abs(diff))) \(diff >= 0 ? "more" : "less") than your 7-day average"
        }
        return line + "."
    }

    static func barAccessibilityLabel(label: String, value: TimeInterval?) -> String {
        "\(label), \(FocusHistoryText.spokenDuration(value))"
    }

    static func dayAccessibilityLabel(dateText: String, seconds: TimeInterval?) -> String {
        guard let seconds else { return "\(dateText), no data" }
        return "\(dateText), \(FocusHistoryText.spokenDuration(seconds))"
    }

    // MARK: Total & sentence

    private var periodHeader: some View {
        let total = FocusHistoryText.total(days)
        return VStack(alignment: .leading, spacing: 2) {
            Text(range == .week ? "7-day focused total" : "Focused today")
                .flintEyebrow(FlintBrand.mist)
            Text(FocusHistoryText.duration(total))
                .flintNumber(36)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.periodHeaderAccessibilityLabel(range: range, total: total))
    }

    @ViewBuilder private var comparison: some View {
        if let summary = history.summary {
            if summary.availability == .unavailable {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Focus history unavailable")
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Flint couldn’t read past sessions right now. This doesn’t mean you had zero focus time.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if summary.availability == .empty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No focus sessions yet")
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Start a focus session from Today and your recorded time will show up here.")
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(sentence)
                    .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(spokenSentence)
            }
        } else {
            Text("Loading focus history…")
                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.mist)
        }
    }

    private var sentence: AttributedString {
        var text = AttributedString("You focused ")
        var amount = AttributedString(todayText)
        amount.foregroundColor = FlintBrand.emberText
        text += amount
        if let diff = difference {
            text += AttributedString(" today, \(FocusHistoryText.duration(abs(diff))) ")
            text += AttributedString(diff >= 0 ? "more" : "less")
            text += AttributedString(" than your 7-day average.")
        } else {
            text += AttributedString(" today.")
        }
        return text
    }

    private var spokenSentence: String {
        Self.spokenComparisonSentence(today: days.last?.focusedSeconds, difference: difference)
    }

    private var todayText: String {
        FocusHistoryText.duration(days.last?.focusedSeconds)
    }

    private var average: TimeInterval? {
        let prior = allDays.dropLast().compactMap(\.focusedSeconds)
        guard !prior.isEmpty else { return nil }
        return prior.reduce(0, +) / Double(prior.count)
    }

    private var difference: TimeInterval? {
        guard let average, let today = days.last?.focusedSeconds else { return nil }
        return today - average
    }

    // MARK: Bars

    private var bars: some View {
        let today = days.last?.focusedSeconds
        let averageValue = average
        let peak = max(today ?? 0, averageValue ?? 0, 60)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 14) {
                    accessibleBarRow(value: today, peak: peak, label: "Focused today", ember: true)
                    if let averageValue {
                        accessibleBarRow(value: averageValue, peak: peak, label: "7-day average", ember: false)
                    }
                    if range == .today, averageValue == nil {
                        Text("Focus a few days to see your average.")
                            .flintSecondary(13)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                HStack(alignment: .bottom, spacing: 16) {
                    barColumn(value: today, peak: peak, label: "Focused today", ember: true)
                    if let averageValue {
                        barColumn(value: averageValue, peak: peak, label: "7-day average", ember: false)
                    }
                    if range == .today, averageValue == nil {
                        Text("Focus a few days to see your average.")
                            .flintSecondary(13)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }

    private func accessibleBarRow(value: TimeInterval?, peak: TimeInterval, label: String, ember: Bool) -> some View {
        let fraction = max(0.04, min(1, (value ?? 0) / peak))
        return VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(FlintFont.text(12, relativeTo: .caption))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
            Text(FocusHistoryText.duration(value))
                .font(FlintFont.display(22, relativeTo: .title2))
                .monospacedDigit()
                .foregroundStyle(ember ? FlintBrand.bone : FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(ember
                        ? LinearGradient(stops: [
                            .init(color: FlintBrand.emberTop, location: 0),
                            .init(color: FlintBrand.ember, location: 0.65),
                            .init(color: FlintBrand.ember.opacity(0.45), location: 1),
                        ], startPoint: .leading, endPoint: .trailing)
                        : LinearGradient(stops: [
                            .init(color: FlintBrand.controlBorder.opacity(0.65), location: 0),
                            .init(color: FlintBrand.controlBorder.opacity(0.30), location: 1),
                        ], startPoint: .leading, endPoint: .trailing))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(ember ? FlintBrand.emberText.opacity(0.5) : FlintBrand.border)
                    )
                    .frame(width: max(14, proxy.size.width * fraction), height: 14)
            }
            .frame(height: 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.barAccessibilityLabel(label: label, value: value))
    }

    private func barColumn(value: TimeInterval?, peak: TimeInterval, label: String, ember: Bool) -> some View {
        let fraction = max(0.04, min(1, (value ?? 0) / peak))
        return VStack(spacing: 10) {
            VStack {
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ember
                        ? LinearGradient(stops: [
                            .init(color: FlintBrand.emberTop, location: 0),
                            .init(color: FlintBrand.ember, location: 0.65),
                            .init(color: FlintBrand.ember.opacity(0.45), location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                        : LinearGradient(stops: [
                            .init(color: FlintBrand.controlBorder.opacity(0.65), location: 0),
                            .init(color: FlintBrand.controlBorder.opacity(0.30), location: 1),
                        ], startPoint: .top, endPoint: .bottom))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(ember ? FlintBrand.emberText.opacity(0.5) : FlintBrand.border)
                    )
                    .frame(width: 60, height: max(10, 112 * fraction))
            }
            .frame(height: 124, alignment: .bottom)
            VStack(spacing: 2) {
                Text(FocusHistoryText.duration(value))
                    .font(FlintFont.display(22, relativeTo: .title2))
                    .monospacedDigit()
                    .foregroundStyle(ember ? FlintBrand.bone : FlintBrand.mist)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(label)
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.mist)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.barAccessibilityLabel(label: label, value: value))
    }

    // MARK: Week chart

    private var weekSection: some View {
        let week = Array(allDays.suffix(7))
        let peak = max(1, week.compactMap(\.focusedSeconds).max() ?? 1)
        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Focus this week").flintSection().fixedSize().accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 8)
                            Text("daily total").font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist).fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Focus this week")
                            .flintSection()
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text("daily total")
                            .font(FlintFont.text(12))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(week) { day in
                        let isToday = Calendar.current.isDateInToday(day.start)
                        let height = day.focusedSeconds.map { max(6, 48 * min(1, ($0 / peak))) }
                        VStack(spacing: 6) {
                            VStack {
                                Spacer(minLength: 0)
                                if let height {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isToday ? FlintBrand.ember : FlintBrand.controlBorder.opacity(0.6))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .strokeBorder(isToday ? FlintBrand.emberText.opacity(0.55) : .clear)
                                        )
                                        .frame(height: height)
                                } else {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .strokeBorder(FlintBrand.controlBorder, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                        .frame(height: 5)
                                }
                            }
                            .frame(height: 48, alignment: .bottom)
                            Text(day.start.formatted(.dateTime.weekday(.narrow)))
                                .font(FlintFont.text(11, weight: isToday ? .bold : .medium, relativeTo: .caption2))
                                .foregroundStyle(isToday ? FlintBrand.bone : FlintBrand.stone)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(dayAccessibilityLabel(day))
                    }
                }
            }
        }
    }

    // MARK: Dated duration rows

    @ViewBuilder
    private var datedRowsSection: some View {
        let rows = Array(days.reversed())
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Daily breakdown")
                    .flintSection()
                    .padding(.horizontal, 4)
                    .accessibilityAddTraits(.isHeader)

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, day in
                        let isToday = Calendar.current.isDateInToday(day.start)
                        let dateTitle = isToday ? "Today" : day.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        let durationText = FocusHistoryText.duration(day.focusedSeconds)
                        let titleText = Text(dateTitle)
                            .font(FlintFont.text(15, weight: isToday ? .semibold : .regular, relativeTo: .body))
                            .foregroundStyle(FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
                        let valueText = Text(durationText)
                            .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                            .monospacedDigit()
                            .foregroundStyle(day.focusedSeconds == nil ? FlintBrand.stone : (isToday ? FlintBrand.emberText : FlintBrand.mist))
                            .fixedSize(horizontal: false, vertical: true)
                        Group {
                            if typeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 4) {
                                    titleText
                                    valueText
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                HStack(spacing: 12) {
                                    titleText
                                    Spacer(minLength: 8)
                                    valueText
                                }
                            }
                        }
                        .padding(.vertical, 12)
                        .frame(minHeight: 48)
                        .overlay(alignment: .bottom) {
                            if index < rows.count - 1 { FlintHairline() }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Self.dayAccessibilityLabel(dateText: dateTitle, seconds: day.focusedSeconds))
                    }
                }
                .padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
            }
        }
    }

    private func dayAccessibilityLabel(_ day: FlintHistoryDay) -> String {
        let date = day.start.formatted(date: .abbreviated, time: .omitted)
        return Self.dayAccessibilityLabel(dateText: date, seconds: day.focusedSeconds)
    }
}
