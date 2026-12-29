import Foundation
import CoreGraphics
import FamilyControls
import FlintCore

/// Only states the host can establish. Report loading, failure and usage stay inside Apple's
/// report service; an empty host frame is not evidence of zero usage or a failed report.
enum InsightsAvailability: Equatable {
    case needsAuthorization
    case needsSettings
    case simulator
    case report
    case unavailable

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    static func resolve(_ status: AuthorizationStatus, isSimulator: Bool) -> Self {
        if status.flintAllowsScreenTime { return isSimulator ? .simulator : .report }
        switch status {
        case .notDetermined: return .needsAuthorization
        case .denied: return .needsSettings
        default: return .unavailable
        }
    }
}

enum InsightsRange: Hashable {
    case today, week

    var description: String { self == .today ? "today" : "the last 7 days" }

    func dateInterval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 0)
        switch self {
        case .today:
            return today
        case .week:
            let start = calendar.date(byAdding: .day, value: -6, to: today.start) ?? today.start
            return DateInterval(start: start, end: today.end)
        }
    }
}

/// Optional local-only daily focus target reference line for the Insights 7-day chart (`foqos#373`).
/// Strictly visual and calm: defaults to `.off`, never creates streaks, badges, notifications,
/// or enforcement changes, and fails closed to `.off` for unknown or negative stored values.
enum FocusDailyTarget: Int, CaseIterable, Identifiable, Equatable, Sendable {
    static let storageKey = "flint.insights.dailyFocusTargetMinutes"

    case off = 0
    case minutes30 = 30
    case hour1 = 60
    case hours2 = 120
    case hours4 = 240
    case hours6 = 360
    case hours8 = 480

    var id: Int { rawValue }

    init(storedMinutes: Int) {
        self = Self(rawValue: storedMinutes) ?? .off
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let raw = defaults.object(forKey: storageKey) else { return .off }
        if let minutes = raw as? Int { return Self(storedMinutes: minutes) }
        if let number = raw as? NSNumber, !(raw is Bool) { return Self(storedMinutes: number.intValue) }
        return .off
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }

    var targetSeconds: TimeInterval? {
        guard self != .off else { return nil }
        return TimeInterval(rawValue * 60)
    }

    var pickerTitle: String {
        switch self {
        case .off: return "Off"
        case .minutes30: return "30 min"
        case .hour1: return "1 hr"
        case .hours2: return "2 hr"
        case .hours4: return "4 hr"
        case .hours6: return "6 hr"
        case .hours8: return "8 hr"
        }
    }

    var compactLabel: String? {
        switch self {
        case .off: return nil
        case .minutes30: return "30m"
        case .hour1: return "1h"
        case .hours2: return "2h"
        case .hours4: return "4h"
        case .hours6: return "6h"
        case .hours8: return "8h"
        }
    }

    var spokenTitle: String {
        switch self {
        case .off: return "Off"
        case .minutes30: return "30 minutes"
        case .hour1: return "1 hour"
        case .hours2: return "2 hours"
        case .hours4: return "4 hours"
        case .hours6: return "6 hours"
        case .hours8: return "8 hours"
        }
    }
}

/// Pure scaling and vertical positioning helpers for the 7-day focus bar plot and optional target line.
enum FocusWeekChartGeometry {
    static let barPlotHeight: CGFloat = 56
    static let barPlotVerticalPadding: CGFloat = 4

    static func effectivePeak(daySeconds: [TimeInterval?], targetSeconds: TimeInterval?) -> TimeInterval {
        let maxDay = daySeconds.compactMap { value -> TimeInterval? in
            guard let value, value.isFinite, value > 0 else { return nil }
            return value
        }.max() ?? 0
        let validTarget: TimeInterval
        if let targetSeconds, targetSeconds.isFinite, targetSeconds > 0 {
            validTarget = targetSeconds
        } else {
            validTarget = 0
        }
        return max(1, max(maxDay, validTarget))
    }

    static func targetLineY(targetSeconds: TimeInterval, peak: TimeInterval, plotHeight: CGFloat) -> CGFloat {
        guard plotHeight.isFinite, plotHeight > 0 else { return 0 }
        let safePeak = peak.isFinite && peak > 0 ? max(peak, 1) : 1
        let safeTarget = targetSeconds.isFinite ? targetSeconds : 0
        let fraction = max(0, min(1, safeTarget / safePeak))
        let y = plotHeight * (1 - CGFloat(fraction))
        return max(0, min(plotHeight, y))
    }
}
