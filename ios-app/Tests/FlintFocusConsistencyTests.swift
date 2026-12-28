import XCTest
import FlintCore
@testable import Flint

final class FlintFocusConsistencyTests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func nyCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    // MARK: - EXP-U01: 4 distinct local days across completed, ended_early, superseded

    func testFullSevenDayHistoryCreditsCompletedEndedEarlyAndSupersededEXPU01() {
        let calendar = utcCalendar()
        let now = date("2026-10-28T18:00:00Z")
        let historyStart = date("2026-10-15T00:00:00Z")

        let events: [FlintHistoryEvent] = [
            // Day -6: completed (30m)
            .init(type: .started, session: "s1", at: date("2026-10-22T09:00:00Z"),
                  plannedEnd: date("2026-10-22T09:30:00Z"), tier: "easy", source: "manual", name: "Focus"),
            .init(type: .completed, session: "s1", at: date("2026-10-22T09:30:00Z")),
            // Day -4: ended_early (15m of 30m)
            .init(type: .started, session: "s2", at: date("2026-10-24T10:00:00Z"),
                  plannedEnd: date("2026-10-24T10:30:00Z"), tier: "harder", source: "preset", name: "Focus"),
            .init(type: .endedEarly, session: "s2", at: date("2026-10-24T10:15:00Z"), route: "manual_stop"),
            // Day -1: superseded (20m)
            .init(type: .started, session: "s3", at: date("2026-10-27T11:00:00Z"),
                  plannedEnd: date("2026-10-27T12:00:00Z"), tier: "hardcore", source: "shortcut", name: "Focus"),
            .init(type: .superseded, session: "s3", at: date("2026-10-27T11:20:00Z"), by: "s4"),
            // Day 0: completed (45m)
            .init(type: .started, session: "s4", at: date("2026-10-28T14:00:00Z"),
                  plannedEnd: date("2026-10-28T14:45:00Z"), tier: "easy", source: "manual", name: "Focus"),
            .init(type: .completed, session: "s4", at: date("2026-10-28T14:45:00Z")),
        ]

        let snapshot = FlintHistorySnapshot(events: events, historyStart: historyStart, availability: .value)
        let summary = FlintHistoryAggregator.summarize(snapshot, activeSessionID: nil, now: now, calendar: calendar)
        let consistency = FlintFocusConsistency(summary: summary)

        XCTAssertEqual(consistency.activeDays, 4)
        XCTAssertEqual(consistency.observedDays, 7)
        XCTAssertEqual(consistency.windowDays, 7)
        XCTAssertEqual(consistency.unconfirmedCount, 0)
        XCTAssertTrue(consistency.isAvailable)
        XCTAssertFalse(consistency.isPartialWindow)
        // Existing streak calculation remains untouched (only today completed consecutively).
        XCTAssertEqual(summary.streak, 1)
    }

    // MARK: - EXP-U02: Multi-day session spanning Mon 23:00 -> Wed 01:00 inside window

    func testMultiDaySessionCreditsEveryCoveredDayInWindowEXPU02() {
        let calendar = utcCalendar()
        let now = date("2026-10-28T12:00:00Z") // Wednesday
        let historyStart = date("2026-10-20T00:00:00Z")

        let events: [FlintHistoryEvent] = [
            .init(type: .started, session: "multi", at: date("2026-10-26T23:00:00Z"),
                  plannedEnd: date("2026-10-28T01:00:00Z"), tier: "harder", source: "manual", name: "Marathon"),
            .init(type: .completed, session: "multi", at: date("2026-10-28T01:00:00Z")),
        ]

        let snapshot = FlintHistorySnapshot(events: events, historyStart: historyStart, availability: .value)
        let summary = FlintHistoryAggregator.summarize(snapshot, activeSessionID: nil, now: now, calendar: calendar)
        let consistency = FlintFocusConsistency(summary: summary)

        XCTAssertEqual(consistency.activeDays, 3)
        XCTAssertEqual(consistency.observedDays, 7)
        XCTAssertEqual(consistency.windowDays, 7)
        XCTAssertTrue(consistency.isAvailable)
    }

    // MARK: - EXP-U03: Multi-day session starting outside 7-day window only credits in-window day

    func testMultiDaySessionCrossingWindowStartCreditsOnlyInWindowDaysEXPU03() {
        let calendar = utcCalendar()
        // Window is Oct 22..Oct 28 (7 days). Session runs Oct 20 22:00 -> Oct 22 02:00 (8 days ago to 6 days ago).
        let now = date("2026-10-28T12:00:00Z")
        let historyStart = date("2026-10-10T00:00:00Z")

        let events: [FlintHistoryEvent] = [
            .init(type: .started, session: "edge", at: date("2026-10-20T22:00:00Z"),
                  plannedEnd: date("2026-10-22T02:00:00Z"), tier: "easy", source: "manual", name: "Edge"),
            .init(type: .completed, session: "edge", at: date("2026-10-22T02:00:00Z")),
        ]

        let snapshot = FlintHistorySnapshot(events: events, historyStart: historyStart, availability: .value)
        let summary = FlintHistoryAggregator.summarize(snapshot, activeSessionID: nil, now: now, calendar: calendar)
        let consistency = FlintFocusConsistency(summary: summary)

        XCTAssertEqual(consistency.activeDays, 1)
        XCTAssertLessThanOrEqual(consistency.activeDays, consistency.observedDays)
        XCTAssertLessThanOrEqual(consistency.observedDays, 7)
    }

    // MARK: - EXP-U04: DST spring-forward, fall-back, and midnight span in America/New_York

    func testDSTSpringForwardFallBackAndMidnightSpanEXPU04() {
        let calendar = nyCalendar()

        // Spring-forward: 2026-03-08 01:30 EST (-05:00) -> 03:30 EDT (-04:00) = 1h elapsed on one local day.
        let springStart = date("2026-03-08T06:30:00Z")
        let springEnd = date("2026-03-08T07:30:00Z")
        let springNow = date("2026-03-08T18:00:00Z")
        let springSummary = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "spring", at: springStart, plannedEnd: springEnd,
                      tier: "easy", source: "manual", name: "Spring"),
                .init(type: .completed, session: "spring", at: springEnd),
            ], historyStart: date("2026-03-01T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: springNow, calendar: calendar
        )
        let springConsistency = FlintFocusConsistency(summary: springSummary)
        XCTAssertEqual(springConsistency.activeDays, 1)
        XCTAssertEqual(springSummary.days.last?.focusedSeconds, 3600)

        // Fall-back: 2026-11-01 00:30 EDT (-04:00) -> 02:30 EST (-05:00) = 3h elapsed on one local day.
        let fallStart = date("2026-11-01T04:30:00Z")
        let fallEnd = date("2026-11-01T07:30:00Z")
        let fallNow = date("2026-11-01T18:00:00Z")
        let fallSummary = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "fall", at: fallStart, plannedEnd: fallEnd,
                      tier: "easy", source: "manual", name: "Fall"),
                .init(type: .completed, session: "fall", at: fallEnd),
            ], historyStart: date("2026-10-20T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: fallNow, calendar: calendar
        )
        let fallConsistency = FlintFocusConsistency(summary: fallSummary)
        XCTAssertEqual(fallConsistency.activeDays, 1)
        XCTAssertEqual(fallSummary.days.last?.focusedSeconds, 10_800)

        // Midnight span across DST day: 2026-03-08 23:50 EDT (2026-03-09T03:50:00Z) -> 2026-03-09 00:10 EDT (04:10:00Z).
        let midStart = date("2026-03-09T03:50:00Z")
        let midEnd = date("2026-03-09T04:10:00Z")
        let midNow = date("2026-03-09T18:00:00Z")
        let midSummary = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "mid", at: midStart, plannedEnd: midEnd,
                      tier: "easy", source: "manual", name: "Mid"),
                .init(type: .completed, session: "mid", at: midEnd),
            ], historyStart: date("2026-03-01T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: midNow, calendar: calendar
        )
        let midConsistency = FlintFocusConsistency(summary: midSummary)
        XCTAssertEqual(midConsistency.activeDays, 2)
    }

    // MARK: - EXP-U05: Uncertain-gap lower-bound crediting and fail-closed boundaries

    func testUncertainGapLowerBoundCreditingAndFailClosedEXPU05() {
        let calendar = utcCalendar()
        let uncertain = FlintEventTimeConfidence.uncertain(reason: "same_boot_drift")

        // (a) 23:50 -> 00:10 (10m each day) with uncertain 5m ordinary break -> 5m lower bound each day -> 2 active days.
        let beginA = date("2026-10-28T23:50:00Z")
        let endA = date("2026-10-29T00:10:00Z")
        let nowA = date("2026-10-29T01:00:00Z")
        let summaryA = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "a", at: beginA, plannedEnd: endA,
                      tier: "easy", source: "manual", name: "A", timeConfidence: .certain),
                .init(type: .openIntercepted, session: "a", at: endA, timeConfidence: .certain),
                .init(type: .breakStarted, session: "a", at: beginA.addingTimeInterval(600),
                      breakEnd: beginA.addingTimeInterval(900), kind: "ordinary", grant: "g1",
                      timeConfidence: uncertain),
                .init(type: .completed, session: "a", at: endA, timeConfidence: .certain),
            ], historyStart: date("2026-10-20T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: nowA, calendar: calendar
        )
        let consistencyA = FlintFocusConsistency(summary: summaryA)
        XCTAssertEqual(consistencyA.activeDays, 2)
        XCTAssertEqual(consistencyA.unconfirmedCount, 1)

        // (b) 23:57 -> 00:03 (3m each day) with uncertain 5m ordinary break -> 0m lower bound each day -> 0 active days (fail-closed).
        let beginB = date("2026-10-28T23:57:00Z")
        let endB = date("2026-10-29T00:03:00Z")
        let summaryB = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "b", at: beginB, plannedEnd: endB,
                      tier: "easy", source: "manual", name: "B", timeConfidence: .certain),
                .init(type: .openIntercepted, session: "b", at: endB, timeConfidence: .certain),
                .init(type: .breakStarted, session: "b", at: beginB.addingTimeInterval(60),
                      breakEnd: beginB.addingTimeInterval(360), kind: "ordinary", grant: "g2",
                      timeConfidence: uncertain),
                .init(type: .completed, session: "b", at: endB, timeConfidence: .certain),
            ], historyStart: date("2026-10-20T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: nowA, calendar: calendar
        )
        let consistencyB = FlintFocusConsistency(summary: summaryB)
        XCTAssertEqual(consistencyB.activeDays, 0)
        XCTAssertEqual(consistencyB.unconfirmedCount, 1)

        // (c) Start-only expired unconfirmed session -> 0 active days, 1 unconfirmed.
        let summaryC = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "c", at: date("2026-10-29T00:00:00Z"),
                      plannedEnd: date("2026-10-29T00:30:00Z"), tier: "easy", source: "manual", name: "C"),
            ], historyStart: date("2026-10-20T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: nowA, calendar: calendar
        )
        let consistencyC = FlintFocusConsistency(summary: summaryC)
        XCTAssertEqual(consistencyC.activeDays, 0)
        XCTAssertEqual(consistencyC.unconfirmedCount, 1)
    }

    // MARK: - EXP-U06: Sub-minute focus and running session boundaries

    func testSubMinuteAndRunningSessionsAndFullyCancelledSessionEXPU06() {
        let calendar = utcCalendar()
        let now = date("2026-10-28T12:00:00Z")
        let historyStart = date("2026-10-20T00:00:00Z")

        // 30s completed session credits 1 day.
        let shortSummary = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "short", at: now.addingTimeInterval(-60),
                      plannedEnd: now.addingTimeInterval(-30), tier: "easy", source: "manual", name: "Short"),
                .init(type: .completed, session: "short", at: now.addingTimeInterval(-30)),
            ], historyStart: historyStart, availability: .value),
            activeSessionID: nil, now: now, calendar: calendar
        )
        XCTAssertEqual(FlintFocusConsistency(summary: shortSummary).activeDays, 1)

        // Running session with 0s elapsed does not credit yet.
        let zeroRunning = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "run0", at: now,
                      plannedEnd: now.addingTimeInterval(1800), tier: "easy", source: "manual", name: "Run"),
            ], historyStart: historyStart, availability: .value),
            activeSessionID: "run0", now: now, calendar: calendar
        )
        XCTAssertEqual(FlintFocusConsistency(summary: zeroRunning).activeDays, 0)

        // Running session with 120s elapsed credits 1 day.
        let elapsedRunning = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "run120", at: now.addingTimeInterval(-120),
                      plannedEnd: now.addingTimeInterval(1680), tier: "easy", source: "manual", name: "Run"),
            ], historyStart: historyStart, availability: .value),
            activeSessionID: "run120", now: now, calendar: calendar
        )
        XCTAssertEqual(FlintFocusConsistency(summary: elapsedRunning).activeDays, 1)

        // Session fully covered by a break leaves 0s focused -> 0 active days.
        let cancelled = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "brk", at: now.addingTimeInterval(-300),
                      plannedEnd: now, tier: "easy", source: "manual", name: "Break"),
                .init(type: .breakStarted, session: "brk", at: now.addingTimeInterval(-300),
                      breakEnd: now, kind: "ordinary", grant: "g"),
                .init(type: .breakEnded, session: "brk", at: now, reason: "expired", kind: "ordinary", grant: "g"),
                .init(type: .completed, session: "brk", at: now),
            ], historyStart: historyStart, availability: .value),
            activeSessionID: nil, now: now, calendar: calendar
        )
        XCTAssertEqual(FlintFocusConsistency(summary: cancelled).activeDays, 0)
    }

    // MARK: - EXP-U07: Partial first week, empty, unavailable, and VoiceOver natural label

    @MainActor
    func testPartialWeekEmptyUnavailableAndVoiceOverLabelsEXPU07() {
        let calendar = utcCalendar()
        let now = date("2026-10-28T12:00:00Z")
        // Tracked days: Oct 26, Oct 27, Oct 28 -> 3 observed days.
        let partialStart = date("2026-10-26T08:00:00Z")

        let partialSummary = FlintHistoryAggregator.summarize(
            .init(events: [
                .init(type: .started, session: "p1", at: date("2026-10-26T09:00:00Z"),
                      plannedEnd: date("2026-10-26T09:30:00Z"), tier: "easy", source: "manual", name: "P1"),
                .init(type: .completed, session: "p1", at: date("2026-10-26T09:30:00Z")),
                .init(type: .started, session: "p2", at: date("2026-10-28T09:00:00Z"),
                      plannedEnd: date("2026-10-28T09:30:00Z"), tier: "easy", source: "manual", name: "P2"),
                .init(type: .completed, session: "p2", at: date("2026-10-28T09:30:00Z")),
            ], historyStart: partialStart, availability: .value),
            activeSessionID: nil, now: now, calendar: calendar
        )
        let partial = FlintFocusConsistency(summary: partialSummary)
        XCTAssertEqual(partial.activeDays, 2)
        XCTAssertEqual(partial.observedDays, 3)
        XCTAssertEqual(partial.windowDays, 7)
        XCTAssertTrue(partial.isAvailable)
        XCTAssertTrue(partial.isPartialWindow)
        XCTAssertEqual(FocusHistoryText.activeFocusDaysValue(partial), "2 of 3")
        XCTAssertTrue(FocusHistoryText.activeFocusDaysCaption(partial)?.hasPrefix("Tracked since ") == true)

        let partialLabel = FocusHistorySection.activeFocusDaysAccessibilityLabel(partial)
        XCTAssertTrue(partialLabel.hasPrefix("Active focus days in the last 7 days: 2 of 3 tracked days, since "))
        XCTAssertFalse(partialLabel.contains("/"))

        // Singular 1 tracked day
        let singleDay = FlintFocusConsistency(
            activeDays: 1,
            observedDays: 1,
            windowDays: 7,
            firstObservedDay: date("2026-10-28T00:00:00Z"),
            unconfirmedCount: 1,
            isAvailable: true
        )
        let singleLabel = FocusHistorySection.activeFocusDaysAccessibilityLabel(singleDay)
        XCTAssertTrue(singleLabel.contains("1 of 1 tracked day, since "))
        XCTAssertTrue(singleLabel.hasSuffix("1 session couldn’t be confirmed."))
        XCTAssertFalse(singleLabel.contains("/"))

        // Full week with 0 active days shows calm zero copy
        let zeroWeek = FlintFocusConsistency(
            activeDays: 0,
            observedDays: 7,
            windowDays: 7,
            firstObservedDay: date("2026-10-22T00:00:00Z"),
            unconfirmedCount: 0,
            isAvailable: true
        )
        XCTAssertEqual(FocusHistoryText.activeFocusDaysValue(zeroWeek), "0 of 7")
        XCTAssertEqual(FocusHistoryText.activeFocusDaysCaption(zeroWeek), "No focus sessions in the last 7 days.")
        XCTAssertEqual(
            FocusHistorySection.activeFocusDaysAccessibilityLabel(zeroWeek),
            "Active focus days in the last 7 days: 0 of 7."
        )

        // Empty snapshot
        let emptySummary = FlintHistoryAggregator.summarize(
            .init(events: [], historyStart: date("2026-10-20T00:00:00Z"), availability: .empty),
            activeSessionID: nil, now: now, calendar: calendar
        )
        let emptyConsistency = FlintFocusConsistency(summary: emptySummary)
        XCTAssertEqual(emptyConsistency.activeDays, 0)
        XCTAssertTrue(emptyConsistency.isAvailable)

        // Unavailable snapshot fails closed
        let unavailableSummary = FlintHistoryAggregator.summarize(
            .init(events: [], historyStart: nil, availability: .unavailable),
            activeSessionID: nil, now: now, calendar: calendar
        )
        let unavailableConsistency = FlintFocusConsistency(summary: unavailableSummary)
        XCTAssertFalse(unavailableConsistency.isAvailable)
        XCTAssertEqual(unavailableConsistency.observedDays, 0)
        XCTAssertEqual(unavailableConsistency.activeDays, 0)
        XCTAssertNil(unavailableConsistency.firstObservedDay)
    }

    // MARK: - QA Regression F5 #1: Non-finite focusedSeconds guard parity

    func testNonFiniteFocusedSecondsDoNotCreditActiveDays() {
        let day1 = date("2026-10-26T00:00:00Z")
        let day2 = date("2026-10-27T00:00:00Z")
        let day3 = date("2026-10-28T00:00:00Z")
        let summary = FlintHistorySummary(
            availability: .value,
            sessions: [],
            days: [
                FlintHistoryDay(start: day1, focusedSeconds: .nan),
                FlintHistoryDay(start: day2, focusedSeconds: .infinity),
                FlintHistoryDay(start: day3, focusedSeconds: 45),
            ],
            streak: 0
        )
        let consistency = FlintFocusConsistency(summary: summary)
        XCTAssertEqual(consistency.observedDays, 3)
        XCTAssertEqual(consistency.activeDays, 1)
    }
}
