import XCTest
@testable import FlintCore
@testable import Flint

final class FlintScheduleDisplayTests: XCTestCase {
    private func date(_ text: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: text))
    }

    func testDailyIsVisiblySelectedButClearingEveryDayCannotSilentlyBecomeDaily() {
        let all = Set(1...7)
        XCTAssertEqual(ScheduleDraftDays.editing([]), all)
        XCTAssertEqual(ScheduleDraftDays.editing(all), all)
        XCTAssertEqual(ScheduleDraftDays.stored(all, original: []), [])
        XCTAssertEqual(ScheduleDraftDays.stored(all, original: all), all)
        XCTAssertEqual(ScheduleDraftDays.stored(all, original: nil), [])
        XCTAssertNil(ScheduleDraftDays.stored([], original: [3]))
        XCTAssertNil(ScheduleDraftDays.stored([0], original: nil))
        XCTAssertTrue(ScheduleDraftDays.editing([0, 8]).isEmpty)
        XCTAssertEqual(ScheduleDraftDays.stored([7, 1], original: []), [1, 7])
        XCTAssertEqual(ScheduleDraftDays.summary([7, 1]), "Weekends")
        XCTAssertEqual(ScheduleDraftDays.summary(Set(2...6)), "Weekdays")
    }

    func testDraftHoursRoundTripEveryMinuteWithoutADeviceDateOrZone() {
        for value in 0..<1_440 {
            let time = ScheduleDraftTime.value(hour: value / 60, minute: value % 60)
            XCTAssertEqual(ScheduleDraftTime.minutes(time), value)
        }
        XCTAssertEqual(ScheduleDraftTime.label(ScheduleDraftTime.value(hour: 0, minute: 4)), "00:04")
        XCTAssertEqual(ScheduleDraftTime.label(ScheduleDraftTime.value(hour: 23, minute: 59)), "23:59")
    }

    func testOvernightDraftNeverMovesTheEndOntoAStartDayWithAMissingHour() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let window = try XCTUnwrap(FlintOneShotSchedule.window(
            year: 2026, month: 3, day: 8, startMinute: 21 * 60, endMinute: 150, zone: calendar.timeZone
        ))
        let start = ScheduleDraftTime.value(of: window.start, in: calendar)
        let end = ScheduleDraftTime.value(of: window.end, in: calendar)
        XCTAssertEqual(ScheduleDraftTime.label(start), "21:00")
        XCTAssertEqual(ScheduleDraftTime.label(end), "02:30")
        XCTAssertEqual(FlintOneShotSchedule.window(year: 2026, month: 3, day: 8,
            startMinute: ScheduleDraftTime.minutes(start), endMinute: ScheduleDraftTime.minutes(end),
            zone: calendar.timeZone), window)
    }

    func testEveryOverlappingRuleHasItsOwnEndAndProgressRegardlessOfListOrder() throws {
        let now = try date("2026-12-28T12:00:00Z")
        let reading = FlintScheduleRule(id: "read", name: "Reading",
            schedule: .init(startHour: 9, endHour: 15), protection: .init(timeZoneID: "UTC"))
        let lunch = FlintScheduleRule(id: "lunch", name: "Lunch",
            schedule: .init(startHour: 11, endHour: 13), protection: .init(timeZoneID: "UTC"))
        let disabled = FlintScheduleRule(id: "off", name: "Off",
            schedule: .init(startHour: 11, endHour: 14), enabled: false, protection: .init(timeZoneID: "UTC"))
        for rules in [[reading, lunch, disabled], [disabled, lunch, reading]] {
            let timeline = ScheduleTimeline(rules: rules, at: now)
            XCTAssertEqual(timeline[reading]?.current?.end, now.addingTimeInterval(10_800))
            XCTAssertEqual(timeline[lunch]?.current?.end, now.addingTimeInterval(3_600))
            XCTAssertNil(timeline[disabled]?.current)
            XCTAssertEqual(timeline.deadlines, [now.addingTimeInterval(3_600), now.addingTimeInterval(10_800)])
            XCTAssertEqual(timeline.progress(for: reading, at: now), 0.5, accuracy: 0.001)
            XCTAssertEqual(timeline.progress(for: lunch, at: now.addingTimeInterval(3_600)), 1)
            XCTAssertFalse(timeline.needsRefresh(at: now.addingTimeInterval(2)))
            XCTAssertTrue(timeline.needsRefresh(at: now.addingTimeInterval(3_600)))
        }
    }

    func testNextTodayUsesPhoneDayAndSortsSavedZonesAndDatedWindowsByInstant() throws {
        var display = Calendar(identifier: .gregorian)
        display.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try date("2026-12-28T20:00:00Z")
        let evening = FlintScheduleRule(id: "pm", name: "Evening",
            schedule: .init(daysOfWeek: [3], startHour: 1, endHour: 2), protection: .init(timeZoneID: "UTC"))
        let tomorrow = FlintScheduleRule(id: "later", name: "Next day",
            schedule: .init(startHour: 5, endHour: 6), protection: .init(timeZoneID: "UTC"))
        let once = FlintScheduleRule(id: "once", name: "Appointment", schedule: .init(startHour: 6, endHour: 12),
            oneShot: .init(start: now.addingTimeInterval(1_800), end: now.addingTimeInterval(3_600)))
        let rules = [tomorrow, evening, once]
        let timeline = ScheduleTimeline(rules: rules, at: now, calendar: display)
        XCTAssertEqual(timeline.upcomingToday(in: rules).map(\.id), ["once", "pm"])
        XCTAssertEqual(timeline[evening]?.next?.start, try date("2026-12-29T01:00:00Z"))
        XCTAssertEqual(timeline[once]?.upcoming.count, 1)
        XCTAssertTrue(once.displaySchedule(at: now.addingTimeInterval(4_000)).finished)
        XCTAssertTrue(once.displaySchedule(at: now.addingTimeInterval(4_000)).upcoming.isEmpty)
    }

    func testDisplayDefersSuccessorWhenAChangeIsQueuedAndRespectsTrustedClock() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var saved = h.install(h.schedule(tier: .hardcore))
        let frozen = try XCTUnwrap(saved.protection?.occurrence)
        let jump = h.now.addingTimeInterval(6 * 3_600)
        let schedule = saved.displaySchedule(at: jump, clock: h.clock)
        XCTAssertEqual(schedule.current?.end, jump.addingTimeInterval(5 * 3_600))
        XCTAssertEqual(schedule.next?.start, jump.addingTimeInterval(21 * 3_600))
        saved.protection?.queuedChange = .init(action: .turnOff, baseRevision: 1, window: frozen,
                                              snapshot: nil, fingerprint: "fixture")
        let queued = saved.displaySchedule(at: jump, clock: h.clock)
        XCTAssertEqual(queued.current, schedule.current)
        XCTAssertNil(queued.next)
        h.advance(24 * 3_600)
        let late = saved.displaySchedule(at: h.now, clock: h.clock)
        XCTAssertNil(late.current)
        XCTAssertTrue(late.upcoming.isEmpty)
    }

    func testRepeatedHourKeepsItsLaterEndAndProgressUsesRealElapsedSeconds() throws {
        let rule = FlintScheduleRule(name: "Reading", schedule: .init(startHour: 0, endHour: 1, endMinute: 30),
                                     protection: .init(timeZoneID: "America/New_York"))
        let date = try date("2026-11-01T05:45:00Z")
        let timeline = ScheduleTimeline(rules: [rule], at: date)
        XCTAssertEqual(timeline[rule]?.current?.end, date.addingTimeInterval(2_700))
        XCTAssertEqual(timeline.progress(for: rule, at: date), 0.7, accuracy: 0.001)
        XCTAssertNil(rule.displaySchedule(at: date.addingTimeInterval(2_700)).current)
    }

    func testTravelDoesNotMoveAnActiveRecurringRuleOrItsEndToThePhoneZone() throws {
        let device = Calendar.current
        let noon = try XCTUnwrap(device.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        let offset = device.timeZone.secondsFromGMT(for: noon)
        let saved = try XCTUnwrap(TimeZone(secondsFromGMT: offset + (offset > 0 ? -6 : 6) * 3_600))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = saved
        let hour = calendar.component(.hour, from: noon)
        let rule = FlintScheduleRule(name: "Reading", schedule: .init(startHour: hour - 1, endHour: hour + 1),
                                     protection: .init(timeZoneID: saved.identifier))
        let end = noon.addingTimeInterval(3600)
        XCTAssertEqual(rule.currentOccurrence(at: noon)?.end, end)
        XCTAssertEqual(FlintTodaySchedule.current(in: [rule], at: noon)?.id, rule.id)
        XCTAssertEqual(rule.endsAtToday(now: noon), end)
        XCTAssertEqual(FlintExpiryRefreshSchedule.scheduleDeadlines(in: [rule], at: noon), [end])
        XCTAssertNil(FlintTodaySchedule.current(in: [rule], at: end))
    }

    func testActiveCardUsesProtectedWindowInsteadOfRecalculatingFromEditedHours() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var rule = h.schedule(tier: .hardcore)
        let end = h.now.addingTimeInterval(63)
        rule.schedule = .init(startHour: 22, endHour: 23)
        rule.protection?.occurrence = .init(start: h.now.addingTimeInterval(-600), end: end)
        XCTAssertEqual(FlintTodaySchedule.current(in: [rule], at: h.now, clock: h.clock)?.id, rule.id)
        XCTAssertEqual(rule.endsAtToday(now: h.now, clock: h.clock), end)
        XCTAssertNil(FlintTodaySchedule.current(in: [rule], at: end, clock: h.clock))
    }

    func testPendingWeeklyStartTriggersARefreshWithoutOpeningAnotherScreen() throws {
        let now = try date("2026-12-28T09:30:00Z")
        let rule = FlintScheduleRule(name: "Reading", schedule: .init(daysOfWeek: [2], startHour: 10, endHour: 11),
                                     protection: .init(timeZoneID: "UTC"))
        XCTAssertEqual(FlintExpiryRefreshSchedule.scheduleDeadlines(in: [rule], at: now),
                       [try date("2026-12-28T10:00:00Z")])
    }
}
