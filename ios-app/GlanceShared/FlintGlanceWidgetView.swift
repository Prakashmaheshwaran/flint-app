import SwiftUI
import WidgetKit
import FlintCore

struct FlintGlanceEntry: TimelineEntry {
    let date: Date
    let input: FlintGlanceInput
    var presentation: FlintGlancePresentation { .init(input, at: date) }
}

struct FlintGlanceWidgetView: View {
    static let redactedAccessibilityLabel = "Flint. Open Flint to check."

    let entry: FlintGlanceEntry
    var familyOverride: WidgetFamily? = nil
    @Environment(\.widgetFamily) private var systemFamily
    @Environment(\.redactionReasons) private var redactionReasons
    private var family: WidgetFamily { familyOverride ?? systemFamily }
    private var model: FlintGlancePresentation { entry.presentation }
    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    enum HomeAccessibilityBehavior: Equatable {
        case ignoreChildren(label: String)
    }

    static func isTitlePrivacySensitive(_ status: FlintGlancePresentation.Status) -> Bool {
        switch status {
        case .pass, .suspended, .degraded, .enforcing, .armed:
            return true
        case .idle, .saved, .unavailable, .stale, .expired:
            return false
        }
    }

    static func isTitlePrivacySensitive(for model: FlintGlancePresentation) -> Bool {
        isTitlePrivacySensitive(model.status) || (model.status == .idle && model.phaseSummary != nil)
    }

    static func visualEndText(
        for model: FlintGlancePresentation,
        now: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String? {
        visualEndText(
            plannedEnd: model.plannedEnd,
            checkedAt: model.checkedAt,
            now: now,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
    }

    static func visualEndText(
        plannedEnd: Date?,
        checkedAt: Date?,
        now: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String? {
        guard let end = plannedEnd else { return nil }
        let resolvedCalendar = resolvedCalendar(calendar: calendar, timeZone: timeZone)
        let formatted = FlintEndTimeFormatting.display(
            end,
            relativeTo: checkedAt ?? now,
            calendar: resolvedCalendar,
            timeZone: resolvedCalendar.timeZone,
            locale: locale
        )
        return "Ends \(formatted)"
    }

    static func placesEndTextBelowHeader(for family: WidgetFamily) -> Bool {
        family == .systemSmall
    }

    static func mediumHistoryDisplayValue(for model: FlintGlancePresentation) -> String {
        let redundantSuffix = " · in progress at update"
        if model.historyNote == "In progress · as of update",
           model.historyValue.hasSuffix(redundantSuffix) {
            let trimmed = String(model.historyValue.dropLast(redundantSuffix.count))
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return model.historyValue
    }

    static func homeAccessibility(
        for model: FlintGlancePresentation,
        privacyRedacted: Bool
    ) -> HomeAccessibilityBehavior {
        .ignoreChildren(label: homeAccessibilityLabel(for: model, privacyRedacted: privacyRedacted))
    }

    static func homeAccessibilityLabel(
        for model: FlintGlancePresentation,
        privacyRedacted: Bool,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        if privacyRedacted {
            return redactedAccessibilityLabel
        }
        let resolvedCalendar = resolvedCalendar(calendar: calendar, timeZone: timeZone)
        let resolvedZone = resolvedCalendar.timeZone
        var parts = ["Flint. \(model.spokenTitle)."]
        if let phase = model.spokenPhaseSummary {
            parts.append("\(phase).")
        }
        if let cause = model.spokenCauseSummary {
            parts.append("\(cause).")
        }
        if let end = model.countdownEnd {
            if model.plannedEnd == end {
                parts.append("Ends \(spokenAt(end, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
            } else {
                parts.append("Check in by \(spokenTime(end, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
                if let planned = model.plannedEnd, planned != end {
                    parts.append("Ends \(spokenAt(planned, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
                }
            }
        } else if let planned = model.plannedEnd {
            parts.append("Ends \(spokenAt(planned, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
        }
        if let start = model.nextStart {
            let formatted = spokenWeekdayTime(start, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)
            if let nextName = model.nextName {
                parts.append("Next, \(nextName), \(formatted).")
            } else {
                parts.append("Next, \(formatted).")
            }
        } else {
            parts.append("Next: open Flint to check.")
        }
        parts.append("Focused today: \(model.spokenHistoryValue).")
        if let note = model.spokenHistoryNote, note != "In progress, as of update" {
            parts.append("\(note).")
        }
        if let checked = model.checkedAt {
            let checkedText = clockTime(checked, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)
            parts.append("Checked at \(checkedText).")
        } else {
            parts.append("Open Flint.")
        }
        return parts.joined(separator: " ")
    }

    static func accessoryAccessibilityLabel(
        for model: FlintGlancePresentation,
        family: WidgetFamily,
        privacyRedacted: Bool,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        if privacyRedacted {
            return redactedAccessibilityLabel
        }
        let resolvedCalendar = resolvedCalendar(calendar: calendar, timeZone: timeZone)
        let resolvedZone = resolvedCalendar.timeZone
        switch family {
        case .accessoryCircular:
            return "Flint. \(model.spokenTitle). Open Flint to check."
        case .accessoryInline:
            var parts = ["Flint. \(model.spokenTitle)."]
            if let end = model.countdownEnd {
                if model.plannedEnd == end {
                    parts.append("Ends \(spokenAt(end, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
                } else {
                    parts.append("Check in by \(spokenTime(end, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
                }
            }
            parts.append("Open Flint to check.")
            return parts.joined(separator: " ")
        case .accessoryRectangular:
            var parts = ["Flint. \(model.spokenTitle)."]
            if let end = model.countdownEnd {
                if model.plannedEnd == end {
                    parts.append("Ends \(spokenAt(end, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
                } else {
                    parts.append("Check in by \(spokenTime(end, relativeTo: model.checkedAt, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)).")
                }
            }
            if let start = model.nextStart {
                let formatted = spokenWeekdayTime(start, calendar: resolvedCalendar, timeZone: resolvedZone, locale: locale)
                parts.append("Next \(formatted).")
            } else {
                parts.append("Next: open Flint to check.")
            }
            parts.append("Focused today: \(model.spokenHistoryValue).")
            return parts.joined(separator: " ")
        default:
            return "Flint. \(model.spokenTitle)."
        }
    }

    private static func resolvedCalendar(calendar: Calendar, timeZone: TimeZone?) -> Calendar {
        var resolved = calendar
        if let timeZone {
            resolved.timeZone = timeZone
        }
        return resolved
    }

    private static func clockTime(
        _ date: Date,
        calendar: Calendar,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted,
                time: .shortened,
                locale: locale,
                calendar: calendar,
                timeZone: timeZone
            )
        )
    }

    private static func spokenTime(
        _ date: Date,
        relativeTo reference: Date?,
        calendar: Calendar,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        if let reference {
            return FlintEndTimeFormatting.spoken(
                date,
                relativeTo: reference,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
        }
        return clockTime(date, calendar: calendar, timeZone: timeZone, locale: locale)
    }

    private static func spokenAt(
        _ date: Date,
        relativeTo reference: Date?,
        calendar: Calendar,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        if let reference {
            return FlintEndTimeFormatting.atSpoken(
                date,
                relativeTo: reference,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
        }
        return "at \(clockTime(date, calendar: calendar, timeZone: timeZone, locale: locale))"
    }

    private static func spokenWeekdayTime(
        _ date: Date,
        calendar: Calendar,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        date.formatted(
            Date.FormatStyle(
                locale: locale,
                calendar: calendar,
                timeZone: timeZone
            )
            .weekday(.wide)
            .hour()
            .minute()
        )
    }

    var body: some View {
        Group {
            if #available(iOS 17.0, *) {
                content.containerBackground(FlintBrand.ground, for: .widget)
            } else {
                content.padding(isAccessory ? 0 : 12)
                    .background(isAccessory ? Color.clear : FlintBrand.ground)
            }
        }
        .widgetURL(FlintGlancePresentation.openURL)
    }

    private var isAccessory: Bool {
        [.accessoryInline, .accessoryCircular, .accessoryRectangular].contains(family)
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryInline:
            Group {
                if isPrivacyRedacted {
                    HStack {
                        Image(systemName: "flame")
                        Text("Flint")
                    }
                } else {
                    HStack {
                        Image(systemName: "flame")
                        Text(model.title)
                            .privacySensitive(Self.isTitlePrivacySensitive(for: model))
                        if let end = model.countdownEnd { countdown(end).privacySensitive() }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessoryAccessibilityLabel(
                for: model, family: .accessoryInline, privacyRedacted: isPrivacyRedacted
            ))
        case .accessoryCircular:
            VStack(spacing: 2) {
                Image(systemName: "flame")
                if !isPrivacyRedacted, let end = model.countdownEnd {
                    countdown(end).font(.caption2).privacySensitive()
                } else {
                    Text("Check").font(.caption2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessoryAccessibilityLabel(
                for: model, family: .accessoryCircular, privacyRedacted: isPrivacyRedacted
            ))
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                if isPrivacyRedacted {
                    Text("Flint")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("Open Flint to check")
                        .font(.caption)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                } else {
                    Text(model.title)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .privacySensitive(Self.isTitlePrivacySensitive(for: model))
                    if let end = model.countdownEnd {
                        HStack(spacing: 4) {
                            countdown(end).privacySensitive()
                            Text("·").accessibilityHidden(true)
                            nextOccurrence.privacySensitive()
                        }
                        .font(.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    } else {
                        nextOccurrence
                            .font(.caption)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .privacySensitive()
                    }
                    HStack(spacing: 3) {
                        Text("Focused today:").layoutPriority(1)
                        Text(model.historyValue).privacySensitive()
                    }
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessoryAccessibilityLabel(
                for: model, family: .accessoryRectangular, privacyRedacted: isPrivacyRedacted
            ))
        default:
            home
        }
    }

    private var home: some View {
        Group {
            if isPrivacyRedacted {
                VStack(alignment: .leading, spacing: family == .systemSmall ? 4 : 6) {
                    Label("FLINT", systemImage: "flame.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(FlintBrand.emberText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("Flint")
                        .font(family == .systemSmall ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("Open Flint to check")
                        .font(.caption2)
                        .foregroundStyle(FlintBrand.mist)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Text("Open Flint")
                        .font(.caption2)
                        .foregroundStyle(FlintBrand.emberText)
                        .lineLimit(1)
                }
            } else {
                VStack(alignment: .leading, spacing: family == .systemSmall ? 1 : 6) {
                    if Self.placesEndTextBelowHeader(for: family) {
                        VStack(alignment: .leading, spacing: 1) {
                            Label("FLINT", systemImage: "flame.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(FlintBrand.emberText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if let endText = Self.visualEndText(for: model, now: entry.date) {
                                Text(endText)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(FlintBrand.emberText)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .privacySensitive()
                            }
                        }
                    } else {
                        HStack(spacing: 3) {
                            Label("FLINT", systemImage: "flame.fill")
                            Spacer(minLength: 0)
                            if let endText = Self.visualEndText(for: model, now: entry.date) {
                                Text(endText)
                                    .privacySensitive()
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(FlintBrand.emberText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                    if family == .systemMedium {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                protection
                                Spacer(minLength: 0)
                                checked
                            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            VStack(alignment: .leading, spacing: 5) {
                                if let name = model.nextName {
                                    Text(name).font(.caption.weight(.semibold)).lineLimit(1).privacySensitive()
                                }
                                nextOccurrence.font(.caption2).lineLimit(2).privacySensitive()
                                Spacer(minLength: 0)
                                Text("Focused today").font(.caption2)
                                Text(Self.mediumHistoryDisplayValue(for: model))
                                    .font(model.historyNote == nil ? .headline : .subheadline.weight(.semibold))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.75)
                                    .privacySensitive()
                                if let note = model.historyNote {
                                    Text(note).font(.caption2).lineLimit(2).privacySensitive()
                                }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    } else {
                        protection
                        nextOccurrence
                            .font(.caption2)
                            .foregroundStyle(FlintBrand.mist)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .privacySensitive()
                        Spacer(minLength: 0)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Focused today")
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(model.historyValue)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                                .privacySensitive()
                        }
                        checked
                    }
                }
            }
        }
        .foregroundStyle(FlintBrand.bone)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.homeAccessibilityLabel(for: model, privacyRedacted: isPrivacyRedacted))
    }

    private var protection: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 1 : 2) {
            Text(model.title).font(family == .systemSmall ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                .lineLimit(2).minimumScaleFactor(0.8)
                .privacySensitive(Self.isTitlePrivacySensitive(for: model))
            if let phase = model.phaseSummary {
                Text(phase).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
            }
            if let cause = model.causeSummary {
                Text(cause).font(.caption2).lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
            }
            if let end = model.countdownEnd {
                HStack(spacing: 4) {
                    countdown(end).font(family == .systemSmall ? .subheadline.weight(.semibold) : .headline)
                    Text("to check").font(.caption2)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .privacySensitive()
            }
        }
    }

    private var checked: some View {
        HStack(spacing: 3) {
            if let checked = model.checkedAt { Text("Checked"); Text(checked, style: .time) }
            else { Text("Open Flint") }
        }
        .font(.caption2).foregroundStyle(FlintBrand.emberText).lineLimit(1)
    }

    @ViewBuilder private var nextOccurrence: some View {
        if let start = model.nextStart {
            HStack(spacing: 3) { Text("Next"); Text(start, format: .dateTime.weekday(.abbreviated).hour().minute()) }
        } else { Text("Next: open Flint to check") }
    }

    private func countdown(_ end: Date) -> some View {
        // timerInterval stops at zero; Date-style .timer would count up after the end.
        Text(timerInterval: entry.date...max(entry.date, end), countsDown: true)
            .monospacedDigit()
    }
}
