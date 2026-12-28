import XCTest
@testable import FlintCore
@testable import Flint

final class FlintScheduleWeekTests: XCTestCase {
    private func sample(_ rules: [FlintScheduleRule], at date: String = "2026-12-28T08:00:00Z",
                        zone: String = "UTC", locale: Locale = Locale(identifier: "en_GB")) throws -> ScheduleWeek {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: date))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return ScheduleWeek(rules: rules, timeline: .init(rules: rules, at: now, calendar: calendar), locale: locale)
    }

    private func rule(_ id: String, from start: Int, to end: Int, days: Set<Int> = [2],
                      zone: String = "UTC") -> FlintScheduleRule {
        .init(id: id, name: id, schedule: .init(daysOfWeek: days, startHour: start, endHour: end),
              protection: .init(timeZoneID: zone))
    }

    func testTouchingBoundariesAreNotOverlapAndTripleOverlapIsNotCountedTwice() throws {
        let rules = [rule("reading", from: 8, to: 14), rule("desk", from: 9, to: 11),
                     rule("meeting", from: 10, to: 13), rule("end", from: 14, to: 15)]
        for list in [rules, Array(rules.reversed())] {
            let plan = try sample(list)
            XCTAssertEqual(plan.days.count, 7)
            XCTAssertEqual(plan.scheduledDays, 1)
            XCTAssertEqual(plan.overlapDays, 1)
            let day = try XCTUnwrap(plan.days.first)
            XCTAssertEqual(day.entries.map(\.name), ["reading", "desk", "meeting", "end"])
            XCTAssertEqual(day.entries.map(\.overlaps), [true, true, true, false])
            XCTAssertEqual(day.periods.map(\.overlapping), [false, true, false])
            XCTAssertEqual(day.periods.map(\.window.duration), [3_600, 14_400, 7_200])
            XCTAssertEqual(day.overlapTimes, ["09:00 – 13:00"])
        }
        let after = try sample(rules, at: "2026-12-28T13:00:00Z")
        XCTAssertEqual(after.overlapDays, 0)
        XCTAssertEqual(after.days.first?.entries.map(\.name), ["reading", "end"])
        XCTAssertEqual(after.days.first?.periods.first?.window.duration, 7_200)
    }

    func testOvernightCarryAndMidnightEndUseLocalDayNotStartWeekday() throws {
        let rules = [rule("overnight", from: 22, to: 10, days: [1, 2]),
                     rule("late", from: 23, to: 0), rule("early", from: 6, to: 9, days: [3])]
        let plan = try sample(rules)
        let today = plan.days[0]
        XCTAssertEqual(today.entries.map(\.time), ["Until 10:00 · from yesterday", "22:00 – 10:00 next day", "23:00 – midnight"])
        XCTAssertEqual(today.periods.first?.window.duration, 7_200)
        XCTAssertEqual(today.overlapTimes, ["23:00 – midnight"])
        XCTAssertEqual(plan.days[1].entries.map(\.name), ["overnight", "early"])
        XCTAssertEqual(plan.days[1].overlapTimes, ["06:00 – 09:00"])
        XCTAssertEqual(plan.scheduledDays, 3)
        XCTAssertEqual(plan.days[6].entries.map(\.name), ["overnight"])
    }

    func testDatedWindowAppearsOnceAndDisabledExpiredOrOutsideHorizonStayOut() throws {
        let base = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-28T08:00:00Z"))
        func once(_ id: String, offset: TimeInterval) -> FlintScheduleRule {
            var draft = rule(id, from: 10, to: 15, days: [])
            draft.oneShot = .init(start: base.addingTimeInterval(offset), end: base.addingTimeInterval(offset + 3_600))
            return draft
        }
        var disabled = rule("off", from: 10, to: 15, days: [])
        disabled.enabled = false
        let plan = try sample([once("done", offset: -3_600), disabled, once("reading", offset: 5_400),
                               once("outside", offset: 7 * 86_400 - 8 * 3_600)])
        let all = plan.days.flatMap(\.entries)
        XCTAssertEqual(all.map(\.name), ["reading"])
        XCTAssertTrue(try XCTUnwrap(all.first).once)
        XCTAssertEqual(plan.overlapDays, 0)
    }

    func testSavedZoneConvertedToDeviceDateAndSpringDaysAreNotFixedLength() throws {
        let travelling = rule("work", from: 1, to: 2, days: [3])
        let week = try sample([travelling], zone: "America/New_York")
        XCTAssertEqual(week.days[0].entries.first?.time, "20:00 – 21:00")
        XCTAssertEqual(week.days[1].entries.count, 0)
        let zone = "America/New_York"
        let spring = try sample([rule("early", from: 0, to: 4, days: [], zone: zone)],
                                at: "2026-03-08T05:00:00Z", zone: zone)
        XCTAssertEqual(spring.days[0].window.duration, 23 * 3_600)
        XCTAssertEqual(spring.days[0].periods.first?.window.duration, 3 * 3_600)
        XCTAssertEqual(spring.days.count, 7)
        XCTAssertEqual(spring.days[0].window.end, spring.days[1].window.start)
        let autumn = try sample([rule("early", from: 0, to: 4, days: [], zone: zone)],
                                at: "2026-11-01T04:00:00Z", zone: zone)
        XCTAssertEqual(autumn.days[0].window.duration, 25 * 3_600)
        XCTAssertEqual(autumn.days[0].periods.first?.window.duration, 5 * 3_600)
        XCTAssertEqual(autumn.days[0].ticks[1], 13.0 / 25, accuracy: 0.0001)
        XCTAssertEqual(autumn.days[6].window.duration, 24 * 3_600)
    }

    func testCorruptAndDuplicateRulesAreReportedWithoutBorrowingAnotherRulesWindow() throws {
        let plan = try sample([rule("bad", from: 50, to: 17), rule("A", from: 9, to: 10),
                               rule("lost", from: 11, to: 14, zone: "Invalid/Location"),
                               rule("A", from: 10, to: 11), rule("B", from: 12, to: 13)])
        XCTAssertEqual(plan.days.flatMap(\.entries).map(\.name), ["B"])
        XCTAssertEqual(plan.unresolved, ["bad", "A", "lost"])
        XCTAssertEqual(plan.overlapDays, 0)
    }

    func testDisabledScheduleWithInvalidTimeZoneIsNotFlaggedUnresolved() throws {
        var disabledInvalidZone = rule("off-zone", from: 11, to: 14, zone: "Invalid/Location")
        disabledInvalidZone.enabled = false
        let healthy = rule("work", from: 9, to: 10)
        let plan = try sample([disabledInvalidZone, healthy])
        XCTAssertEqual(plan.days.flatMap(\.entries).map(\.name), ["work"])
        XCTAssertTrue(plan.unresolved.isEmpty)
    }

    func testTwoDatedAppointmentsInRepeatedHourHaveDistinctTimeZoneLabels() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T05:15:00Z"))
        var first = rule("first", from: 1, to: 2)
        first.oneShot = .init(start: date, end: date.addingTimeInterval(1_800))
        var second = rule("second", from: 1, to: 2)
        second.oneShot = .init(start: date.addingTimeInterval(3_600), end: date.addingTimeInterval(5_400))
        let plan = try sample([second, first], at: "2026-11-01T04:00:00Z", zone: "America/New_York")
        let entries = plan.days.flatMap(\.entries)
        XCTAssertEqual(entries.map(\.name), ["first", "second"])
        XCTAssertEqual(Set(entries.map(\.time)).count, 2)
        XCTAssertEqual(plan.overlapDays, 0)
    }

    func testPendingChangeKeepsOnlyCommittedWindowAndLeavesRuleUntouched() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var saved = h.install(h.schedule(tier: .hardcore))
        let window = try XCTUnwrap(saved.protection?.occurrence)
        saved.protection?.queuedChange = .init(action: .turnOff, baseRevision: 1, window: window,
                                              snapshot: nil, fingerprint: "test-queue")
        let before = saved
        let timeline = ScheduleTimeline(rules: [saved], at: h.now, calendar: h.clock.calendar(), clock: h.clock)
        let week = ScheduleWeek(rules: [saved], timeline: timeline)
        XCTAssertEqual(week.pending.count, 1)
        XCTAssertEqual(week.days.flatMap(\.entries).count, 1)
        XCTAssertEqual(week.days[0].periods.first?.window.end, window.end)
        XCTAssertEqual(saved, before)
    }

    func testScheduleWeekLocalizesHeadingEntriesAndOverlapsAcross12HourAnd24HourLocales() throws {
        let rules = [
            rule("overnight", from: 22, to: 10, days: [1, 2]),
            rule("reading", from: 8, to: 14),
            rule("desk", from: 9, to: 17),
            rule("late", from: 23, to: 0),
        ]

        let us = Locale(identifier: "en_US")
        let planUS = try sample(rules, locale: us)
        let todayUS = try XCTUnwrap(planUS.days.first)
        XCTAssertEqual(planUS.startingAt, "8:00 AM")
        XCTAssertEqual(
            todayUS.entries.map(\.time),
            [
                "Until 10:00 AM · from yesterday",
                "8:00 AM – 2:00 PM",
                "9:00 AM – 5:00 PM",
                "10:00 PM – 10:00 AM next day",
                "11:00 PM – midnight",
            ]
        )
        XCTAssertEqual(todayUS.overlapTimes, ["8:00 AM – 2:00 PM", "11:00 PM – midnight"])
        XCTAssertEqual(
            ScheduleDayBarMetrics.axisLabels(for: us),
            ScheduleDayAxisLabels(start: "12 AM", midday: "12 PM", end: "12 AM")
        )

        for id in ["en_GB", "fr_FR", "en_US@hours=h23"] {
            let locale = Locale(identifier: id)
            let plan24 = try sample(rules, locale: locale)
            let today24 = try XCTUnwrap(plan24.days.first)
            XCTAssertEqual(plan24.startingAt, "08:00", id)
            XCTAssertEqual(
                today24.entries.map(\.time),
                [
                    "Until 10:00 · from yesterday",
                    "08:00 – 14:00",
                    "09:00 – 17:00",
                    "22:00 – 10:00 next day",
                    "23:00 – midnight",
                ],
                id
            )
            XCTAssertEqual(today24.overlapTimes, ["08:00 – 14:00", "23:00 – midnight"], id)
            XCTAssertEqual(
                ScheduleDayBarMetrics.axisLabels(for: locale),
                ScheduleDayAxisLabels(start: "00:00", midday: "12:00", end: "24:00"),
                id
            )
        }

        // Repeated DST hour in 12h locale still distinguishes EDT vs EST.
        let dstDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T05:15:00Z"))
        var first = rule("first", from: 1, to: 2)
        first.oneShot = .init(start: dstDate, end: dstDate.addingTimeInterval(1_800))
        var second = rule("second", from: 1, to: 2)
        second.oneShot = .init(start: dstDate.addingTimeInterval(3_600), end: dstDate.addingTimeInterval(5_400))
        let dstUS = try sample([second, first], at: "2026-11-01T04:00:00Z", zone: "America/New_York", locale: us)
        let dstEntries = dstUS.days.flatMap(\.entries)
        XCTAssertEqual(dstEntries.map(\.name), ["first", "second"])
        XCTAssertEqual(Set(dstEntries.map(\.time)).count, 2)
        XCTAssertTrue(dstEntries.allSatisfy { $0.time.contains("1:15 AM") && $0.time.contains("1:45 AM") })
    }
}
