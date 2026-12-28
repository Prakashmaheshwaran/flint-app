import FamilyControls
import SwiftUI
import UIKit
import XCTest
@testable import FlintCore
@testable import Flint

/// Regression tests for back-to-back schedule handover clarity (`ScheduleWeek`, `ScheduleWeekView`)
/// and monotonic Core handoff invariants (`FlintRuleMonitor`, `FlintRuleReloadEnvironment`,
/// `FlintRemovalGuardReconciler`). Uses synthetic fixtures only — no live storage, permissions,
/// simulator launch, or device claims.
final class FlintScheduleHandoverTests: XCTestCase {

    // MARK: - Helpers

    private final class EmptySessionStore: FlintSessionStateStoring {
        var defaults: UserDefaults?
        func loadActiveSession() -> FlintActiveSession? { nil }
        func hasActiveSessionRecord() -> Bool { false }
        func saveActiveSession(_ session: FlintActiveSession) {}
        func clearActiveSession() {}
        func saveSelection(_ selection: FamilyActivitySelection) {}
        func loadSelection() -> FamilyActivitySelection? { nil }
        func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {}
        func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { nil }
        func clearSessionSelection() {}
    }

    private func makeRule(
        id: String,
        name: String,
        days: Set<Int> = [],
        startHour: Int,
        startMinute: Int = 0,
        endHour: Int,
        endMinute: Int = 0,
        tier: BreakLevel = .hardcore,
        timeZoneID: String = "UTC"
    ) -> FlintScheduleRule {
        FlintScheduleRule(
            id: id,
            name: name,
            schedule: FlintSchedule(
                daysOfWeek: days,
                startHour: startHour,
                startMinute: startMinute,
                endHour: endHour,
                endMinute: endMinute
            ),
            breakLevel: tier,
            allowListMode: true,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: timeZoneID)
        )
    }

    private func installRules(
        _ rules: [FlintScheduleRule],
        in harness: RuleHarness,
        clock: FlintClock? = nil,
        captureHardcoreGuard: Bool = false,
        hardcoreGeneration: UUID? = nil,
        monitoredIDs: Set<String>? = nil
    ) -> [FlintScheduleRule] {
        let activeClock = clock ?? harness.clock
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: harness.environment))
        let prepared = rules.map { rule -> FlintScheduleRule in
            var copy = rule
            let occ = copy.templateOccurrence(at: activeClock.now())
            copy.protection?.occurrence = occ
            if captureHardcoreGuard && occ != nil && copy.breakLevel == .hardcore {
                copy.protection?.removalGuard = true
                copy.protection?.hardcoreGeneration = hardcoreGeneration
            }
            FlintRuleOccurrenceClock.observe(&copy, clock: activeClock)
            return copy
        }
        XCTAssertTrue(FlintDesiredRules.save(prepared, key: .schedules, to: harness.defaults))
        let allowed = monitoredIDs ?? Set(prepared.map(\.id))
        for rule in prepared where allowed.contains(rule.id) {
            harness.center.held[.init(rule.activityName)] = rule.registration(clock: activeClock)
        }
        return prepared
    }

    private func calendar(timeZoneID: String) throws -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: timeZoneID))
        return cal
    }

    // MARK: - HND-U01: Normal order intervalDidEnd(A) -> intervalDidStart(B) + unmonitored sibling guard

    func testHNDU01EndThenStartShieldsIncomingBeforeClearingOutgoingAndRespectsObservedMonitorGuard() throws {
        // Order 1: both observed & armed. intervalDidEnd(A) at 17:00, then intervalDidStart(B).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T16:00:00Z"))
            let work = makeRule(id: "work", name: "Work", startHour: 9, endHour: 17)
            let evening = makeRule(id: "evening", name: "Evening", startHour: 17, endHour: 22)
            let installed = installRules([work, evening], in: h)

            var events: [String] = []
            var env = h.environment
            env.applyRuleShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
            env.clearStore = { store in events.append("clear:\(store)") }

            h.advance(3_600) // 17:00:00Z
            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: installed[0].activityName))
            XCTAssertEqual(events, ["apply:evening", "clear:flint.work"],
                           "intervalDidEnd(A) must shield B before clearing A")

            let afterEnd = h.load(FlintScheduleRule.self)
            XCTAssertNil(afterEnd.first(where: { $0.id == "work" })?.protection?.occurrence)
            XCTAssertNotNil(afterEnd.first(where: { $0.id == "evening" })?.protection?.occurrence)

            // Follow-up intervalDidStart(B) keeps B shielded without clearing anything.
            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.start, activity: installed[1].activityName))
            XCTAssertEqual(events.filter { $0.hasPrefix("clear:") }, ["clear:flint.work"])
            XCTAssertEqual(events.last, "apply:evening")
        }

        // P1-6 invariant preserved: unmonitored sibling B must not be falsely armed during A's end.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T16:00:00Z"))
            let work = makeRule(id: "work", name: "Work", startHour: 9, endHour: 17)
            let evening = makeRule(id: "evening", name: "Evening", startHour: 17, endHour: 22)
            let installed = installRules([work, evening], in: h, monitoredIDs: ["work"])

            h.advance(3_600) // 17:00:00Z
            XCTAssertTrue(FlintRuleMonitor(environment: h.environment).handle(.end, activity: installed[0].activityName))
            XCTAssertTrue(h.appliedSchedules.isEmpty, "Unmonitored incoming schedule must not be shielded")
            XCTAssertEqual(h.cleared, ["flint.work"])
        }
    }

    // MARK: - HND-U02: Out-of-order intervalDidStart(B) -> delayed intervalDidEnd(A)

    func testHNDU02OutOfOrderStartThenDelayedEndNeverClearsIncomingScheduleOrOccurrence() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T16:00:00Z"))
        let work = makeRule(id: "work", name: "Work", startHour: 9, endHour: 17)
        let evening = makeRule(id: "evening", name: "Evening", startHour: 17, endHour: 22)
        let installed = installRules([work, evening], in: h)

        var events: [String] = []
        var env = h.environment
        env.applyRuleShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
        env.clearStore = { store in events.append("clear:\(store)") }

        // Out-of-order: intervalDidStart(B) arrives first at 17:00:00.
        h.advance(3_600) // 17:00:00Z
        XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.start, activity: installed[1].activityName))
        XCTAssertEqual(events, ["apply:evening", "clear:flint.work"],
                       "intervalDidStart(B) must shield B before retiring A")

        let occurrenceAfterStart = try XCTUnwrap(
            h.load(FlintScheduleRule.self).first(where: { $0.id == "evening" })?.protection?.occurrence
        )

        // Delayed intervalDidEnd(A) arrives 5 seconds later at 17:00:05.
        h.advance(5)
        let eventCountBeforeDelayedEnd = events.count
        XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: installed[0].activityName))

        XCTAssertFalse(events.contains("clear:flint.evening"),
                       "Delayed intervalDidEnd(A) must never clear incoming schedule B")
        XCTAssertEqual(events.count, eventCountBeforeDelayedEnd,
                       "Delayed intervalDidEnd(A) after B already retired A must be a clean no-op")
        let loaded = h.load(FlintScheduleRule.self)
        XCTAssertEqual(loaded.first(where: { $0.id == "evening" })?.protection?.occurrence, occurrenceAfterStart)
        XCTAssertNil(loaded.first(where: { $0.id == "work" })?.protection?.occurrence)
        XCTAssertNil(h.reports["ruleTime.schedules"], "Delayed end must not log spurious prematureEnd")
    }

    // MARK: - HND-U03: Hardcore Removal Guard continuity across both callback orders

    func testHNDU03HardcoreRemovalGuardStaysContinuouslyArmedAcrossBothCallbackOrders() throws {
        for outOfOrder in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T16:00:00Z"))
            _ = try h.ledger.read().get()

            let preference = FlintRemovalGuardPreference.Store(defaults: h.defaults, key: FlintRemovalGuardPreference.key)
            let expectedConsentID = UUID()
            try preference.save(.init(
                enabled: true,
                disclosedAt: h.now,
                disclosureVersion: 1,
                consentID: expectedConsentID
            ))
            let consentID = try XCTUnwrap(FlintRemovalGuardSettings.hardcoreGeneration(h.defaults))
            XCTAssertEqual(consentID, expectedConsentID)

            let work = makeRule(id: "work", name: "Work", startHour: 9, endHour: 17, tier: .hardcore)
            let evening = makeRule(id: "evening", name: "Evening", startHour: 17, endHour: 22, tier: .hardcore)
            let installed = installRules(
                [work, evening],
                in: h,
                captureHardcoreGuard: true,
                hardcoreGeneration: consentID
            )

            let sessionStore = EmptySessionStore()
            sessionStore.defaults = h.defaults
            var guardWrites: [Bool?] = []
            var migrated = true

            var ruleEnv = h.environment
            let makeGuardEnv: () -> FlintRemovalGuardReconciler.Environment = {
                FlintRemovalGuardReconciler.Environment(
                    clock: h.clock,
                    withAuthority: { body in
                        FlintRuleStoreLock.withLock(environment: ruleEnv) { body(); return true } ?? false
                    },
                    recoveryGate: { sampleClock in
                        .read(ledger: h.ledger, at: .init(clock: sampleClock))
                    },
                    pendingPassRelease: { false },
                    storageReady: { FlintSleepPair.ready(h.defaults) },
                    inventory: { sampleClock in
                        FlintRemovalGuardInventory.load(environment: ruleEnv, store: sessionStore, clock: sampleClock)
                    },
                    isAuthorized: { true },
                    write: { _, deny in guardWrites.append(deny) },
                    migrationComplete: { migrated },
                    clearLegacy: {},
                    markMigration: { migrated = true },
                    preference: preference
                )
            }
            ruleEnv.reconcileRemovalGuard = {
                _ = FlintRemovalGuardReconciler(environment: makeGuardEnv()).reconcile()
            }

            // Verify Removal Guard is initially denying during Work.
            let initialReport = FlintRemovalGuardReconciler(environment: makeGuardEnv()).reconcile()
            XCTAssertEqual(initialReport.decision, .deny)
            XCTAssertEqual(guardWrites, [true])

            // Advance to exact 17:00 handover and deliver callbacks in chosen order.
            h.advance(3_600)
            let monitor = FlintRuleMonitor(environment: ruleEnv)
            if outOfOrder {
                XCTAssertTrue(monitor.handle(.start, activity: installed[1].activityName))
                h.advance(5)
                XCTAssertTrue(monitor.handle(.end, activity: installed[0].activityName))
            } else {
                XCTAssertTrue(monitor.handle(.end, activity: installed[0].activityName))
                XCTAssertTrue(monitor.handle(.start, activity: installed[1].activityName))
            }

            XCTAssertGreaterThan(guardWrites.count, 1)
            XCTAssertTrue(guardWrites.allSatisfy { $0 == true },
                          "Hardcore Removal Guard must never transiently drop (outOfOrder=\(outOfOrder)): \(guardWrites)")
            let loadedEvening = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == "evening" }))
            XCTAssertEqual(loadedEvening.protection?.removalGuard, true)
            XCTAssertEqual(loadedEvening.protection?.hardcoreGeneration, consentID)
        }
    }

    // MARK: - HND-U04: Overnight 00:00 midnight handoff in both callback orders + ScheduleWeek midnight model

    func testHNDU04MidnightHandoffIsMonotonicInBothOrdersWithZeroPrematureEndAndCleanWeekProjection() throws {
        let nyCal = try calendar(timeZoneID: "America/New_York")
        // Mon 28 Dec 2026 23:00 EST -> Tue 29 Dec 2026 00:00 EST.
        let beforeMidnight = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 23, minute: 0))
        )

        for outOfOrder in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = beforeMidnight
            let nyClock = FlintClock(
                now: { h.now },
                monotonic: { h.monotonic },
                bootSessionID: { h.boot },
                calendar: { nyCal }
            )
            let evening = makeRule(id: "evening", name: "Evening", startHour: 18, endHour: 0, timeZoneID: "America/New_York")
            let sleep = makeRule(id: "sleep", name: "Sleep", startHour: 0, endHour: 7, timeZoneID: "America/New_York")
            let installed = installRules([evening, sleep], in: h, clock: nyClock)

            var events: [String] = []
            var env = h.environment
            env.clock = nyClock
            env.applyRuleShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
            env.clearStore = { store in events.append("clear:\(store)") }

            h.advance(3_600) // 2026-12-29 00:00:00 EST
            let monitor = FlintRuleMonitor(environment: env)
            if outOfOrder {
                XCTAssertTrue(monitor.handle(.start, activity: installed[1].activityName))
                h.advance(5)
                XCTAssertTrue(monitor.handle(.end, activity: installed[0].activityName))
            } else {
                XCTAssertTrue(monitor.handle(.end, activity: installed[0].activityName))
                XCTAssertTrue(monitor.handle(.start, activity: installed[1].activityName))
            }

            XCTAssertEqual(Array(events.prefix(2)), ["apply:sleep", "clear:flint.evening"],
                           "00:00 handoff must shield Sleep before clearing Evening (outOfOrder=\(outOfOrder))")
            XCTAssertFalse(events.contains("clear:flint.sleep"))
            XCTAssertNil(h.reports["ruleTime.schedules"],
                         "00:00 handoff must not produce a spurious prematureEnd failure")
        }

        // Verify ScheduleWeek midnight handover placement (once on incoming day, handsOffAt on outgoing entry).
        let evening = makeRule(id: "evening", name: "Evening", startHour: 18, endHour: 0, timeZoneID: "America/New_York")
        let sleep = makeRule(id: "sleep", name: "Sleep", startHour: 0, endHour: 7, timeZoneID: "America/New_York")
        let mondayMorning = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10, minute: 0))
        )
        let week = ScheduleWeek(
            rules: [evening, sleep],
            timeline: ScheduleTimeline(rules: [evening, sleep], at: mondayMorning, calendar: nyCal),
            locale: Locale(identifier: "en_GB")
        )
        let monday = try XCTUnwrap(week.days.first)
        let tuesday = try XCTUnwrap(week.days.dropFirst().first)

        XCTAssertFalse(monday.hasOverlap)
        XCTAssertFalse(monday.hasHandover, "Midnight handover must not duplicate onto the outgoing day header")
        let mondayEvening = try XCTUnwrap(monday.entries.first(where: { $0.id.rule == "evening" }))
        XCTAssertEqual(mondayEvening.handsOffAt, "midnight")
        XCTAssertEqual(
            ScheduleDayCard.entryAccessibilityValue(for: mondayEvening),
            "Hands off to next schedule at midnight, no gap"
        )

        XCTAssertFalse(tuesday.hasOverlap)
        XCTAssertTrue(tuesday.hasHandover)
        XCTAssertEqual(tuesday.handoverTimes, ["midnight"])
    }

    // MARK: - HND-U05: DST spring-forward touching handover vs. fall-back 1-hour overlap

    func testHNDU05DSTSpringForwardIsTouchingHandoverAndFallBackIsOneHourOverlap() throws {
        let nyCal = try calendar(timeZoneID: "America/New_York")
        let enGB = Locale(identifier: "en_GB")

        // (a) Spring-forward: Sun 8 Mar 2026 in America/New_York.
        // A (00:00-02:30) and B (02:30-05:00) both resolve 02:30 -> 03:30 EDT.
        let springNow = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0, minute: 5))
        )
        let springA = makeRule(id: "spring-a", name: "Late", startHour: 0, endHour: 2, endMinute: 30, timeZoneID: "America/New_York")
        let springB = makeRule(id: "spring-b", name: "Early", startHour: 2, startMinute: 30, endHour: 5, timeZoneID: "America/New_York")
        let springWeek = ScheduleWeek(
            rules: [springA, springB],
            timeline: ScheduleTimeline(rules: [springA, springB], at: springNow, calendar: nyCal),
            locale: enGB
        )
        let springDay = try XCTUnwrap(springWeek.days.first)
        XCTAssertFalse(springDay.hasOverlap)
        XCTAssertTrue(springDay.hasHandover)
        XCTAssertEqual(springDay.handovers.count, 1)
        let springHandover = try XCTUnwrap(springDay.handovers.first)
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: springHandover.at),
                       DateComponents(year: 2026, month: 3, day: 8, hour: 3, minute: 30))
        XCTAssertEqual(nyCal.timeZone.abbreviation(for: springHandover.at), "EDT")
        XCTAssertEqual(springHandover.time, "03:30")

        // (b) Fall-back: Sun 1 Nov 2026 in America/New_York.
        // A (00:00-01:30, repeated .last -> 01:30 EST) and B (01:30-04:00, repeated .first -> 01:30 EDT)
        // form a 1-hour overlap (01:30 EDT - 01:30 EST), NOT a single-instant handover.
        let fallNow = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0, minute: 5))
        )
        let fallA = makeRule(id: "fall-a", name: "Late", startHour: 0, endHour: 1, endMinute: 30, timeZoneID: "America/New_York")
        let fallB = makeRule(id: "fall-b", name: "Early", startHour: 1, startMinute: 30, endHour: 4, timeZoneID: "America/New_York")
        let fallWeek = ScheduleWeek(
            rules: [fallA, fallB],
            timeline: ScheduleTimeline(rules: [fallA, fallB], at: fallNow, calendar: nyCal),
            locale: enGB
        )
        let fallDay = try XCTUnwrap(fallWeek.days.first)
        XCTAssertTrue(fallDay.hasOverlap)
        XCTAssertFalse(fallDay.hasHandover, "Fall-back 1-hour overlap must never be labeled as a single-instant handover")
        let overlapPeriod = try XCTUnwrap(fallDay.periods.first(where: \.overlapping))
        XCTAssertEqual(overlapPeriod.window.duration, 3_600, accuracy: 0.5)
        XCTAssertEqual(fallDay.overlapTimes, ["01:30 EDT – 01:30 EST"])
    }

    // MARK: - HND-U06: Locale formatting (24h / 12h) & entry VoiceOver copy

    func testHNDU06BackToBackFormattingAcross24HourAnd12HourLocalesAndVoiceOverCopy() throws {
        let nyCal = try calendar(timeZoneID: "America/New_York")
        let now = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 8, minute: 0))
        )
        let work = makeRule(id: "work", name: "Work", startHour: 9, endHour: 17, timeZoneID: "America/New_York")
        let evening = makeRule(id: "evening", name: "Evening", startHour: 17, endHour: 22, timeZoneID: "America/New_York")
        let timeline = ScheduleTimeline(rules: [work, evening], at: now, calendar: nyCal)

        let week24 = ScheduleWeek(rules: [work, evening], timeline: timeline, locale: Locale(identifier: "en_GB"))
        let day24 = try XCTUnwrap(week24.days.first)
        XCTAssertFalse(day24.hasOverlap)
        XCTAssertTrue(day24.hasHandover)
        XCTAssertEqual(day24.handoverTimes, ["17:00"])
        let work24 = try XCTUnwrap(day24.entries.first(where: { $0.id.rule == "work" }))
        let evening24 = try XCTUnwrap(day24.entries.first(where: { $0.id.rule == "evening" }))
        XCTAssertEqual(work24.handsOffAt, "17:00")
        XCTAssertNil(evening24.handsOffAt)
        XCTAssertEqual(
            ScheduleDayCard.entryAccessibilityValue(for: work24),
            "Hands off to next schedule at 17:00, no gap"
        )
        XCTAssertEqual(ScheduleDayCard.entryAccessibilityValue(for: evening24), "")

        let week12 = ScheduleWeek(rules: [work, evening], timeline: timeline, locale: Locale(identifier: "en_US"))
        let day12 = try XCTUnwrap(week12.days.first)
        XCTAssertFalse(day12.hasOverlap)
        XCTAssertTrue(day12.hasHandover)
        XCTAssertEqual(day12.handoverTimes, ["5:00 PM"])
        let work12 = try XCTUnwrap(day12.entries.first(where: { $0.id.rule == "work" }))
        let evening12 = try XCTUnwrap(day12.entries.first(where: { $0.id.rule == "evening" }))
        XCTAssertEqual(work12.handsOffAt, "5:00 PM")
        XCTAssertNil(evening12.handsOffAt)
        XCTAssertEqual(
            ScheduleDayCard.entryAccessibilityValue(for: work12),
            "Hands off to next schedule at 5:00 PM, no gap"
        )
    }

    // MARK: - HND-U07: Interior overlap suppresses conflicting handover badge; disjoint overlap + handover coexist

    func testHNDU07OverlapSuppressesInteriorHandoverAndCoexistsWithDisjointHandover() throws {
        let nyCal = try calendar(timeZoneID: "America/New_York")
        let now = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 8, minute: 0))
        )
        let enGB = Locale(identifier: "en_GB")

        // Interior handover suppressed by overlapping C (16:00-18:00).
        let a = makeRule(id: "a", name: "Work", startHour: 9, endHour: 17, timeZoneID: "America/New_York")
        let b = makeRule(id: "b", name: "Evening", startHour: 17, endHour: 22, timeZoneID: "America/New_York")
        let c = makeRule(id: "c", name: "Commute", startHour: 16, endHour: 18, timeZoneID: "America/New_York")
        let overlapWeek = ScheduleWeek(
            rules: [a, b, c],
            timeline: ScheduleTimeline(rules: [a, b, c], at: now, calendar: nyCal),
            locale: enGB
        )
        let overlapDay = try XCTUnwrap(overlapWeek.days.first)
        XCTAssertTrue(overlapDay.hasOverlap)
        XCTAssertFalse(overlapDay.hasHandover, "Interior touching point inside an overlap must not show handover")
        let entryA = try XCTUnwrap(overlapDay.entries.first(where: { $0.id.rule == "a" }))
        XCTAssertTrue(entryA.overlaps)
        XCTAssertNil(entryA.handsOffAt)
        XCTAssertEqual(ScheduleDayCard.entryAccessibilityValue(for: entryA), "Overlaps another schedule")

        // Disjoint overlap (09:00-11:00) + separate back-to-back handover (17:00) coexist cleanly.
        let morningExtra = makeRule(id: "m", name: "Standup", startHour: 9, endHour: 11, timeZoneID: "America/New_York")
        let combinedWeek = ScheduleWeek(
            rules: [a, b, morningExtra],
            timeline: ScheduleTimeline(rules: [a, b, morningExtra], at: now, calendar: nyCal),
            locale: enGB
        )
        let combinedDay = try XCTUnwrap(combinedWeek.days.first)
        XCTAssertTrue(combinedDay.hasOverlap)
        XCTAssertEqual(combinedDay.overlapTimes, ["09:00 – 11:00"])
        XCTAssertTrue(combinedDay.hasHandover)
        XCTAssertEqual(combinedDay.handoverTimes, ["17:00"])
    }

    // MARK: - HND-U08: Skip-exclusion seam (foqos#694 composability)

    func testHNDU08SkippedScheduleNeverClaimsBackToBackHandover() throws {
        let nyCal = try calendar(timeZoneID: "America/New_York")
        let now = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 8, minute: 0))
        )
        let work = makeRule(id: "work", name: "Work", startHour: 9, endHour: 17, timeZoneID: "America/New_York")
        let evening = makeRule(id: "evening", name: "Evening", startHour: 17, endHour: 22, timeZoneID: "America/New_York")
        let timeline = ScheduleTimeline(rules: [work, evening], at: now, calendar: nyCal)
        let enGB = Locale(identifier: "en_GB")

        for skippedID in ["work", "evening"] {
            let week = ScheduleWeek(
                rules: [work, evening],
                timeline: timeline,
                locale: enGB,
                isOccurrenceSkipped: { rule, _ in rule.id == skippedID }
            )
            let day = try XCTUnwrap(week.days.first)
            XCTAssertFalse(day.hasHandover, "Skipping \(skippedID) must suppress handover")
            XCTAssertTrue(day.handovers.isEmpty)
            XCTAssertEqual(day.periods.count, 1, "Skipped occurrence must be excluded from active bar periods")
            for entry in day.entries {
                XCTAssertNil(entry.handsOffAt)
                XCTAssertEqual(entry.isSkipped, entry.id.rule == skippedID)
                XCTAssertEqual(ScheduleDayCard.entryAccessibilityValue(for: entry), "")
            }
        }
    }

    // MARK: - HND-U09: 375pt Default & AX5 Light/Dark layout reflow + bar hiding at AX5

    @MainActor
    func testHNDU09ScheduleDayCardWithHandoverAndOverlapReflowsCleanlyAt375ptAX5() throws {
        let nyCal = try calendar(timeZoneID: "America/New_York")
        let now = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10, minute: 30))
        )
        let work = makeRule(id: "work", name: "Deep work session", startHour: 9, endHour: 17, timeZoneID: "America/New_York")
        let standup = makeRule(id: "standup", name: "Morning standup", startHour: 9, endHour: 11, timeZoneID: "America/New_York")
        let evening = makeRule(id: "evening", name: "Evening wind-down", startHour: 17, endHour: 22, timeZoneID: "America/New_York")

        let handoverOnlyWeek = ScheduleWeek(
            rules: [work, evening],
            timeline: ScheduleTimeline(rules: [work, evening], at: now, calendar: nyCal),
            locale: Locale(identifier: "en_GB")
        )
        let combinedWeek = ScheduleWeek(
            rules: [work, standup, evening],
            timeline: ScheduleTimeline(rules: [work, standup, evening], at: now, calendar: nyCal),
            locale: Locale(identifier: "en_US")
        )

        let handoverDay = try XCTUnwrap(handoverOnlyWeek.days.first)
        let combinedDay = try XCTUnwrap(combinedWeek.days.first)
        XCTAssertTrue(handoverDay.hasHandover && !handoverDay.hasOverlap)
        XCTAssertTrue(combinedDay.hasHandover && combinedDay.hasOverlap)

        XCTAssertTrue(ScheduleDayBarMetrics.showsBar(for: .large))
        XCTAssertFalse(ScheduleDayBarMetrics.showsBar(for: .accessibility5))

        for day in [handoverDay, combinedDay] {
            for scheme in [ColorScheme.light, .dark] {
                let card = ScheduleDayCard(day: day, now: now)
                let regular = measure(card, width: 375, scheme: scheme, size: .large)
                let expanded = measure(card, width: 375, scheme: scheme, size: .accessibility5)

                XCTAssertLessThanOrEqual(regular.width, 375.5)
                XCTAssertLessThanOrEqual(expanded.width, 375.5)
                XCTAssertGreaterThan(regular.height, 140)
                XCTAssertGreaterThan(expanded.height, regular.height)

                _ = try render(card, width: 375, scheme: scheme, size: .large)
                _ = try render(card, width: 375, scheme: scheme, size: .accessibility5)
            }
        }
    }

    @MainActor
    private func measure<V: View>(
        _ view: V,
        width: CGFloat,
        scheme: ColorScheme,
        size: DynamicTypeSize
    ) -> CGSize {
        let host = UIHostingController(
            rootView: view
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, scheme)
        )
        return host.sizeThatFits(in: CGSize(width: width, height: 2_400))
    }

    @MainActor
    @discardableResult
    private func render<V: View>(
        _ content: V,
        width: CGFloat,
        scheme: ColorScheme,
        size: DynamicTypeSize
    ) throws -> CGSize {
        let view = content
            .padding(16)
            .frame(width: width, alignment: .topLeading)
            .background(FlintBrand.ground)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size.width, width, accuracy: 0.5)
        let bytes = try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
        XCTAssertGreaterThan(Set(bytes.prefix(1_000_000)).count, 16)
        return image.size
    }
}
