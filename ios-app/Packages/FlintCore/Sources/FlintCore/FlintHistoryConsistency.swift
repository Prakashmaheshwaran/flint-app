import Foundation

/// Calm, non-punitive 7-day focus consistency derived purely from `FlintHistorySummary`.
/// Counts local calendar days in the summary's window that have positive evidenced focus
/// (`focusedSeconds > 0`), leaving `FlintHistorySummary.streak` and storage untouched.
public struct FlintFocusConsistency: Equatable, Sendable {
    /// Days in the summary window where `(focusedSeconds ?? 0) > 0`.
    public let activeDays: Int
    /// Days in the summary window where `focusedSeconds != nil` (on or after `historyStart`).
    public let observedDays: Int
    /// Total days in the summary window (typically 7).
    public let windowDays: Int
    /// First local calendar day in the window with observed history (`focusedSeconds != nil`).
    public let firstObservedDay: Date?
    /// Total unconfirmed sessions recorded across the summary window.
    public let unconfirmedCount: Int
    /// False when history storage is `.unavailable`; never conflated with zero active days.
    public let isAvailable: Bool

    public init(
        activeDays: Int,
        observedDays: Int,
        windowDays: Int,
        firstObservedDay: Date?,
        unconfirmedCount: Int,
        isAvailable: Bool
    ) {
        self.activeDays = activeDays
        self.observedDays = observedDays
        self.windowDays = windowDays
        self.firstObservedDay = firstObservedDay
        self.unconfirmedCount = unconfirmedCount
        self.isAvailable = isAvailable
    }

    public init(summary: FlintHistorySummary) {
        let available = summary.availability != .unavailable
        let windowCount = summary.days.count
        guard available else {
            self.activeDays = 0
            self.observedDays = 0
            self.windowDays = windowCount
            self.firstObservedDay = nil
            self.unconfirmedCount = 0
            self.isAvailable = false
            return
        }
        let observed = summary.days.filter { $0.focusedSeconds != nil }
        let active = observed.filter { $0.focusedSeconds.map { $0.isFinite && $0 > 0 } == true }.count
        let unconfirmed = summary.days.reduce(0) { $0 + max(0, $1.unconfirmed) }
        self.activeDays = active
        self.observedDays = observed.count
        self.windowDays = windowCount
        self.firstObservedDay = observed.first?.start
        self.unconfirmedCount = unconfirmed
        self.isAvailable = true
    }

    /// True when storage is available and history covers fewer than `windowDays` days
    /// (for example, during a user's first week after install or after clearing history).
    public var isPartialWindow: Bool {
        isAvailable && observedDays > 0 && observedDays < windowDays
    }
}

public extension FlintHistorySummary {
    /// Non-punitive active focus day consistency over this summary's day window.
    var consistency: FlintFocusConsistency {
        FlintFocusConsistency(summary: self)
    }
}
