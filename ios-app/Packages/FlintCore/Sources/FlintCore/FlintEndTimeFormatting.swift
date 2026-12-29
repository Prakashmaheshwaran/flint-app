import Foundation

/// Pure calendar- and DST-aware end-time formatting shared across the host app, Shortcuts/Siri,
/// Live Activities, Dynamic Island, and Widgets.
///
/// Rules:
/// - Same calendar day and same UTC offset -> compact clock time (e.g., `"12:55 PM"`).
/// - Different calendar day -> abbreviated weekday + clock time (e.g., `"Tue, 12:02 AM"`) for
///   visual display, and full weekday + clock time (e.g., `"Tuesday, 12:02 AM"`) for VoiceOver
///   and spoken dialogs. Never emits relative `"Tomorrow"`, which becomes false after midnight
///   in suspended Live Activities and widgets.
/// - DST offset transition (`secondsFromGMT(for: end) != secondsFromGMT(for: referenceDate)`) ->
///   includes the abbreviated time zone (e.g., `"1:02 AM EST"` or `"Sun, 1:02 AM EST"`) so
///   fall-back end times never look 55 minutes in the past.
/// - Guaranteed zero literal `"·"` characters in any formatted output.
public enum FlintEndTimeFormatting {
    /// Returns true when `end` and `referenceDate` fall on different local calendar days.
    public static func crossesCalendarDay(
        _ end: Date,
        relativeTo referenceDate: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil
    ) -> Bool {
        let resolvedCalendar = resolveCalendar(calendar: calendar, timeZone: timeZone)
        return !resolvedCalendar.isDate(end, inSameDayAs: referenceDate)
    }

    /// Returns true when the UTC offset changes between `referenceDate` and `end` (DST transition).
    public static func crossesDSTOffset(
        _ end: Date,
        relativeTo referenceDate: Date,
        timeZone: TimeZone = .current
    ) -> Bool {
        timeZone.secondsFromGMT(for: end) != timeZone.secondsFromGMT(for: referenceDate)
    }

    /// Visual display format for an end time relative to `referenceDate`.
    public static func display(
        _ end: Date,
        relativeTo referenceDate: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        format(
            end,
            relativeTo: referenceDate,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale,
            spoken: false
        )
    }

    /// Natural spoken format for VoiceOver and Shortcuts/Siri dialogs (`0` literal `"·"`).
    public static func spoken(
        _ end: Date,
        relativeTo referenceDate: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        format(
            end,
            relativeTo: referenceDate,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale,
            spoken: true
        )
    }

    /// Visual phrase suitable after a verb such as `"ends"` or `"end"`:
    /// `"at 12:55 PM"` / `"at 1:02 AM EST"` on the same day, or `"Tue, 12:02 AM"` across midnight.
    public static func atDisplay(
        _ end: Date,
        relativeTo referenceDate: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let formatted = display(
            end,
            relativeTo: referenceDate,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        if crossesCalendarDay(end, relativeTo: referenceDate, calendar: calendar, timeZone: timeZone) {
            return formatted
        }
        return "at \(formatted)"
    }

    /// Spoken phrase suitable after a verb such as `"ends"` or `"end"`:
    /// `"at 12:55 PM"` / `"at 1:02 AM EST"` on the same day, or `"Tuesday, 12:02 AM"` across midnight.
    public static func atSpoken(
        _ end: Date,
        relativeTo referenceDate: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let formatted = spoken(
            end,
            relativeTo: referenceDate,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        if crossesCalendarDay(end, relativeTo: referenceDate, calendar: calendar, timeZone: timeZone) {
            return formatted
        }
        return "at \(formatted)"
    }

    // MARK: - Private

    private static func resolveCalendar(calendar: Calendar, timeZone: TimeZone?) -> Calendar {
        var resolved = calendar
        if let timeZone {
            resolved.timeZone = timeZone
        }
        return resolved
    }

    private static func format(
        _ end: Date,
        relativeTo referenceDate: Date,
        calendar: Calendar,
        timeZone: TimeZone?,
        locale: Locale,
        spoken: Bool
    ) -> String {
        let resolvedCalendar = resolveCalendar(calendar: calendar, timeZone: timeZone)
        let resolvedZone = resolvedCalendar.timeZone
        let crossesDay = !resolvedCalendar.isDate(end, inSameDayAs: referenceDate)
        let crossesDST = resolvedZone.secondsFromGMT(for: end) != resolvedZone.secondsFromGMT(for: referenceDate)

        if !crossesDay {
            return formatClock(
                end,
                includeTimeZone: crossesDST,
                calendar: resolvedCalendar,
                timeZone: resolvedZone,
                locale: locale
            )
        }

        let refStart = resolvedCalendar.startOfDay(for: referenceDate)
        let endStart = resolvedCalendar.startOfDay(for: end)
        let daySpan = abs(resolvedCalendar.dateComponents([.day], from: refStart, to: endStart).day ?? 0)

        if daySpan >= 7 {
            var style = Date.FormatStyle(
                locale: locale,
                calendar: resolvedCalendar,
                timeZone: resolvedZone
            )
            .month(spoken ? .wide : .abbreviated)
            .day()
            .hour()
            .minute()
            if crossesDST {
                style = style.timeZone(.specificName(.short))
            }
            return end.formatted(style)
        }

        let weekdayStyle = Date.FormatStyle(
            locale: locale,
            calendar: resolvedCalendar,
            timeZone: resolvedZone
        )
        .weekday(spoken ? .wide : .abbreviated)
        let weekday = end.formatted(weekdayStyle)
        let clock = formatClock(
            end,
            includeTimeZone: crossesDST,
            calendar: resolvedCalendar,
            timeZone: resolvedZone,
            locale: locale
        )
        return "\(weekday), \(clock)"
    }

    private static func formatClock(
        _ date: Date,
        includeTimeZone: Bool,
        calendar: Calendar,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        if includeTimeZone {
            let style = Date.FormatStyle(
                locale: locale,
                calendar: calendar,
                timeZone: timeZone
            )
            .hour()
            .minute()
            .timeZone(.specificName(.short))
            return date.formatted(style)
        }
        let style = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: timeZone
        )
        return date.formatted(style)
    }
}
