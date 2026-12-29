import SwiftUI
import UniformTypeIdentifiers
import FlintCore

/// App-owned focus sessions: period total, labelled comparison chart with spoken values,
/// week strip with calm 7-day consistency, dated duration rows, and optional local-only CSV export.
/// Unavailable data stays distinct from zero.
struct FocusHistorySection: View {
    @ObservedObject var history: FocusHistoryModel
    var range: InsightsRange = .week
    var isAppLocked: Bool = false
    @AppStorage(FocusDailyTarget.storageKey) private var dailyTargetMinutes: Int = FocusDailyTarget.off.rawValue
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var isExportingCSV = false
    @State private var exportDocument: FocusHistoryCSVDocument?
    @State private var exportFilename = FlintHistoryCSVExporter.defaultFilename()
    @State private var isPreparingExport = false
    @State private var exportRequestID: Int = 0
    @State private var exportFeedback: String?
    @State private var exportIsError = false
    @State private var exportDegradedNotice = false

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
            ShieldSteppedInCard(summary: history.shieldCounterSummary, range: range)
            if hasValues {
                datedRowsSection
            }
            exportFooterSection
        }
        .fileExporter(
            isPresented: $isExportingCSV,
            document: exportDocument,
            contentType: .commaSeparatedText,
            defaultFilename: exportFilename
        ) { result in
            handleExportCompletion(result)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                dismissExportAndClearDocument()
            }
        }
        .onChange(of: isAppLocked) { locked in
            if locked {
                dismissExportAndClearDocument()
            }
        }
        .onChange(of: isExportingCSV) { presented in
            if !presented {
                exportDocument = nil
            }
        }
        .onChange(of: history.refreshRevision) { _ in
            exportFeedback = nil
            exportIsError = false
            exportDegradedNotice = false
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

    static func dailyTargetAccessibilitySummary(for target: FocusDailyTarget) -> String? {
        guard target != .off else { return nil }
        return "Daily target: \(target.spokenTitle)."
    }

    static func dailyTargetMenuItemTitle(for option: FocusDailyTarget) -> String {
        option.spokenTitle
    }

    static func dailyTargetTriggerTitle(for target: FocusDailyTarget) -> String {
        "Daily target: \(target.pickerTitle)"
    }

    static func activeFocusDaysAccessibilityLabel(_ consistency: FlintFocusConsistency) -> String {
        let base: String
        if consistency.isPartialWindow, let first = consistency.firstObservedDay {
            let spokenDate = first.formatted(date: .abbreviated, time: .omitted)
            let dayWord = consistency.observedDays == 1 ? "day" : "days"
            base = "Active focus days in the last 7 days: \(consistency.activeDays) of \(consistency.observedDays) tracked \(dayWord), since \(spokenDate)."
        } else {
            base = "Active focus days in the last 7 days: \(consistency.activeDays) of \(consistency.windowDays)."
        }
        if let unconfirmed = FocusHistoryText.unconfirmed(count: consistency.unconfirmedCount) {
            return "\(base) \(unconfirmed)"
        }
        return base
    }

    static func isExportCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError { return true }
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return true }
        return false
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

    private var dailyTarget: FocusDailyTarget {
        FocusDailyTarget(storedMinutes: dailyTargetMinutes)
    }

    private var weekSection: some View {
        let week = Array(allDays.suffix(7))
        let target = dailyTarget
        let peak = FocusWeekChartGeometry.effectivePeak(
            daySeconds: week.map(\.focusedSeconds),
            targetSeconds: target.targetSeconds
        )
        let plotHeight = FocusWeekChartGeometry.barPlotHeight
        let verticalPadding = FocusWeekChartGeometry.barPlotVerticalPadding

        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 10) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Focus this week")
                            .flintSection()
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text("daily total")
                            .font(FlintFont.text(12))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                        dailyTargetPicker(target: target, fullWidth: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Focus this week")
                                    .flintSection()
                                    .fixedSize()
                                    .accessibilityAddTraits(.isHeader)
                                Text("daily total")
                                    .font(FlintFont.text(12))
                                    .foregroundStyle(FlintBrand.mist)
                                    .fixedSize()
                            }
                            Spacer(minLength: 8)
                            dailyTargetPicker(target: target, fullWidth: false)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Focus this week")
                                .flintSection()
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Text("daily total")
                                .font(FlintFont.text(12))
                                .foregroundStyle(FlintBrand.mist)
                                .fixedSize(horizontal: false, vertical: true)
                            dailyTargetPicker(target: target, fullWidth: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if hasValues, let summary = history.summary {
                    let consistency = FlintFocusConsistency(summary: summary)
                    if consistency.isAvailable, consistency.observedDays > 0 {
                        activeFocusDaysRow(consistency)
                    }
                }
                if let compactLabel = target.compactLabel,
                   let targetSummary = Self.dailyTargetAccessibilitySummary(for: target) {
                    Text("Target \(compactLabel)")
                        .font(FlintFont.text(11, weight: .semibold, relativeTo: .caption2))
                        .foregroundStyle(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(
                            maxWidth: .infinity,
                            alignment: typeSize.isAccessibilitySize ? .leading : .trailing
                        )
                        .accessibilityIdentifier("history.dailyTarget.label")
                        .accessibilityLabel(targetSummary)
                }
                HStack(alignment: .top, spacing: 8) {
                    ForEach(week) { day in
                        let isToday = Calendar.current.isDateInToday(day.start)
                        let height = day.focusedSeconds.map { max(6, plotHeight * min(1, CGFloat($0 / peak))) }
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
                            .frame(height: plotHeight, alignment: .bottom)
                            .padding(.vertical, verticalPadding)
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
                .overlay(alignment: .top) {
                    if let targetSeconds = target.targetSeconds {
                        GeometryReader { proxy in
                            let y = FocusWeekChartGeometry.targetLineY(
                                targetSeconds: targetSeconds,
                                peak: peak,
                                plotHeight: plotHeight
                            )
                            Path { path in
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                            }
                            .stroke(
                                FlintBrand.emberText.opacity(0.65),
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                            )
                        }
                        .frame(height: plotHeight)
                        .padding(.top, verticalPadding)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private func dailyTargetPicker(target: FocusDailyTarget, fullWidth: Bool) -> some View {
        let tint = target == .off ? FlintBrand.mist : FlintBrand.emberText
        return Menu {
            ForEach(FocusDailyTarget.allCases) { option in
                Button {
                    dailyTargetMinutes = option.rawValue
                } label: {
                    let title = Self.dailyTargetMenuItemTitle(for: option)
                    if option == target {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(Self.dailyTargetTriggerTitle(for: target))
                    .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: !fullWidth, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .font(FlintFont.text(10, weight: .semibold, relativeTo: .caption2))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                if fullWidth {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, fullWidth ? 0 : 4)
            .padding(.vertical, 8)
            .frame(minHeight: 44, alignment: fullWidth ? .leading : .trailing)
            .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history.dailyTarget.picker")
        .accessibilityLabel("Daily focus target")
        .accessibilityValue(target.spokenTitle)
        .accessibilityHint("Optional reference line on the 7-day chart.")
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

    // MARK: Calm 7-day consistency

    private func activeFocusDaysRow(_ consistency: FlintFocusConsistency) -> some View {
        let valueText = FocusHistoryText.activeFocusDaysValue(consistency)
        let valueColor = consistency.activeDays > 0 ? FlintBrand.emberText : FlintBrand.mist
        let caption = FocusHistoryText.activeFocusDaysCaption(consistency)
        let unconfirmedText = FocusHistoryText.unconfirmed(count: consistency.unconfirmedCount)

        let labelView = Text(FocusHistoryText.activeFocusDaysTitle)
            .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
            .foregroundStyle(FlintBrand.mist)
        let amountView = Text(valueText)
            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
            .monospacedDigit()
            .foregroundStyle(valueColor)

        return VStack(alignment: .leading, spacing: 4) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    labelView.fixedSize(horizontal: false, vertical: true)
                    amountView.fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        labelView.fixedSize()
                        Spacer(minLength: 8)
                        amountView.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        labelView.fixedSize(horizontal: false, vertical: true)
                        amountView.fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let caption {
                Text(caption)
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.stone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let unconfirmedText {
                Text(unconfirmedText)
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.activeFocusDaysAccessibilityLabel(consistency))
        .accessibilityIdentifier("history.activeFocusDays")
    }

    // MARK: Local-only CSV export

    private var exportFooterSection: some View {
        let canExport = FocusHistoryText.canExport(history.summary) && !isPreparingExport && !isAppLocked
        let isUnavailable = history.summary?.availability == .unavailable
        let isDegraded = history.summary?.availability == .degraded || exportDegradedNotice

        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    startExport()
                } label: {
                    Label {
                        Text(FocusHistoryText.exportButtonTitle)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                .frame(minHeight: 44)
                .disabled(!canExport)
                .accessibilityIdentifier("history.exportCSV")
                .accessibilityLabel("Export focus history as CSV")
                .accessibilityHint(FocusHistoryText.exportAccessibilityHint(summary: history.summary))

                Text(FocusHistoryText.exportCaption)
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.stone)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isUnavailable, exportFeedback == nil {
                    Text(FocusHistoryText.exportUnavailableNote)
                        .font(FlintFont.text(12, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if isDegraded {
                    Text(FocusHistoryText.exportDegradedNote)
                        .font(FlintFont.text(12, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let exportFeedback {
                    Text(exportFeedback)
                        .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                        .foregroundStyle(exportIsError ? FlintBrand.danger : FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("history.exportFeedback")
                }
            }
        }
    }

    private func startExport() {
        guard !isPreparingExport, !isAppLocked else { return }
        exportRequestID &+= 1
        let requestID = exportRequestID
        exportFeedback = nil
        exportIsError = false
        exportDegradedNotice = false
        isPreparingExport = true
        history.exportCSV { result in
            guard requestID == exportRequestID, scenePhase == .active, !isAppLocked else {
                if requestID == exportRequestID {
                    dismissExportAndClearDocument()
                }
                return
            }
            isPreparingExport = false
            switch result {
            case .unavailable:
                exportDocument = nil
                isExportingCSV = false
                setExportFeedback(FocusHistoryText.exportUnavailableMessage, isError: true)
            case .empty:
                exportDocument = nil
                isExportingCSV = false
                setExportFeedback(FocusHistoryText.exportEmptyMessage, isError: false)
            case let .ready(csv, isDegraded):
                exportDegradedNotice = isDegraded
                exportFilename = history.exportDefaultFilename()
                exportDocument = FocusHistoryCSVDocument(csv: csv)
                isExportingCSV = true
            }
        }
    }

    private func handleExportCompletion(_ result: Result<URL, Error>) {
        exportDocument = nil
        isExportingCSV = false
        switch result {
        case .success:
            setExportFeedback(FocusHistoryText.exportSuccessMessage, isError: false)
        case let .failure(error):
            if Self.isExportCancellation(error) {
                exportFeedback = nil
                exportIsError = false
            } else {
                setExportFeedback(FocusHistoryText.exportFailureMessage, isError: true)
            }
        }
    }

    private func dismissExportAndClearDocument() {
        exportRequestID &+= 1
        isPreparingExport = false
        isExportingCSV = false
        exportDocument = nil
    }

    private func setExportFeedback(_ message: String, isError: Bool) {
        exportFeedback = message
        exportIsError = isError
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

/// Calm local aggregate shield-shown counter card (`foqos#574`).
/// Always rendered in Insights (even when manual focus session history is empty) so Schedule
/// and Limit users see honest feedback. Uses `FlintBrand.emberText` (never raw `FlintBrand.ember`)
/// and degrades honestly to `"—"` when local storage is unavailable or corrupt.
struct ShieldSteppedInCard: View {
    let summary: FlintShieldCounterSummary
    let range: InsightsRange
    @Environment(\.dynamicTypeSize) private var typeSize

    static let title = "Times Flint stepped in"
    static let valueFootnote = "Counts shield screens shown on this iPhone. No app names are recorded."
    static let unavailableFootnote = "Shield counts couldn’t be loaded right now. This doesn’t mean Flint didn’t step in."

    private var periodSubtitle: String {
        range == .week ? "Last 7 days" : "Today"
    }

    private var displayValue: String {
        guard summary.availability == .value else { return "—" }
        let count = range == .week ? summary.last7DaysCount : summary.todayCount
        return "\(max(0, count))"
    }

    static func accessibilityLabel(summary: FlintShieldCounterSummary, range: InsightsRange) -> String {
        guard summary.availability == .value else {
            return "\(title), unavailable. \(unavailableFootnote)"
        }
        let count = max(0, range == .week ? summary.last7DaysCount : summary.todayCount)
        let period = range == .week ? "last 7 days" : "today"
        let unit = count == 1 ? "time" : "times"
        return "\(title), \(period): \(count) \(unit). \(valueFootnote)"
    }

    var body: some View {
        let titleLabel = Label {
            Text(Self.title)
                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "shield.lefthalf.filled")
                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.emberText)
        }

        let subtitleText = Text(periodSubtitle)
            .font(FlintFont.text(12, relativeTo: .caption))
            .foregroundStyle(FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)

        let metricText = Text(displayValue)
            .font(FlintFont.display(28, relativeTo: .title2))
            .monospacedDigit()
            .foregroundStyle(summary.availability == .value ? FlintBrand.bone : FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)

        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 10) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        titleLabel
                        subtitleText
                        metricText
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                titleLabel.fixedSize()
                                subtitleText.fixedSize()
                            }
                            Spacer(minLength: 8)
                            metricText.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            titleLabel
                            subtitleText
                            metricText
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if summary.availability == .value {
                    Text(Self.valueFootnote)
                        .font(FlintFont.text(12))
                        .foregroundStyle(FlintBrand.stone)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(Self.unavailableFootnote)
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(summary: summary, range: range))
        .accessibilityIdentifier("history.shieldCounter")
    }
}
