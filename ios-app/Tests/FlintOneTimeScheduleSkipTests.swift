import FamilyControls
import SwiftUI
import UIKit
import XCTest
@testable import FlintCore
@testable import Flint

/// Unit and presentation tests covering Planned One-Time Schedule Skip (`foqos#694`)
/// acceptance matrix `SKIP-U01..SKIP-U10`. Uses strictly synthetic fixtures and fake adapters —
/// no live storage, permissions, simulator launch, or physical-device claims.
final class FlintOneTimeScheduleSkipTests: XCTestCase {

    // MARK: - Helpers

    private func date(_ iso: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: iso))
    }

    private func makeCalendar(timeZoneID: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: timeZoneID))
        return calendar
    }

    private func makeRecurringRule(
        id: String = "focus-block",
        name: String = "Focus Block",
        days: Set<Int> = [2, 3, 4, 5, 6],
        startHour: Int = 9,
        startMinute: Int = 0,
        endHour: Int = 17,
        endMinute: Int = 0,
        tier: BreakLevel = .hardcore,
        selection: FamilyActivitySelection = FamilyActivitySelection(),
        enabled: Bool = true,
        timeZoneID: String = "UTC",
        oneShot: FlintRuleWindow? = nil,
        skippedOccurrence: FlintRuleWindow? = nil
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
            selection: selection,
            allowListMode: false,
            enabled: enabled,
            protection: FlintRuleProtection(timeZoneID: timeZoneID),
            oneShot: oneShot,
            skippedOccurrence: skippedOccurrence
        )
    }

    private func installRules(_ rules: [FlintScheduleRule], in h: RuleHarness) -> [FlintScheduleRule] {
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        let prepared = rules.map { item -> FlintScheduleRule in
            var rule = item
            let occ = rule.templateOccurrence(at: h.now)
            rule.protection?.occurrence = occ
            FlintRuleOccurrenceClock.observe(&rule, clock: h.clock)
            if rule.enabled {
                h.center.held[.init(rule.activityName)] = rule.registration(clock: h.clock)
            }
            return rule
        }
        XCTAssertTrue(FlintDesiredRules.save(prepared, key: .schedules, to: h.defaults))
        return prepared
    }

    private func armEditDelay(_ duration: FlintEditDelayDuration, in h: RuleHarness) {
        let store = FlintEditDelayStore(
            defaults: { h.defaults },
            ledger: { h.ledgerAvailable ? h.ledger : nil },
            clock: h.clock
        )
        let outcome = store.requestChange(to: duration, confirmed: true, origin: .interactive)
        guard case let .applied(config) = outcome else {
            return XCTFail("Expected Edit Delay \(duration) to arm, got \(outcome)")
        }
        XCTAssertEqual(config.duration, duration)
    }

    // MARK: - SKIP-U01: Idle recurring schedule skip & projection

    func testSKIPU01IdleRecurringScheduleSkipAndProjection() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Monday 2026-10-26 08:00 UTC (1 hour before Mon–Fri 09:00–17:00).
        h.now = try date("2026-10-26T08:00:00Z")
        let installed = installRules([makeRecurringRule()], in: h)[0]
        let activitiesBefore = h.center.activities

        let controller = FlintSchedulesController(environment: h.environment)
        let result = controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive)
        XCTAssertEqual(result, .applied)

        let saved = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
        let expectedSkip = FlintRuleWindow(
            start: try date("2026-10-26T09:00:00Z"),
            end: try date("2026-10-26T17:00:00Z")
        )
        XCTAssertEqual(saved.skippedOccurrence, expectedSkip)
        // Repeating DeviceActivitySchedule stays registered with 0 extra slots.
        XCTAssertEqual(h.center.activities, activitiesBefore)
        XCTAssertEqual(saved.activityName, installed.activityName)

        let projection = saved.displaySchedule(at: h.now, clock: h.clock)
        XCTAssertNil(projection.current)
        XCTAssertEqual(projection.skipped, DateInterval(start: expectedSkip.start, end: expectedSkip.end))
        XCTAssertEqual(
            projection.next,
            DateInterval(start: try date("2026-10-27T09:00:00Z"), end: try date("2026-10-27T17:00:00Z"))
        )
    }

    // MARK: - SKIP-U02: Active recurring schedule rejected (cannot escape active block)

    func testSKIPU02ActiveRecurringScheduleRejected() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Monday 2026-10-26 10:00 UTC (inside 09:00–17:00).
        h.now = try date("2026-10-26T10:00:00Z")
        let installed = installRules([makeRecurringRule()], in: h)[0]
        let activeOccurrence = try XCTUnwrap(installed.occurrence(at: h.now, clock: h.clock))

        let controller = FlintSchedulesController(environment: h.environment)
        let result = controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive)
        guard case let .invalid(message) = result else {
            return XCTFail("Expected .invalid for active schedule, got \(result)")
        }
        XCTAssertEqual(message, "Wait until this schedule ends to skip a future time.")

        // Direct upsert cannot bypass the active-schedule gate either.
        var tampered = installed
        tampered.skippedOccurrence = FlintRuleWindow(
            start: try date("2026-10-27T09:00:00Z"),
            end: try date("2026-10-27T17:00:00Z")
        )
        if case .invalid = controller.upsert(tampered, origin: .interactive) {} else {
            XCTFail("Direct upsert with skippedOccurrence while active must be rejected")
        }

        let reloaded = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
        XCTAssertNil(reloaded.skippedOccurrence)
        XCTAssertEqual(reloaded.occurrence(at: h.now, clock: h.clock), activeOccurrence)
    }

    // MARK: - SKIP-U03: One-shot, sleep.*, and disabled schedules rejected

    func testSKIPU03OneShotSleepAndDisabledRejected() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.now = try date("2026-10-26T08:00:00Z")

        let oneShot = makeRecurringRule(
            id: "one-shot-1",
            name: "One-Time Block",
            oneShot: FlintRuleWindow(
                start: try date("2026-10-26T14:00:00Z"),
                end: try date("2026-10-26T16:00:00Z")
            )
        )
        let sleepRule = makeRecurringRule(
            id: "sleep.night",
            name: "Sleep Window",
            days: [],
            startHour: 22,
            endHour: 7
        )
        let disabledRule = makeRecurringRule(
            id: "disabled-1",
            name: "Disabled Block",
            enabled: false
        )
        let installed = installRules([oneShot, sleepRule, disabledRule], in: h)
        let controller = FlintSchedulesController(environment: h.environment)

        for rule in installed {
            let result = controller.skipNextOccurrence(rule.id, revision: rule.revision, origin: .interactive)
            guard case .invalid = result else {
                return XCTFail("Expected .invalid for \(rule.id), got \(result)")
            }
        }
        // Missing rule ID also returns .invalid.
        if case .invalid = controller.skipNextOccurrence("missing-id", revision: 1, origin: .interactive) {} else {
            XCTFail("Expected .invalid for missing schedule")
        }

        let after = h.load(FlintScheduleRule.self)
        XCTAssertEqual(after, installed, "Zero state mutation on rejected skips")
    }

    // MARK: - SKIP-U04: Single-seam suppression, automatic resumption, and auto-expiry cleanup

    func testSKIPU04SuppressionAutomaticResumptionAndAutoExpiryCleanup() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.now = try date("2026-10-26T08:00:00Z")
        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken("synth-app")]
        let installed = installRules([makeRecurringRule(selection: selection)], in: h)[0]
        let controller = FlintSchedulesController(environment: h.environment)
        XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)

        let skippedRule = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
        let mon10 = try date("2026-10-26T10:00:00Z")
        let tue10 = try date("2026-10-27T10:00:00Z")

        // Single-seam check at Mon 10:00 (skipped) and Tue 10:00 (resumes automatically).
        XCTAssertNil(skippedRule.templateOccurrence(at: mon10))
        XCTAssertEqual(
            skippedRule.templateOccurrence(at: tue10),
            FlintRuleWindow(start: try date("2026-10-27T09:00:00Z"), end: try date("2026-10-27T17:00:00Z"))
        )

        // Extension intervalDidStart at Mon 09:00 applies zero shields.
        h.advance(3_600) // Mon 09:00
        XCTAssertTrue(FlintRuleMonitor(environment: h.environment).handle(.start, activity: skippedRule.activityName))
        XCTAssertTrue(h.appliedSchedules.isEmpty, "Monitor must not shield during skipped window")

        let activitiesBeforeReload = h.center.activities
        // After Mon 17:00, reload() auto-clears skippedOccurrence = nil while keeping the armed monitor registered.
        h.advance(8 * 3_600 + 60) // Mon 17:01
        XCTAssertTrue(controller.reload().isEmpty)
        XCTAssertEqual(h.center.activities, activitiesBeforeReload)
        let cleaned = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
        XCTAssertNil(cleaned.skippedOccurrence, "Expired skip must auto-clear after skipped.end")

        // Next morning Tue 09:00 monitor intervalDidStart automatically shields without reopening app.
        h.advance(15 * 3_600 + 59 * 60) // Tue 09:00
        XCTAssertTrue(FlintRuleMonitor(environment: h.environment).handle(.start, activity: cleaned.activityName))
        XCTAssertEqual(h.appliedSchedules.map(\.id), [installed.id])
    }

    // MARK: - SKIP-U05: No skip chaining & pending-change rejection

    func testSKIPU05NoChainingAndPendingChangeRejection() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.now = try date("2026-10-26T08:00:00Z")
        let installed = installRules([makeRecurringRule()], in: h)[0]
        let controller = FlintSchedulesController(environment: h.environment)

        XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)
        let afterFirst = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))

        let second = controller.skipNextOccurrence(afterFirst.id, revision: afterFirst.revision, origin: .interactive)
        guard case let .invalid(message) = second else {
            return XCTFail("Expected .invalid when chaining a second skip, got \(second)")
        }
        XCTAssertEqual(message, "Only one upcoming occurrence can be skipped at a time.")
    }

    // MARK: - SKIP-U06: Voluntary Edit Delay parity, feasibility, corrupt fallback, maturation veto

    func testSKIPU06VoluntaryEditDelayFeasibilityCorruptFallbackAndMaturationVeto() throws {
        // (a) 1h Edit Delay ON, 3h before start -> requires interactive & queues in pendingEditDelay.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-10-26T06:00:00Z") // 3h before 09:00
            let installed = installRules([makeRecurringRule()], in: h)[0]
            armEditDelay(.hour1, in: h)
            let controller = FlintSchedulesController(environment: h.environment)

            // Non-interactive origin cannot bypass Edit Delay.
            let bgResult = controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .background)
            guard case let .editDelayRequired(ticket, duration, .edit) = bgResult else {
                return XCTFail("Expected .editDelayRequired for background skip, got \(bgResult)")
            }
            XCTAssertEqual(duration, 3_600)

            // Interactive confirmation queues the skip in pendingEditDelay.
            let confirmResult = controller.skipNextOccurrence(
                installed.id,
                revision: installed.revision,
                confirmation: ticket,
                origin: .interactive
            )
            guard case .queued = confirmResult else {
                return XCTFail("Expected .queued after confirming Edit Delay, got \(confirmResult)")
            }
            let pendingRule = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            XCTAssertNil(pendingRule.skippedOccurrence, "Skip must not apply before Edit Delay matures")
            XCTAssertNotNil(pendingRule.protection?.pendingEditDelay)

            // (d) Maturation guard: advance past Mon 09:00 (active start) without reconciling earlier ->
            // commitPendingEditDelays discards the overdue skip and preserves the active occurrence!
            h.advance(3 * 3_600 + 300) // Mon 09:05 (3h05m later: delay matured, occurrence already active)
            XCTAssertTrue(controller.commitPendingEditDelays())
            let afterVeto = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            XCTAssertNil(afterVeto.skippedOccurrence, "Overdue queued skip must be vetoed/discarded")
            XCTAssertNil(afterVeto.protection?.pendingEditDelay, "Discarded queued skip must be cleared")
            XCTAssertNotNil(afterVeto.occurrence(at: h.now, clock: h.clock), "Active occurrence must stay enforced")
        }

        // (b) 1h Edit Delay ON, 30m before start -> rejected immediately (delay finishes after start).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-10-26T08:30:00Z") // 30m before 09:00
            let installed = installRules([makeRecurringRule()], in: h)[0]
            armEditDelay(.hour1, in: h)
            let controller = FlintSchedulesController(environment: h.environment)

            let result = controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive)
            guard case let .invalid(message) = result else {
                return XCTFail("Expected .invalid when Edit Delay finishes after occurrence start, got \(result)")
            }
            XCTAssertEqual(message, "Your Edit Delay finishes after this occurrence starts, so it can’t be skipped.")
        }

        // (c) Corrupt/unavailable Edit Delay storage -> fails closed to 24h safety fallback.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-10-26T06:00:00Z") // Mon 06:00: 3h before Mon 09:00, 51h before Wed 09:00
            let monRule = makeRecurringRule(id: "mon-soon", name: "Soon Block", days: [2])
            let wedRule = makeRecurringRule(id: "wed-later", name: "Later Block", days: [4])
            let installed = installRules([monRule, wedRule], in: h)

            // Mark Edit Delay configured, then simulate unavailable ledger -> .unavailable (24h safety fallback).
            XCTAssertTrue(FlintEditDelayStore.writeConfiguredMarker(in: h.defaults))
            h.ledgerAvailable = false
            let controller = FlintSchedulesController(environment: h.environment)

            // 3h ahead < 24h fallback -> rejected immediately.
            let soonResult = controller.skipNextOccurrence(installed[0].id, revision: installed[0].revision, origin: .interactive)
            guard case .invalid = soonResult else {
                return XCTFail("Expected 24h safety fallback to reject 3h-ahead skip, got \(soonResult)")
            }

            // 51h ahead > 24h fallback -> requires 24h Edit Delay.
            let laterResult = controller.skipNextOccurrence(installed[1].id, revision: installed[1].revision, origin: .interactive)
            guard case let .editDelayRequired(_, duration, .edit) = laterResult else {
                return XCTFail("Expected 24h safety Edit Delay for 51h-ahead skip, got \(laterResult)")
            }
            XCTAssertEqual(duration, FlintEditDelayDuration.safetyFallback)
        }
    }

    // MARK: - SKIP-U07: Cancel skip bypasses Edit Delay & mid-window cancel reapplies shield

    func testSKIPU07CancelSkipBypassesEditDelayAndMidWindowReappliesShield() throws {
        // (a) Cancel before skip.start while Edit Delay is ON -> .strengthen bypasses Edit Delay immediately.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-10-26T08:00:00Z")
            let installed = installRules([makeRecurringRule()], in: h)[0]
            let controller = FlintSchedulesController(environment: h.environment)
            XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)

            // Now arm 24h Edit Delay, then cancel skip — must apply immediately!
            armEditDelay(.hours24, in: h)
            let skipped = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            XCTAssertNotNil(skipped.skippedOccurrence)

            let cancelResult = controller.cancelSkippedOccurrence(skipped.id, revision: skipped.revision, origin: .interactive)
            XCTAssertEqual(cancelResult, .applied)

            let restored = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            XCTAssertNil(restored.skippedOccurrence)
            XCTAssertNil(restored.protection?.pendingEditDelay)
        }

        // (b) Cancel mid-window (Mon 10:00 inside skipped 09:00–17:00) -> clears skip & immediately applies shield.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-10-26T08:00:00Z")
            let installed = installRules([makeRecurringRule()], in: h)[0]
            let controller = FlintSchedulesController(environment: h.environment)
            XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)

            // Arm Edit Delay too, then advance into skipped window (Mon 10:00) and cancel skip.
            armEditDelay(.hour1, in: h)
            h.advance(2 * 3_600) // Mon 10:00
            let skipped = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            XCTAssertNil(skipped.occurrence(at: h.now, clock: h.clock))

            let initialCancel = controller.cancelSkippedOccurrence(skipped.id, revision: skipped.revision, origin: .interactive)
            guard case let .confirmationRequired(ticket, raisesTier) = initialCancel else {
                return XCTFail("Expected immediate-Hardcore confirmation on mid-window Hardcore cancel-skip, got \(initialCancel)")
            }
            XCTAssertFalse(raisesTier)
            XCTAssertEqual(ticket.preview.first?.immediateHardcoreActivation, true)
            XCTAssertTrue(h.appliedSchedules.isEmpty, "Unconfirmed cancel-skip must not shield before confirmation")

            let cancelResult = controller.cancelSkippedOccurrence(
                skipped.id,
                revision: skipped.revision,
                confirmation: ticket,
                origin: .interactive
            )
            XCTAssertEqual(cancelResult, .applied)
            XCTAssertEqual(h.appliedSchedules.map(\.id), [installed.id], "Mid-window cancel must immediately apply shield")

            let restored = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            XCTAssertNil(restored.skippedOccurrence)
            XCTAssertEqual(
                restored.occurrence(at: h.now, clock: h.clock),
                FlintRuleWindow(start: try date("2026-10-26T09:00:00Z"), end: try date("2026-10-26T17:00:00Z"))
            )
        }

        // (c) Mid-window cancel during Emergency Pass recovery (.suspended): clears skippedOccurrence
        // immediately while respecting recoveryGate().permitsApplication == false (zero shields applied).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-10-26T08:00:00Z")
            let installed = installRules([makeRecurringRule()], in: h)[0]
            let controller = FlintSchedulesController(environment: h.environment)
            XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)

            h.advance(2 * 3_600) // Mon 10:00
            let skipped = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            var suspendedEnv = h.environment
            suspendedEnv.recoveryGate = { .suspended(until: h.now.addingTimeInterval(3_600)) }
            let suspendedController = FlintSchedulesController(environment: suspendedEnv)

            let initialCancel = suspendedController.cancelSkippedOccurrence(skipped.id, revision: skipped.revision, origin: .interactive)
            guard case let .confirmationRequired(ticket, raisesTier) = initialCancel else {
                return XCTFail("Expected immediate-Hardcore confirmation on mid-window Hardcore cancel-skip, got \(initialCancel)")
            }
            XCTAssertFalse(raisesTier)
            XCTAssertEqual(ticket.preview.first?.immediateHardcoreActivation, true)

            XCTAssertEqual(
                suspendedController.cancelSkippedOccurrence(
                    skipped.id,
                    revision: skipped.revision,
                    confirmation: ticket,
                    origin: .interactive
                ),
                .applied
            )
            XCTAssertTrue(h.appliedSchedules.isEmpty, "Recovery gate must prevent shielding during Emergency Pass recovery")
            let restored = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            XCTAssertNil(restored.skippedOccurrence)
        }
    }

    // MARK: - SKIP-U08: Malformed skip fails closed; saved timeZoneID & DST endpoints honored

    func testSKIPU08MalformedSkipFailsClosedAndSavedTimeZoneAndDSTHonored() throws {
        // 1. Malformed skips (end <= start, > 26h, non-matching time) fail closed (enforce normally).
        let mon10 = try date("2026-10-26T10:00:00Z")
        let expectedWindow = FlintRuleWindow(
            start: try date("2026-10-26T09:00:00Z"),
            end: try date("2026-10-26T17:00:00Z")
        )
        let invertedSkip = makeRecurringRule(
            skippedOccurrence: FlintRuleWindow(start: try date("2026-10-26T17:00:00Z"), end: try date("2026-10-26T09:00:00Z"))
        )
        XCTAssertEqual(invertedSkip.templateOccurrence(at: mon10), expectedWindow)

        let over26hSkip = makeRecurringRule(
            skippedOccurrence: FlintRuleWindow(start: try date("2026-10-26T09:00:00Z"), end: try date("2026-10-27T12:00:00Z"))
        )
        XCTAssertEqual(over26hSkip.templateOccurrence(at: mon10), expectedWindow)

        let mismatchedSkip = makeRecurringRule(
            skippedOccurrence: FlintRuleWindow(start: try date("2026-10-26T09:30:00Z"), end: try date("2026-10-26T17:00:00Z"))
        )
        XCTAssertEqual(mismatchedSkip.templateOccurrence(at: mon10), expectedWindow)

        // 2. Saved America/New_York rule evaluated under UTC device clock across DST spring-forward
        // (2026-03-08: 01:30 EST -> 03:30 EDT) and fall-back (2026-11-01: 00:30 EDT -> 02:30 EST).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            // Device calendar is UTC; rule saved in America/New_York.
            h.now = try date("2026-03-08T05:00:00Z") // 00:00 EST on spring-forward Sunday
            let springRule = makeRecurringRule(
                id: "ny-spring",
                name: "Morning Block",
                days: [],
                startHour: 1,
                startMinute: 30,
                endHour: 3,
                endMinute: 30,
                timeZoneID: "America/New_York"
            )
            let installed = installRules([springRule], in: h)[0]
            let controller = FlintSchedulesController(environment: h.environment)
            XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)

            let saved = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            // 01:30 EST (06:30Z) -> 03:30 EDT (07:30Z) = 1h elapsed.
            XCTAssertEqual(
                saved.skippedOccurrence,
                FlintRuleWindow(start: try date("2026-03-08T06:30:00Z"), end: try date("2026-03-08T07:30:00Z"))
            )
            XCTAssertNil(saved.templateOccurrence(at: try date("2026-03-08T07:00:00Z")))
            // Next day (Mon 2026-03-09) resumes at 01:30 EDT (05:30Z) -> 03:30 EDT (07:30Z).
            XCTAssertEqual(
                saved.templateOccurrence(at: try date("2026-03-09T06:00:00Z")),
                FlintRuleWindow(start: try date("2026-03-09T05:30:00Z"), end: try date("2026-03-09T07:30:00Z"))
            )
        }

        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-11-01T03:30:00Z") // 23:30 EDT Oct 31 before fall-back Sunday
            let fallRule = makeRecurringRule(
                id: "ny-fall",
                name: "Night Block",
                days: [],
                startHour: 0,
                startMinute: 30,
                endHour: 2,
                endMinute: 30,
                timeZoneID: "America/New_York"
            )
            let installed = installRules([fallRule], in: h)[0]
            let controller = FlintSchedulesController(environment: h.environment)
            XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)

            let saved = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))
            // 00:30 EDT (04:30Z) -> 02:30 EST (07:30Z) = 3h elapsed.
            XCTAssertEqual(
                saved.skippedOccurrence,
                FlintRuleWindow(start: try date("2026-11-01T04:30:00Z"), end: try date("2026-11-01T07:30:00Z"))
            )
            XCTAssertNil(saved.templateOccurrence(at: try date("2026-11-01T06:00:00Z")))
            XCTAssertEqual(
                saved.templateOccurrence(at: try date("2026-11-02T06:00:00Z")),
                FlintRuleWindow(start: try date("2026-11-02T05:30:00Z"), end: try date("2026-11-02T07:30:00Z"))
            )
        }
    }

    // MARK: - SKIP-U09: ScheduleSkipPresentation, ScheduleWeek exclusion, and ScheduleDuplication clearing

    func testSKIPU09PresentationScheduleWeekAndDuplicationClear() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let utcCal = try makeCalendar(timeZoneID: "UTC")
        let enUS = Locale(identifier: "en_US_POSIX")

        let sunEvening = try date("2026-10-25T20:00:00Z")
        let monSkip = FlintRuleWindow(
            start: try date("2026-10-26T09:00:00Z"),
            end: try date("2026-10-26T17:00:00Z")
        )
        let monInterval = DateInterval(start: monSkip.start, end: monSkip.end)
        let tueInterval = DateInterval(
            start: try date("2026-10-27T09:00:00Z"),
            end: try date("2026-10-27T17:00:00Z")
        )

        // Exact card status & VoiceOver copy (no middle dot in spoken text).
        XCTAssertEqual(
            ScheduleSkipPresentation.cardStatus(
                skipped: monInterval,
                resumes: tueInterval,
                now: sunEvening,
                timeZone: utc,
                locale: enUS
            ),
            "Skips Mon, 09:00 · resumes Tue"
        )
        let spoken = ScheduleSkipPresentation.spokenStatus(
            skipped: monInterval,
            resumes: tueInterval,
            now: sunEvening,
            timeZone: utc,
            locale: enUS
        )
        XCTAssertEqual(spoken, "Skips Monday at 09:00, resumes Tuesday.")
        XCTAssertFalse(spoken.contains("·"))

        // Same-day "Today" formatting for overnight schedule.
        let tueMorning = try date("2026-10-27T10:00:00Z")
        let tueOvernight = DateInterval(
            start: try date("2026-10-27T22:00:00Z"),
            end: try date("2026-10-28T07:00:00Z")
        )
        let thuOvernight = DateInterval(
            start: try date("2026-10-29T22:00:00Z"),
            end: try date("2026-10-30T07:00:00Z")
        )
        XCTAssertEqual(
            ScheduleSkipPresentation.cardStatus(
                skipped: tueOvernight,
                resumes: thuOvernight,
                now: tueMorning,
                timeZone: utc,
                locale: enUS
            ),
            "Skips Today, 22:00 · resumes Thu"
        )

        // ScheduleWeek marks skipped Monday entry isSkipped == true and excludes it from
        // periods, overlapTimes, and back-to-back handovers!
        let focusRule = makeRecurringRule(
            id: "focus-1",
            name: "Focus Block",
            days: [2, 3], // Mon, Tue 09:00–17:00
            startHour: 9,
            endHour: 17,
            skippedOccurrence: monSkip
        )
        let overlapSibling = makeRecurringRule(
            id: "study-1",
            name: "Study Block",
            days: [2, 3], // Mon, Tue 12:00–17:00 (would overlap Focus Block if not skipped)
            startHour: 12,
            endHour: 17
        )
        let handoverSibling = makeRecurringRule(
            id: "evening-1",
            name: "Evening Block",
            days: [2, 3], // Mon, Tue 17:00–21:00 (back-to-back at 17:00)
            startHour: 17,
            endHour: 21
        )
        let monMorning = try date("2026-10-26T08:00:00Z")
        let clock = FlintClock(now: { monMorning }, monotonic: { 100 }, bootSessionID: { "boot-1" }, calendar: { utcCal })
        let timeline = ScheduleTimeline(rules: [focusRule, overlapSibling, handoverSibling], at: monMorning, calendar: utcCal, clock: clock)
        let week = ScheduleWeek(
            rules: [focusRule, overlapSibling, handoverSibling],
            timeline: timeline,
            locale: enUS,
            isOccurrenceSkipped: { rule, window in timeline[rule]?.skipped == window }
        )

        let monday = try XCTUnwrap(week.days.first)
        let skippedEntry = try XCTUnwrap(monday.entries.first(where: { $0.id.rule == "focus-1" }))
        XCTAssertTrue(skippedEntry.isSkipped)
        XCTAssertFalse(skippedEntry.overlaps)
        XCTAssertNil(skippedEntry.handsOffAt)
        // Monday has NO overlap because focus-1 is skipped (only study-1 12:00–17:00 and evening-1 17:00–21:00 enforce).
        XCTAssertFalse(monday.hasOverlap)
        XCTAssertTrue(monday.overlapTimes.isEmpty)
        XCTAssertEqual(monday.periods.map(\.window), [
            DateInterval(start: try date("2026-10-26T12:00:00Z"), end: try date("2026-10-26T21:00:00Z")),
        ])
        XCTAssertEqual(
            ScheduleDayCard.skippedEntryAccessibilityLabel(for: skippedEntry),
            "Focus Block, \(skippedEntry.time), skipped for this day"
        )

        // Tuesday resumes normally: focus-1 is NOT skipped and overlaps study-1 on Tuesday!
        let tuesday = week.days[1]
        let tuesdayFocus = try XCTUnwrap(tuesday.entries.first(where: { $0.id.rule == "focus-1" }))
        XCTAssertFalse(tuesdayFocus.isSkipped)
        XCTAssertTrue(tuesday.hasOverlap)

        // Back-to-back handover exclusion: focus-1 (09:00–17:00, skipped Mon) + evening-1 (17:00–21:00)
        // produces 0 handovers on Monday, and resumes the 17:00 handover on Tuesday (24h en_GB & 12h en_US_POSIX).
        let handoverTimeline = ScheduleTimeline(rules: [focusRule, handoverSibling], at: monMorning, calendar: utcCal, clock: clock)
        let handoverWeekGB = ScheduleWeek(
            rules: [focusRule, handoverSibling],
            timeline: handoverTimeline,
            locale: Locale(identifier: "en_GB"),
            isOccurrenceSkipped: { rule, window in handoverTimeline[rule]?.skipped == window }
        )
        XCTAssertFalse(handoverWeekGB.days[0].hasHandover, "Skipped occurrence must not claim Back-to-back handover")
        XCTAssertTrue(handoverWeekGB.days[1].hasHandover, "Resuming occurrence restores Back-to-back handover")
        XCTAssertEqual(handoverWeekGB.days[1].handoverTimes, ["17:00"])

        let handoverWeekUS = ScheduleWeek(
            rules: [focusRule, handoverSibling],
            timeline: handoverTimeline,
            locale: enUS,
            isOccurrenceSkipped: { rule, window in handoverTimeline[rule]?.skipped == window }
        )
        XCTAssertFalse(handoverWeekUS.days[0].hasHandover)
        XCTAssertTrue(handoverWeekUS.days[1].hasHandover)
        XCTAssertEqual(handoverWeekUS.days[1].handoverTimes, ["5:00 PM"])

        // ScheduleDuplication clears skippedOccurrence = nil on cloned drafts.
        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken("synth-app")]
        var sourceWithSelection = focusRule
        sourceWithSelection.selection = selection
        let dupResult = ScheduleDuplication.makeDraft(
            from: sourceWithSelection,
            reloading: { [sourceWithSelection] },
            now: monMorning
        )
        guard case let .success(draft) = dupResult else {
            return XCTFail("Expected duplication to succeed, got \(dupResult)")
        }
        XCTAssertNil(draft.skippedOccurrence, "Duplicated schedule draft must never inherit skippedOccurrence")
    }

    // MARK: - SKIP-F2: ProtectionStatus RuleInput.schedule excludes skipped occurrence

    func testProtectionStatusRuleInputExcludesSkippedOccurrenceAndPublishesResumptionWindow() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Monday 2026-10-26 08:00 UTC (before Mon 09:00–17:00 skipped occurrence).
        h.now = try date("2026-10-26T08:00:00Z")
        let utcCal = try makeCalendar(timeZoneID: "UTC")
        let installed = installRules([makeRecurringRule()], in: h)[0]
        let controller = FlintSchedulesController(environment: h.environment)
        XCTAssertEqual(controller.skipNextOccurrence(installed.id, revision: installed.revision, origin: .interactive), .applied)
        let skipped = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == installed.id }))

        let expectedTuesday = DateInterval(
            start: try date("2026-10-27T09:00:00Z"),
            end: try date("2026-10-27T17:00:00Z")
        )
        let expectedSkipEnd = try date("2026-10-26T17:00:00Z")

        let beforeSkip = FlintProtectionStatusBuilder.RuleInput.schedule(
            skipped,
            armed: true,
            observed: true,
            now: h.now,
            calendar: utcCal,
            clock: h.clock
        )
        XCTAssertNil(beforeSkip.currentWindow)
        XCTAssertEqual(beforeSkip.nextWindow, expectedTuesday)
        XCTAssertEqual(beforeSkip.nextBoundary, expectedSkipEnd)

        let snapshot = FlintProtectionStatusBuilder.make(.init(
            now: h.now,
            quotaCalendar: utcCal,
            rules: [beforeSkip],
            authorized: true,
            pass: .init(eligibility: .available),
            timeIntegrity: nil,
            timeIntegrityApplies: false
        ))
        XCTAssertEqual(snapshot.nextOccurrence?.start, expectedTuesday.start)
        XCTAssertEqual(snapshot.nextOccurrence?.end, expectedTuesday.end)
        XCTAssertEqual(snapshot.validUntil, expectedSkipEnd)

        // During the skipped window (Mon 10:00 UTC), currentWindow stays nil and nextWindow stays Tuesday.
        h.advance(2 * 3_600)
        let duringSkip = FlintProtectionStatusBuilder.RuleInput.schedule(
            skipped,
            armed: true,
            observed: true,
            now: h.now,
            calendar: utcCal,
            clock: h.clock
        )
        XCTAssertNil(duringSkip.currentWindow)
        XCTAssertEqual(duringSkip.nextWindow, expectedTuesday)
        XCTAssertEqual(duringSkip.nextBoundary, expectedSkipEnd)

        // Weekly rule (Mondays only) with Monday skipped falls back to next Monday (not nil or skipped Monday).
        h.now = try date("2026-10-26T08:00:00Z")
        let weekly = installRules([makeRecurringRule(id: "weekly-mon", name: "Weekly", days: [2])], in: h)[0]
        XCTAssertEqual(controller.skipNextOccurrence(weekly.id, revision: weekly.revision, origin: .interactive), .applied)
        let skippedWeekly = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == weekly.id }))
        let weeklyInput = FlintProtectionStatusBuilder.RuleInput.schedule(
            skippedWeekly,
            armed: true,
            observed: true,
            now: h.now,
            calendar: utcCal,
            clock: h.clock
        )
        XCTAssertNil(weeklyInput.currentWindow)
        XCTAssertEqual(
            weeklyInput.nextWindow,
            DateInterval(start: try date("2026-11-02T09:00:00Z"), end: try date("2026-11-02T17:00:00Z"))
        )
        XCTAssertEqual(weeklyInput.nextBoundary, expectedSkipEnd)
    }

    // MARK: - SKIP-U10: 375pt Light/Dark Default & AX5 Layout Checks

    @MainActor
    func testSKIPU10SkipBannerAndWeekDayCard375ptLightDarkDefaultAndAX5Layout() throws {
        let now = try date("2026-10-26T08:00:00Z")
        let dayWindow = DateInterval(
            start: try date("2026-10-26T00:00:00Z"),
            end: try date("2026-10-27T00:00:00Z")
        )
        let skippedEntry = ScheduleWeek.Entry(
            id: .init(rule: "focus-1", start: try date("2026-10-26T09:00:00Z")),
            name: "Focus Block",
            time: "09:00 – 17:00",
            once: false,
            overlaps: false,
            handsOffAt: nil,
            isSkipped: true
        )
        let eveningEntry = ScheduleWeek.Entry(
            id: .init(rule: "evening-1", start: try date("2026-10-26T17:00:00Z")),
            name: "Evening Block",
            time: "17:00 – 21:00",
            once: false,
            overlaps: false,
            handsOffAt: nil,
            isSkipped: false
        )
        let day = ScheduleWeek.Day(
            window: dayWindow,
            title: "Today · Mon Oct 26",
            visibleFrom: now,
            entries: [skippedEntry, eveningEntry],
            periods: [.init(
                window: DateInterval(start: try date("2026-10-26T17:00:00Z"), end: try date("2026-10-26T21:00:00Z")),
                overlapping: false
            )],
            overlapTimes: [],
            handovers: [],
            ticks: [0.25, 0.5, 0.75]
        )

        let banner = ScheduleSkipBanner(
            status: "Skips Mon, 09:00 · resumes Tue",
            spokenStatus: "Skips Monday at 09:00, resumes Tuesday.",
            onCancelSkip: {}
        )
        let card = ScheduleDayCard(day: day, now: now)

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let bannerLarge = measure(banner.preferredColorScheme(scheme), width: 375, size: .large)
            let bannerAX5 = measure(banner.preferredColorScheme(scheme), width: 375, size: .accessibility5)
            XCTAssertLessThanOrEqual(bannerLarge.width, 375.5)
            XCTAssertLessThanOrEqual(bannerAX5.width, 375.5)
            XCTAssertGreaterThanOrEqual(bannerLarge.height, 44)
            XCTAssertGreaterThan(bannerAX5.height, bannerLarge.height)

            let cardLarge = measure(card.preferredColorScheme(scheme), width: 375, size: .large)
            let cardAX5 = measure(card.preferredColorScheme(scheme), width: 375, size: .accessibility5)
            XCTAssertLessThanOrEqual(cardLarge.width, 375.5)
            XCTAssertLessThanOrEqual(cardAX5.width, 375.5)
            XCTAssertGreaterThan(cardAX5.height, cardLarge.height)
        }
    }

    @MainActor
    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
    }
}
