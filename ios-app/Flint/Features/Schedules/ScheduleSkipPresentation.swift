import SwiftUI
import FlintCore

/// Pure presentation, eligibility, copy, and VoiceOver helpers for Planned One-Time Schedule Skip
/// (`foqos#694`), plus the shared inline `ScheduleSkipBanner` used on Schedule cards and editors.
enum ScheduleSkipPresentation {
    enum Eligibility: Equatable {
        case eligible(next: DateInterval, resumes: DateInterval?)
        case skipped(window: DateInterval, resumes: DateInterval?)
        case active
        case ineligible
    }

    static let confirmationTitle = "Skip next occurrence?"
    static let confirmButtonTitle = "Skip once"
    static let cancelButtonTitle = "Cancel"
    static let skipActionTitle = "Skip next occurrence"
    static let cancelSkipActionTitle = "Cancel skip"
    static let activeUnavailableNote = "Available after this schedule ends"

    static func eligibility(
        for rule: FlintScheduleRule,
        projection: FlintScheduleProjection?,
        now: Date = Date()
    ) -> Eligibility {
        guard rule.enabled,
              rule.oneShot == nil,
              !rule.id.hasPrefix("sleep."),
              let projection,
              !projection.unresolved,
              !projection.finished else {
            return .ineligible
        }
        if let skipped = projection.skipped {
            return .skipped(window: skipped, resumes: projection.next)
        }
        if projection.current != nil {
            return .active
        }
        if rule.protection?.queuedChange != nil || rule.protection?.pendingEditDelay != nil {
            return .ineligible
        }
        guard let next = projection.next else {
            return .ineligible
        }
        let resumes = projection.upcoming.dropFirst().first ?? nextAfter(next, for: rule)
        return .eligible(next: next, resumes: resumes)
    }

    static func timeZone(for rule: FlintScheduleRule) -> TimeZone {
        rule.protection.flatMap { TimeZone(identifier: $0.timeZoneID) } ?? .current
    }

    /// Compact status line for a skipped schedule card (e.g., `"Skips Mon, 09:00 · resumes Tue"`
    /// or `"Skips Today, 22:00 · resumes Thu"`).
    static func cardStatus(
        skipped: DateInterval,
        resumes: DateInterval?,
        now: Date? = nil,
        timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let day = shortDay(skipped.start, relativeTo: now, timeZone: timeZone, locale: locale)
        let start = clockTime(skipped.start, timeZone: timeZone)
        guard let resumes else { return "Skips \(day), \(start)" }
        let nextDay = shortDay(resumes.start, relativeTo: now, timeZone: timeZone, locale: locale)
        return "Skips \(day), \(start) · resumes \(nextDay)"
    }

    /// 1-line subtitle below `"Skip next occurrence"` in `ScheduleEditor`
    /// (e.g., `"Skips Tue, 09:00–17:00 · resumes Wed"`).
    static func editorSubtitle(
        next: DateInterval,
        resumes: DateInterval?,
        now: Date? = nil,
        timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let day = shortDay(next.start, relativeTo: now, timeZone: timeZone, locale: locale)
        let start = clockTime(next.start, timeZone: timeZone)
        let end = clockTime(next.end, timeZone: timeZone)
        guard let resumes else { return "Skips \(day), \(start)–\(end)" }
        let nextDay = shortDay(resumes.start, relativeTo: now, timeZone: timeZone, locale: locale)
        return "Skips \(day), \(start)–\(end) · resumes \(nextDay)"
    }

    /// Natural VoiceOver card summary omitting the middle dot `"·"`
    /// (e.g., `"Skips Monday at 09:00, resumes Tuesday."`).
    static func spokenStatus(
        skipped: DateInterval,
        resumes: DateInterval?,
        now: Date? = nil,
        timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let day = fullDay(skipped.start, relativeTo: now, timeZone: timeZone, locale: locale, lowercaseToday: true)
        let start = clockTime(skipped.start, timeZone: timeZone)
        guard let resumes else { return "Skips \(day) at \(start)." }
        let nextDay = fullDay(resumes.start, relativeTo: now, timeZone: timeZone, locale: locale, lowercaseToday: true)
        return "Skips \(day) at \(start), resumes \(nextDay)."
    }

    /// Confirmation alert body when Voluntary Edit Delay is OFF.
    static func confirmationMessage(
        ruleName: String,
        next: DateInterval,
        resumes: DateInterval?,
        now: Date? = nil,
        timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let displayName = FlintDisplayText.trimmedName(ruleName, fallback: "Schedule")
        let day = shortDay(next.start, relativeTo: now, timeZone: timeZone, locale: locale)
        let start = clockTime(next.start, timeZone: timeZone)
        let end = clockTime(next.end, timeZone: timeZone)
        guard let resumes else {
            return "Flint won’t block for \(displayName) on \(day), \(start)–\(end)."
        }
        let nextDay = shortDay(resumes.start, relativeTo: now, timeZone: timeZone, locale: locale)
        let nextStart = clockTime(resumes.start, timeZone: timeZone)
        return "Flint won’t block for \(displayName) on \(day), \(start)–\(end). Protection resumes automatically on \(nextDay), \(nextStart)."
    }

    static func skipSavedAnnouncement(
        ruleName: String,
        resumes: DateInterval?,
        now: Date? = nil,
        timeZone: TimeZone = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let displayName = FlintDisplayText.trimmedName(ruleName, fallback: "Schedule")
        guard let resumes else { return "Skipped next occurrence of \(displayName)." }
        let nextDay = fullDay(resumes.start, relativeTo: now, timeZone: timeZone, locale: locale, lowercaseToday: false)
        return "Skipped next occurrence of \(displayName). Resumes \(nextDay)."
    }

    static func skipCancelledAnnouncement(ruleName: String) -> String {
        let displayName = FlintDisplayText.trimmedName(ruleName, fallback: "Schedule")
        return "Skip cancelled for \(displayName). Protection restored."
    }

    private static func nextAfter(_ window: DateInterval, for rule: FlintScheduleRule) -> DateInterval? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone(for: rule)
        return FlintScheduleWindow.resolve(rule.schedule, at: window.end, calendar: calendar)?.next
    }

    private static func clockTime(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func shortDay(
        _ date: Date,
        relativeTo now: Date?,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let now, calendar.isDate(date, inSameDayAs: now) {
            return "Today"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }

    private static func fullDay(
        _ date: Date,
        relativeTo now: Date?,
        timeZone: TimeZone,
        locale: Locale,
        lowercaseToday: Bool
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let now, calendar.isDate(date, inSameDayAs: now) {
            return lowercaseToday ? "today" : "Today"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date)
    }
}

/// Compact inline banner rendered inside a skipped Schedule card (or `ScheduleEditor`)
/// with a `>= 44pt` `"Cancel skip"` control and clean 375pt AX5 vertical stacking.
struct ScheduleSkipBanner: View {
    let status: String
    let spokenStatus: String
    var buttonIdentifier: String = "schedule.card.cancelSkip"
    let onCancelSkip: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let summaryBlock = VStack(alignment: .leading, spacing: 4) {
            Text("ONE-TIME SKIP")
                .flintEyebrow(FlintBrand.emberText)
                .fixedSize(horizontal: false, vertical: true)
            Text(status)
                .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                .monospacedDigit()
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenStatus)
        .accessibilityIdentifier("schedule.skipBanner.summary")

        let cancelButton = Button(action: onCancelSkip) {
            Text(ScheduleSkipPresentation.cancelSkipActionTitle)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
        .frame(minHeight: 44)
        .accessibilityIdentifier(buttonIdentifier)

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    summaryBlock
                    cancelButton
                        .frame(maxWidth: .infinity)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        summaryBlock
                        cancelButton.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        summaryBlock
                        cancelButton
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(FlintBrand.bone(0.04)))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(FlintBrand.border)
        )
        .accessibilityIdentifier("schedule.skipBanner")
    }
}
