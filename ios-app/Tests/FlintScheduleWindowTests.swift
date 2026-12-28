import XCTest
@testable import FlintCore

final class FlintScheduleWindowTests: XCTestCase {
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func calendar(_ zone: String = "UTC") -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: zone)!
        return result
    }

    func testOvernightTailBelongsToSelectedStartWeekdayAndEndsExclusively() throws {
        let schedule = FlintSchedule(daysOfWeek: [2], startHour: 22, endHour: 7)
        let now = date("2026-10-27T02:00:00Z") // Tuesday, Monday's overnight tail
        let windows = try XCTUnwrap(FlintScheduleWindow.resolve(schedule, at: now, calendar: calendar()))
        XCTAssertEqual(windows.current?.start, date("2026-10-26T22:00:00Z"))
        XCTAssertEqual(windows.current?.end, date("2026-10-27T07:00:00Z"))
        XCTAssertEqual(windows.next?.start, date("2026-11-02T22:00:00Z"))
        XCTAssertNil(FlintScheduleWindow.resolve(schedule, at: date("2026-10-27T07:00:00Z"),
                                                calendar: calendar())?.current)
    }

    // ADR-012 §9: missing endpoint shifts by the gap, ambiguous start is earlier/end later.
    func testADR012DSTMissingEndpointMovesByGapAndRepeatedEndUsesLaterInstant() throws {
        let zone = calendar("America/New_York")
        let spring = FlintSchedule(startHour: 1, endHour: 2, endMinute: 30)
        let first = try XCTUnwrap(FlintScheduleWindow.resolve(spring,
            at: date("2026-03-08T06:15:00Z"), calendar: zone))
        XCTAssertEqual(first.current?.end, date("2026-03-08T07:30:00Z"))
        let fall = FlintSchedule(startHour: 0, endHour: 1, endMinute: 30)
        let second = try XCTUnwrap(FlintScheduleWindow.resolve(fall,
            at: date("2026-11-01T05:45:00Z"), calendar: zone))
        XCTAssertEqual(second.current?.end, date("2026-11-01T06:30:00Z"))
    }

    func testInvalidScheduleIsUnavailable() {
        XCTAssertNil(FlintScheduleWindow.resolve(FlintSchedule(startHour: 25, endHour: 7),
                                                at: Date(), calendar: calendar()))
    }

    func testMidnightDSTNeverMovesTheWindowToTheWrongDay() throws {
        let zone = calendar("America/Santiago")
        let now = date("2026-09-06T04:30:00Z") // 01:30 after the missing local midnight
        let schedule = FlintSchedule(startHour: 0, endHour: 3)
        let result = try XCTUnwrap(FlintScheduleWindow.resolve(schedule, at: now, calendar: zone))
        XCTAssertEqual(result.current?.start, date("2026-09-06T04:00:00Z"))
        XCTAssertEqual(result.current?.end, date("2026-09-06T06:00:00Z"))
        XCTAssertEqual(result.next?.start, date("2026-09-07T03:00:00Z"))
        XCTAssertEqual(result.next?.end, date("2026-09-07T06:00:00Z"))
    }

    func testSpringForwardCollapsedWindowDoesNotDisableOtherDaysInTenDaySpan() throws {
        let zone = calendar("America/New_York")
        for schedule in [
            FlintSchedule(startHour: 2, startMinute: 0, endHour: 3, endMinute: 0),
            FlintSchedule(startHour: 2, startMinute: 30, endHour: 3, endMinute: 15)
        ] {
            // Normal weekday 5 days before 2026-03-08 spring-forward must stay active.
            let weekdayNow = date("2026-03-03T07:45:00Z") // 02:45 EST
            let weekdayResult = try XCTUnwrap(
                FlintScheduleWindow.resolve(schedule, at: weekdayNow, calendar: zone),
                "collapsed spring-forward day must not return nil for normal weekdays"
            )
            XCTAssertNotNil(weekdayResult.current)
            XCTAssertFalse(weekdayResult.upcoming.contains { zone.component(.day, from: $0.start) == 8 })
            XCTAssertTrue(weekdayResult.upcoming.contains { zone.component(.day, from: $0.start) == 9 })

            // On 2026-03-08 itself, the collapsed window is skipped cleanly and Monday still previews.
            let dstDayNow = date("2026-03-08T07:10:00Z") // 03:10 EDT
            let dstDayResult = try XCTUnwrap(FlintScheduleWindow.resolve(schedule, at: dstDayNow, calendar: zone))
            XCTAssertNil(dstDayResult.current)
            XCTAssertEqual(dstDayResult.next.map { zone.component(.day, from: $0.start) }, 9)
        }
    }

    func testMidnightDSTOvernightScheduleAndDailyLimitEndAtNextMidnight() throws {
        let zone = calendar("America/Santiago")
        let overnight = FlintSchedule(startHour: 23, startMinute: 0, endHour: 0, endMinute: 30)
        let duringOvernight = date("2026-09-07T02:30:00Z") // 23:30 CLST on 2026-09-06
        let resolved = try XCTUnwrap(FlintScheduleWindow.resolve(overnight, at: duringOvernight, calendar: zone))
        XCTAssertEqual(resolved.current?.start, date("2026-09-07T02:00:00Z"))
        XCTAssertEqual(resolved.current?.end, date("2026-09-07T03:30:00Z"))

        let limit = FlintLimitRule(id: "santiago-limit", name: "Limit", thresholdMinutes: 30,
            protection: .init(timeZoneID: "America/Santiago"))
        let open = FlintOpenLimitRule(id: "santiago-open", name: "Open", opensAllowed: 3,
            protection: .init(timeZoneID: "America/Santiago"))
        let dstDay = date("2026-09-06T04:30:00Z")
        for window in [limit.templateOccurrence(at: dstDay), open.templateOccurrence(at: dstDay)] {
            let occurrence = try XCTUnwrap(window)
            XCTAssertEqual(occurrence.start, date("2026-09-06T04:00:00Z"))
            XCTAssertEqual(occurrence.end, date("2026-09-07T03:00:00Z"),
                "daily limits must end at next local midnight (00:00), not 01:00")
        }
    }
}
