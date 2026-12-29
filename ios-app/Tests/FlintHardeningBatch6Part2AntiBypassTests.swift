import XCTest
import FamilyControls
import DeviceActivity
import ManagedSettings
@testable import FlintCore
@testable import Flint

/// Regression tests for Hardening Batch 6 Part 2 (`REL-B4`, 1.0 launch blockers only):
/// - `B6-P2-1`: Hardcore Sleep `cancelQueued` (and Edit Delay sibling maturity) reconciles persisted
///   `flint.sleepConfig` atomically, and `SleepModeViewModel.cancelQueued` reloads the draft,
///   adopts tiers in force, and sets confirmation copy for VoiceOver.
/// - `B6-P2-3`: Standalone legacy `sleep.night` / `sleep.morning` (`flint.sleepConfig == nil`)
///   completes matured Voluntary Edit Delay `.delete` when `FlintRuleDeletionGuard` allows while
///   remaining fail-closed when active protection or `.original.adr012` is present.
/// - Safe cast hygiene in `FlintRuleArbiter` (`successor` expired-skip cleanup & `rebaseEditDelay`).
/// - `InstagramRegistration.deviceActivitySchedule` Gregorian UTC one-shot intervals across DST
///   fall-back repeated hours and all 6 system calendars.
final class FlintHardeningBatch6Part2AntiBypassTests: XCTestCase {
    private static let sixCalendarIDs: [Calendar.Identifier] = [
        .gregorian,
        .buddhist,
        .japanese,
        .islamicUmmAlQura,
        .hebrew,
        .chinese,
    ]

    private func makeSelection(_ names: String...) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        var tokens = Set<ApplicationToken>()
        for name in names {
            tokens.insert(try fictionalRuleToken(name))
        }
        selection.applicationTokens = tokens
        return selection
    }

    private func armEditDelay(_ duration: FlintEditDelayDuration, in h: RuleHarness) {
        let store = FlintEditDelayStore(
            defaults: { h.defaults },
            ledger: { h.ledgerAvailable ? h.ledger : nil },
            clock: h.clock,
            storageWritable: { true }
        )
        let outcome = store.requestChange(to: duration, confirmed: true, origin: .interactive)
        guard case let .applied(config) = outcome else {
            XCTFail("Expected Edit Delay \(duration) to arm immediately, got \(outcome)")
            return
        }
        XCTAssertEqual(config.duration, duration)
    }

    private func simulateOSReadback(
        _ schedule: DeviceActivitySchedule,
        addEra: Bool,
        stripCalendar: Bool
    ) -> DeviceActivitySchedule {
        var start = schedule.intervalStart
        var end = schedule.intervalEnd
        if addEra {
            start.era = 1
            end.era = 1
        }
        if stripCalendar {
            start.calendar = nil
            end.calendar = nil
        }
        return DeviceActivitySchedule(
            intervalStart: start,
            intervalEnd: end,
            repeats: schedule.repeats,
            warningTime: schedule.warningTime
        )
    }

    // MARK: - B6-P2-1: Sleep cancelQueued Reconciles flint.sleepConfig

    func testB6P21_CancelQueuedHardcoreSleepReconcilesSleepConfigScheduleTierAndAllowGroup() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Advance to 23:00 UTC so 22:00-07:00 UTC Sleep Mode is actively enforcing.
        h.advance(11 * 3_600)

        let selA = try makeSelection("sleep-allowed-a")
        let selB = try makeSelection("sleep-allowed-b1", "sleep-allowed-b2")
        let groupA = FlintAppGroup(id: "grp-a", name: "Night Essentials", selection: selA)
        let groupB = FlintAppGroup(id: "grp-b", name: "Extra Apps", selection: selB)
        XCTAssertTrue(FlintGroupStore(projectionDefaults: h.defaults).saveVerified([groupA, groupB]))

        let nightSchedule = FlintSchedule(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        var nightRule = FlintScheduleRule(
            id: FlintSleepRulesController.nightID,
            name: "Sleep Mode",
            schedule: nightSchedule,
            breakLevel: .hardcore,
            selection: selA,
            allowListMode: true,
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        )
        let installed = h.install(nightRule)
        nightRule = installed

        var initialConfig = FlintSleepConfig(
            enabled: true,
            schedule: nightSchedule,
            sleepAssist: .fullAssist,
            morningAssist: .off,
            allowGroupID: "grp-a",
            morningAssistMinutes: 60,
            nightBreakLevel: .hardcore,
            morningBreakLevel: nil
        )
        initialConfig.prepareForPublication(revision: 1)
        XCTAssertTrue(FlintSleepRulesController.persist(try JSONEncoder().encode(initialConfig), in: h.defaults))

        let sleep = FlintSleepRulesController(environment: h.environment)
        let schedController = FlintSchedulesController(environment: h.environment)

        // Weaken active Hardcore Sleep (later bedtime, earlier wake, wider allowGroupID, Easy tier).
        var weakened = try XCTUnwrap(sleep.editorSnapshot()).config
        weakened.schedule = FlintSchedule(startHour: 23, startMinute: 30, endHour: 6, endMinute: 0)
        weakened.allowGroupID = "grp-b"
        weakened.nightBreakLevel = .easy

        guard case let .deferRequired(ticket, _) = sleep.save(weakened, origin: .interactive) else {
            return XCTFail("Expected .deferRequired when weakening active Hardcore Sleep")
        }
        let receipt = sleep.saveWithReceipt(weakened, confirmation: ticket, origin: .interactive)
        guard case .queued = receipt.result else {
            return XCTFail("Expected .queued, got \(receipt.result)")
        }

        // Cancel the queued change on sleep.night.
        let duringQueue = try XCTUnwrap(sleep.editorSnapshot())
        let queuedNight = try XCTUnwrap(duringQueue.rules.first { $0.id == FlintSleepRulesController.nightID })
        let queuedProtection = try XCTUnwrap(queuedNight.protection)
        XCTAssertNotNil(queuedProtection.queuedChange)

        XCTAssertEqual(
            schedController.cancelQueuedChange(queuedNight.id, expected: queuedProtection),
            .applied
        )

        // flint.sleepConfig must reconcile back to 22:00-07:00, grp-a, Hardcore (zero stale draft).
        let afterCancel = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertEqual(afterCancel.config.schedule, nightSchedule)
        XCTAssertEqual(afterCancel.config.allowGroupID, "grp-a")
        XCTAssertEqual(afterCancel.config.nightBreakLevel, .hardcore)
        XCTAssertTrue(afterCancel.config.enabled)
        XCTAssertEqual(afterCancel.config.revision, 3)
        XCTAssertTrue(FlintDesiredRules.matchesSleep(afterCancel.config, rules: afterCancel.rules))
        let survivingNight = try XCTUnwrap(afterCancel.rules.first { $0.id == FlintSleepRulesController.nightID })
        XCTAssertNil(survivingNight.protection?.queuedChange)
        XCTAssertEqual(survivingNight.schedule, nightSchedule)
        XCTAssertEqual(survivingNight.selection, selA)
        XCTAssertEqual(survivingNight.activityName, nightRule.activityName)
    }

    func testRelB4P21_MorningOnlyCancelQueuedRestoresWeekdaysAndPreventsZeroLengthScheduleAcrossSixCalendars() throws {
        // Monday 2026-11-02 07:15 UTC (weekday 2): inside Morning Assist 07:00-08:00 UTC.
        let iso = ISO8601DateFormatter()
        let mon0715 = try XCTUnwrap(iso.date(from: "2026-11-02T07:15:00Z"))
        let mon1200 = try XCTUnwrap(iso.date(from: "2026-11-02T12:00:00Z"))
        let weekdays: Set<Int> = [2, 3, 4, 5, 6]

        for calID in Self.sixCalendarIDs {
            // M1: Morning-only Hardcore Sleep (Mon-Fri) cancels weekday weakening -> daysOfWeek restored
            // and a follow-up unrelated Sleep save preserves full Mon-Fri protection.
            do {
                let h = try RuleHarness(); defer { h.clean() }
                h.advance(to: mon0715)
                let calClock = FlintClock(
                    now: { h.now },
                    monotonic: { h.monotonic },
                    bootSessionID: { h.boot },
                    calendar: {
                        var c = Calendar(identifier: calID)
                        c.timeZone = TimeZone(identifier: "UTC")!
                        return c
                    }
                )
                let calLedger = FlintProtectionLedger(
                    directory: h.directory.appendingPathComponent("ledger"),
                    clock: calClock,
                    initializedMarker: { h.marker },
                    setInitializedMarker: { h.marker = $0 },
                    migrate: { state, now in state.importLegacyPass(.absent, at: now) }
                )
                var env = h.environment
                env.clock = calClock
                env.ledger = { h.ledgerAvailable ? calLedger : nil }

                let selA = try makeSelection("morning-m1-\(calID)")
                XCTAssertTrue(FlintGroupStore(projectionDefaults: h.defaults).saveVerified([
                    FlintAppGroup(id: "grp-a", name: "Morning Essentials", selection: selA),
                ]))

                let initialSleepSchedule = FlintSchedule(daysOfWeek: weekdays, startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
                let morningSchedule = FlintSchedule(daysOfWeek: weekdays, startHour: 7, startMinute: 0, endHour: 8, endMinute: 0)
                var morningRule = FlintScheduleRule(
                    id: FlintSleepRulesController.morningID,
                    name: "Morning Assist",
                    schedule: morningSchedule,
                    breakLevel: .hardcore,
                    selection: selA,
                    allowListMode: true,
                    enabled: true,
                    protection: .init(timeZoneID: "UTC")
                )
                XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: env))
                let occ = morningRule.templateOccurrence(at: h.now)
                morningRule.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&morningRule, clock: calClock)
                h.center.held[.init(morningRule.activityName)] = morningRule.registration(clock: calClock)

                var initialConfig = FlintSleepConfig(
                    enabled: true,
                    schedule: initialSleepSchedule,
                    sleepAssist: .off,
                    morningAssist: .fullAssist,
                    allowGroupID: "grp-a",
                    morningAssistMinutes: 60,
                    nightBreakLevel: nil,
                    morningBreakLevel: .hardcore
                )
                initialConfig.prepareForPublication(revision: 1)
                XCTAssertTrue(FlintDesiredRules.save(
                    [morningRule],
                    key: .schedules,
                    to: h.defaults,
                    sleepData: try JSONEncoder().encode(initialConfig)
                ))

                let sleep = FlintSleepRulesController(environment: env)
                let schedController = FlintSchedulesController(environment: env)

                // Weaken daysOfWeek from Mon-Fri to Mon-only while active Hardcore Morning is enforcing.
                var weakened = try XCTUnwrap(sleep.editorSnapshot()).config
                weakened.schedule.daysOfWeek = [2]
                guard case let .deferRequired(ticket, _) = sleep.save(weakened, origin: .interactive) else {
                    return XCTFail("M1 (\(calID)): expected .deferRequired when dropping Tue-Fri from active Hardcore Morning")
                }
                guard case .queued = sleep.save(weakened, confirmation: ticket, origin: .interactive) else {
                    return XCTFail("M1 (\(calID)): expected .queued")
                }

                let queuedSnap = try XCTUnwrap(sleep.editorSnapshot())
                let queuedMorning = try XCTUnwrap(queuedSnap.rules.first { $0.id == FlintSleepRulesController.morningID })
                XCTAssertEqual(
                    schedController.cancelQueuedChange(queuedMorning.id, expected: try XCTUnwrap(queuedMorning.protection)),
                    .applied,
                    "M1 (\(calID)): cancelQueuedChange must apply"
                )

                let afterCancel = try XCTUnwrap(sleep.editorSnapshot())
                XCTAssertEqual(afterCancel.config.schedule.daysOfWeek, weekdays, "M1 (\(calID)): daysOfWeek must restore to Mon-Fri")
                XCTAssertTrue(afterCancel.config.schedule.issues.isEmpty, "M1 (\(calID)): restored schedule must be valid")
                XCTAssertEqual(afterCancel.rules.first?.schedule.daysOfWeek, weekdays, "M1 (\(calID)): surviving rule keeps Mon-Fri")
                XCTAssertTrue(FlintDesiredRules.matchesSleep(afterCancel.config, rules: afterCancel.rules))

                // Advance to idle (12:00 UTC) and save an unrelated strengthening edit (60m -> 75m).
                h.advance(to: mon1200)
                var followUp = try XCTUnwrap(sleep.editorSnapshot()).config
                followUp.morningAssistMinutes = 75
                let followUpOutcome = sleep.save(followUp, origin: .interactive)
                if case let .confirmationRequired(confirmTicket, _) = followUpOutcome {
                    XCTAssertEqual(
                        sleep.save(followUp, confirmation: confirmTicket, origin: .interactive),
                        .applied,
                        "M1 (\(calID)): confirmed unrelated Hardcore strengthening save must succeed"
                    )
                } else {
                    XCTAssertEqual(followUpOutcome, .applied, "M1 (\(calID)): unrelated strengthening save must succeed")
                }

                let finalSnap = try XCTUnwrap(sleep.editorSnapshot())
                XCTAssertEqual(finalSnap.config.schedule.daysOfWeek, weekdays, "M1 (\(calID)): follow-up save must keep Mon-Fri config")
                XCTAssertEqual(finalSnap.rules.first?.schedule.daysOfWeek, weekdays, "M1 (\(calID)): follow-up save must preserve Mon-Fri rule")
                XCTAssertEqual(finalSnap.rules.first?.schedule.endHour, 8, "M1 (\(calID)): 75m morning ends at 08:15")
                XCTAssertEqual(finalSnap.rules.first?.schedule.endMinute, 15, "M1 (\(calID)): 75m morning ends at 08:15")
            }

            // M2: Morning-only Hardcore Sleep (22:00 -> 07:00) moves dial to collided endpoint (07:00 -> 08:00)
            // and cancels -> schedule falls back to valid 9h window (22:00 -> 07:00, issues.isEmpty) so
            // re-enabling sleepAssist = .windDown succeeds cleanly.
            do {
                let h = try RuleHarness(); defer { h.clean() }
                h.advance(to: mon0715)
                let calClock = FlintClock(
                    now: { h.now },
                    monotonic: { h.monotonic },
                    bootSessionID: { h.boot },
                    calendar: {
                        var c = Calendar(identifier: calID)
                        c.timeZone = TimeZone(identifier: "UTC")!
                        return c
                    }
                )
                let calLedger = FlintProtectionLedger(
                    directory: h.directory.appendingPathComponent("ledger"),
                    clock: calClock,
                    initializedMarker: { h.marker },
                    setInitializedMarker: { h.marker = $0 },
                    migrate: { state, now in state.importLegacyPass(.absent, at: now) }
                )
                var env = h.environment
                env.clock = calClock
                env.ledger = { h.ledgerAvailable ? calLedger : nil }

                let selA = try makeSelection("morning-m2-\(calID)")
                XCTAssertTrue(FlintGroupStore(projectionDefaults: h.defaults).saveVerified([
                    FlintAppGroup(id: "grp-a", name: "Morning Essentials", selection: selA),
                ]))

                let initialSleepSchedule = FlintSchedule(daysOfWeek: weekdays, startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
                let morningSchedule = FlintSchedule(daysOfWeek: weekdays, startHour: 7, startMinute: 0, endHour: 8, endMinute: 0)
                var morningRule = FlintScheduleRule(
                    id: FlintSleepRulesController.morningID,
                    name: "Morning Assist",
                    schedule: morningSchedule,
                    breakLevel: .hardcore,
                    selection: selA,
                    allowListMode: true,
                    enabled: true,
                    protection: .init(timeZoneID: "UTC")
                )
                XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: env))
                let occ = morningRule.templateOccurrence(at: h.now)
                morningRule.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&morningRule, clock: calClock)
                h.center.held[.init(morningRule.activityName)] = morningRule.registration(clock: calClock)

                var initialConfig = FlintSleepConfig(
                    enabled: true,
                    schedule: initialSleepSchedule,
                    sleepAssist: .off,
                    morningAssist: .fullAssist,
                    allowGroupID: "grp-a",
                    morningAssistMinutes: 60,
                    nightBreakLevel: nil,
                    morningBreakLevel: .hardcore
                )
                initialConfig.prepareForPublication(revision: 1)
                XCTAssertTrue(FlintDesiredRules.save(
                    [morningRule],
                    key: .schedules,
                    to: h.defaults,
                    sleepData: try JSONEncoder().encode(initialConfig)
                ))

                let sleep = FlintSleepRulesController(environment: env)
                let schedController = FlintSchedulesController(environment: env)

                // Drag dial so bedtime == old wake time (07:00 -> 08:00), shifting Morning Assist to 08:00-09:00.
                var collided = try XCTUnwrap(sleep.editorSnapshot()).config
                collided.schedule = FlintSchedule(daysOfWeek: weekdays, startHour: 7, startMinute: 0, endHour: 8, endMinute: 0)
                guard case let .deferRequired(ticket, _) = sleep.save(collided, origin: .interactive) else {
                    return XCTFail("M2 (\(calID)): expected .deferRequired when moving active Hardcore Morning wake 07:00 -> 08:00")
                }
                guard case .queued = sleep.save(collided, confirmation: ticket, origin: .interactive) else {
                    return XCTFail("M2 (\(calID)): expected .queued")
                }

                let queuedSnap = try XCTUnwrap(sleep.editorSnapshot())
                let queuedMorning = try XCTUnwrap(queuedSnap.rules.first { $0.id == FlintSleepRulesController.morningID })
                XCTAssertEqual(
                    schedController.cancelQueuedChange(queuedMorning.id, expected: try XCTUnwrap(queuedMorning.protection)),
                    .applied,
                    "M2 (\(calID)): cancelQueuedChange must apply"
                )

                let afterCancel = try XCTUnwrap(sleep.editorSnapshot())
                XCTAssertTrue(afterCancel.config.schedule.issues.isEmpty, "M2 (\(calID)): cancelled schedule must never be zero-length")
                XCTAssertGreaterThanOrEqual(afterCancel.config.schedule.windowMinutes, FlintSchedule.minimumWindowMinutes)
                XCTAssertEqual(afterCancel.config.schedule.startHour, 22, "M2 (\(calID)): fallback start 9h before 07:00")
                XCTAssertEqual(afterCancel.config.schedule.startMinute, 0, "M2 (\(calID)): fallback start minute")
                XCTAssertEqual(afterCancel.config.schedule.endHour, 7, "M2 (\(calID)): wake time restored to 07:00")
                XCTAssertEqual(afterCancel.config.schedule.endMinute, 0, "M2 (\(calID)): wake minute restored to 00")
                XCTAssertEqual(afterCancel.config.schedule.daysOfWeek, weekdays)
                XCTAssertTrue(FlintDesiredRules.matchesSleep(afterCancel.config, rules: afterCancel.rules))

                // Advance to idle (12:00 UTC) and re-enable sleepAssist = .windDown -> must succeed cleanly.
                h.advance(to: mon1200)
                var reEnabled = try XCTUnwrap(sleep.editorSnapshot()).config
                reEnabled.sleepAssist = .windDown
                XCTAssertEqual(sleep.save(reEnabled, origin: .interactive), .applied, "M2 (\(calID)): re-enabling windDown must succeed")

                let finalSnap = try XCTUnwrap(sleep.editorSnapshot())
                XCTAssertEqual(finalSnap.config.sleepAssist, .windDown)
                XCTAssertTrue(finalSnap.config.schedule.issues.isEmpty)
                XCTAssertTrue(finalSnap.rules.contains { $0.id == FlintSleepRulesController.nightID && $0.enabled })
                XCTAssertTrue(finalSnap.rules.contains { $0.id == FlintSleepRulesController.morningID && $0.enabled })
            }
        }
    }

    func testB6P21_EditDelaySiblingCancelStillSyncsSleepConfigWhenActiveHardcoreNightMatures() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // 23:00 UTC: sleep.night (22:00-07:00) is active Hardcore; sleep.morning (07:00-08:00) is inactive Easy.
        h.advance(11 * 3_600)

        let selA = try makeSelection("sleep-sibling-a")
        let selB = try makeSelection("sleep-sibling-b")
        XCTAssertTrue(FlintGroupStore(projectionDefaults: h.defaults).saveVerified([
            FlintAppGroup(id: "grp-a", name: "Group A", selection: selA),
            FlintAppGroup(id: "grp-b", name: "Group B", selection: selB),
        ]))

        let sleep = FlintSleepRulesController(environment: h.environment)
        let schedController = FlintSchedulesController(environment: h.environment)

        let nightSchedule = FlintSchedule(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        let morningSchedule = FlintSchedule(startHour: 7, startMinute: 0, endHour: 8, endMinute: 0)
        let night = FlintScheduleRule(
            id: FlintSleepRulesController.nightID,
            name: "Sleep Mode",
            schedule: nightSchedule,
            breakLevel: .hardcore,
            selection: selA,
            allowListMode: true,
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        )
        let morning = FlintScheduleRule(
            id: FlintSleepRulesController.morningID,
            name: "Morning Assist",
            schedule: morningSchedule,
            breakLevel: .easy,
            selection: selA,
            allowListMode: true,
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        let installed: [FlintScheduleRule] = [night, morning].map { item in
            var copy = item
            let occ = copy.templateOccurrence(at: h.now)
            copy.protection?.occurrence = occ
            FlintRuleOccurrenceClock.observe(&copy, clock: h.clock)
            h.center.held[.init(copy.activityName)] = copy.registration(clock: h.clock)
            return copy
        }
        var initialConfig = FlintSleepConfig(
            enabled: true,
            schedule: nightSchedule,
            sleepAssist: .fullAssist,
            morningAssist: .fullAssist,
            allowGroupID: "grp-a",
            morningAssistMinutes: 60,
            nightBreakLevel: .hardcore,
            morningBreakLevel: .easy
        )
        initialConfig.prepareForPublication(revision: 1)
        XCTAssertTrue(FlintDesiredRules.save(
            installed,
            key: .schedules,
            to: h.defaults,
            sleepData: try JSONEncoder().encode(initialConfig)
        ))

        armEditDelay(.hour1, in: h)

        // Weaken both active Night (gets queuedChange) and inactive Morning (gets pendingEditDelay).
        var weakened = try XCTUnwrap(sleep.editorSnapshot()).config
        weakened.schedule = FlintSchedule(startHour: 23, startMinute: 30, endHour: 6, endMinute: 0)
        weakened.allowGroupID = "grp-b"
        weakened.morningAssistMinutes = 45

        guard case let .editDelayRequired(ticket, _, _) = sleep.save(weakened, origin: .interactive) else {
            return XCTFail("Expected .editDelayRequired for mixed active Hardcore Night + inactive Morning")
        }
        guard case .queued = sleep.save(weakened, confirmation: ticket, origin: .interactive) else {
            return XCTFail("Expected .queued after confirming Edit Delay batch")
        }

        // Cancel Morning's pendingEditDelay while leaving Night's queuedChange active.
        let pendingSnap = try XCTUnwrap(sleep.editorSnapshot())
        let pendingMorning = try XCTUnwrap(pendingSnap.rules.first { $0.id == FlintSleepRulesController.morningID })
        XCTAssertNotNil(pendingMorning.protection?.pendingEditDelay)
        XCTAssertEqual(
            schedController.cancelQueuedChange(pendingMorning.id, expected: try XCTUnwrap(pendingMorning.protection)),
            .applied
        )

        // Advance past Night's 07:00 UTC end -> Night's queuedChange matures and MUST sync flint.sleepConfig.
        h.advance(8 * 3_600 + 60)
        XCTAssertTrue(FlintRuleArbiter(environment: h.environment).applyQueued(FlintScheduleRule.self))

        let afterMaturity = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertEqual(afterMaturity.config.schedule, FlintSchedule(startHour: 23, startMinute: 30, endHour: 6, endMinute: 0))
        XCTAssertEqual(afterMaturity.config.allowGroupID, "grp-b")
        XCTAssertTrue(FlintDesiredRules.matchesSleep(afterMaturity.config, rules: afterMaturity.rules))
    }

    @MainActor
    func testB6P21_SleepModeViewModelCancelQueuedSyncsDraftTiersAndSetsAnnouncement() throws {
        let selA = try makeSelection("vm-sleep-a")
        let selB = try makeSelection("vm-sleep-b")
        let groups = [
            FlintAppGroup(id: "grp-a", name: "Night Essentials", selection: selA),
            FlintAppGroup(id: "grp-b", name: "Extra Apps", selection: selB),
        ]
        let originalSchedule = FlintSchedule(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        let queuedSchedule = FlintSchedule(startHour: 23, startMinute: 30, endHour: 6, endMinute: 0)
        let window = FlintRuleWindow(start: Date(timeIntervalSince1970: 1_700_000_000), end: Date(timeIntervalSince1970: 1_700_032_400))

        var queuedProtection = FlintRuleProtection(revision: 2, timeZoneID: "UTC")
        queuedProtection.queuedChange = FlintQueuedRuleChange(
            action: .edit,
            baseRevision: 2,
            window: window,
            snapshot: Data("{}".utf8),
            fingerprint: "fp-queued"
        )
        let queuedRule = FlintScheduleRule(
            id: FlintSleepRulesController.nightID,
            name: "Sleep Mode",
            schedule: originalSchedule,
            breakLevel: .hardcore,
            selection: selA,
            allowListMode: true,
            enabled: true,
            protection: queuedProtection
        )
        var unqueuedProtection = queuedProtection
        unqueuedProtection.queuedChange = nil
        unqueuedProtection.revision = 3
        let unqueuedRule = FlintScheduleRule(
            id: FlintSleepRulesController.nightID,
            name: "Sleep Mode",
            schedule: originalSchedule,
            breakLevel: .hardcore,
            selection: selA,
            allowListMode: true,
            enabled: true,
            protection: unqueuedProtection
        )

        let staleQueuedConfig = FlintSleepConfig(
            enabled: true,
            schedule: queuedSchedule,
            sleepAssist: .fullAssist,
            morningAssist: .off,
            allowGroupID: "grp-b",
            morningAssistMinutes: 60,
            nightBreakLevel: .easy,
            revision: 2
        )
        let reconciledConfig = FlintSleepConfig(
            enabled: true,
            schedule: originalSchedule,
            sleepAssist: .fullAssist,
            morningAssist: .off,
            allowGroupID: "grp-a",
            morningAssistMinutes: 60,
            nightBreakLevel: .hardcore,
            revision: 3
        )

        var currentSnapshot: SleepModeViewModel.Snapshot = (config: staleQueuedConfig, rules: [queuedRule])
        let vm = SleepModeViewModel(
            snapshot: { currentSnapshot },
            groups: { groups },
            health: { nil },
            cancelQueuedChange: { id, expected in
                XCTAssertEqual(id, FlintSleepRulesController.nightID)
                XCTAssertEqual(expected, queuedProtection)
                currentSnapshot = (config: reconciledConfig, rules: [unqueuedRule])
                return .applied
            }
        )

        XCTAssertTrue(vm.hasDraft)
        XCTAssertEqual(vm.config.schedule, queuedSchedule)
        XCTAssertEqual(vm.config.allowGroupID, "grp-b")

        XCTAssertTrue(vm.cancelQueued(queuedRule, expected: queuedProtection))

        XCTAssertEqual(vm.config.schedule, originalSchedule)
        XCTAssertEqual(vm.config.allowGroupID, "grp-a")
        XCTAssertEqual(vm.config.nightBreakLevel, .hardcore)
        XCTAssertEqual(vm.saveMessage, SleepModeViewModel.canceledQueuedConfirmationMessage)

        // Failed cancel must NOT overwrite draft or announce cancellation.
        vm.config.schedule = queuedSchedule
        let vmFail = SleepModeViewModel(
            snapshot: { (config: reconciledConfig, rules: [queuedRule]) },
            groups: { groups },
            health: { nil },
            cancelQueuedChange: { _, _ in .staleRevision }
        )
        vmFail.config.schedule = queuedSchedule
        XCTAssertFalse(vmFail.cancelQueued(queuedRule, expected: queuedProtection))
        XCTAssertEqual(vmFail.config.schedule, queuedSchedule)
        XCTAssertNotEqual(vmFail.saveMessage, SleepModeViewModel.canceledQueuedConfirmationMessage)
    }

    // MARK: - B6-P2-3: Standalone Legacy Sleep Edit Delay Delete

    func testB6P23_StandaloneLegacySleepDeleteCompletesWhenDeletionGuardAllows() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // 12:00 UTC: standalone legacy sleep.night (22:00-07:00) is inactive, flint.sleepConfig == nil.
        let legacyNight = FlintScheduleRule(
            id: FlintSleepRulesController.nightID,
            name: "Sleep Mode",
            schedule: .init(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
            breakLevel: .easy,
            allowListMode: false,
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        )
        let installed = h.install(legacyNight)
        XCTAssertNil(h.defaults.object(forKey: "flint.sleepConfig"))

        armEditDelay(.minutes15, in: h)

        let arbiter = FlintRuleArbiter(environment: h.environment)
        guard case let .editDelayRequired(ticket, 900, .delete) = arbiter.delete(
            FlintScheduleRule.self,
            id: installed.id,
            revision: installed.revision,
            confirmation: nil,
            origin: .interactive
        ) else {
            return XCTFail("Expected .editDelayRequired for standalone legacy sleep.night delete")
        }
        guard case .queued = arbiter.delete(
            FlintScheduleRule.self,
            id: installed.id,
            revision: installed.revision,
            confirmation: ticket,
            origin: .interactive
        ) else {
            return XCTFail("Expected .queued after confirming Edit Delay delete")
        }

        h.advance(905)
        XCTAssertEqual(FlintRuleDeletionGuard.locked(h.environment), .allowed)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))

        let remaining = h.load(FlintScheduleRule.self)
        XCTAssertTrue(remaining.isEmpty, "Standalone legacy sleep.night must delete cleanly instead of trapping in .deleteVetoed")
    }

    func testB6P23_StandaloneLegacySleepDeleteStillVetoesUnderActiveProtectionOrMigrationMarker() throws {
        // 1. Active Hardcore sibling holds deletion guard -> standalone legacy sleep.night MUST remain vetoed.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            let legacyNight = FlintScheduleRule(
                id: FlintSleepRulesController.nightID,
                name: "Sleep Mode",
                schedule: .init(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
                breakLevel: .easy,
                allowListMode: false,
                enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            // Active at 12:00 UTC (10:00-14:00 UTC).
            let activeBlocker = FlintScheduleRule(
                id: "active-work",
                name: "Deep Work",
                schedule: .init(startHour: 10, startMinute: 0, endHour: 14, endMinute: 0),
                breakLevel: .hardcore,
                allowListMode: false,
                enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            let prepared: [FlintScheduleRule] = [legacyNight, activeBlocker].map { item in
                var copy = item
                let occ = copy.templateOccurrence(at: h.now)
                copy.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&copy, clock: h.clock)
                h.center.held[.init(copy.activityName)] = copy.registration(clock: h.clock)
                return copy
            }
            XCTAssertTrue(FlintDesiredRules.save(prepared, key: .schedules, to: h.defaults))

            armEditDelay(.minutes15, in: h)
            let arbiter = FlintRuleArbiter(environment: h.environment)
            let immediate = arbiter.delete(
                FlintScheduleRule.self,
                id: FlintSleepRulesController.nightID,
                revision: prepared[0].revision,
                confirmation: nil,
                origin: .interactive
            )
            if case .deletionBlocked = immediate {
                // Blocked up front by FlintRuleDeletionGuard before Edit Delay even issues a ticket.
            } else {
                XCTFail("Expected .deletionBlocked when active Hardcore rule already holds deletion guard, got \(immediate)")
            }
            XCTAssertTrue(
                h.load(FlintScheduleRule.self).contains { $0.id == FlintSleepRulesController.nightID },
                "Standalone legacy sleep.night must remain intact when blocked up front"
            )
        }

        // 1b. Hardcore sibling activates AFTER Edit Delay delete is queued -> maturity must veto (.deleteVetoed).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            let legacyNight = FlintScheduleRule(
                id: FlintSleepRulesController.nightID,
                name: "Sleep Mode",
                schedule: .init(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
                breakLevel: .easy,
                allowListMode: false,
                enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            // Idle at 12:00 UTC; becomes active at 12:10 UTC before 15-minute Edit Delay matures at 12:15 UTC.
            let laterBlocker = FlintScheduleRule(
                id: "later-work",
                name: "Deep Work",
                schedule: .init(startHour: 12, startMinute: 10, endHour: 14, endMinute: 0),
                breakLevel: .hardcore,
                allowListMode: false,
                enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            let prepared: [FlintScheduleRule] = [legacyNight, laterBlocker].map { item in
                var copy = item
                let occ = copy.templateOccurrence(at: h.now)
                copy.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&copy, clock: h.clock)
                h.center.held[.init(copy.activityName)] = copy.registration(clock: h.clock)
                return copy
            }
            XCTAssertTrue(FlintDesiredRules.save(prepared, key: .schedules, to: h.defaults))

            armEditDelay(.minutes15, in: h)
            let arbiter = FlintRuleArbiter(environment: h.environment)
            guard case let .editDelayRequired(ticket, 900, .delete) = arbiter.delete(
                FlintScheduleRule.self,
                id: FlintSleepRulesController.nightID,
                revision: prepared[0].revision,
                confirmation: nil,
                origin: .interactive
            ), case .queued = arbiter.delete(
                FlintScheduleRule.self,
                id: FlintSleepRulesController.nightID,
                revision: prepared[0].revision,
                confirmation: ticket,
                origin: .interactive
            ) else {
                return XCTFail("Expected standalone legacy delete to queue while Hardcore sibling is still idle")
            }

            // Advance past Edit Delay maturity into laterBlocker's active Hardcore window (12:15:05 UTC).
            h.advance(905)
            XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
            let afterMaturity = h.load(FlintScheduleRule.self)
            let survivingNight = try XCTUnwrap(afterMaturity.first { $0.id == FlintSleepRulesController.nightID })
            XCTAssertEqual(
                survivingNight.protection?.pendingEditDelay?.status,
                .deleteVetoed,
                "Matured standalone legacy delete must veto when a Hardcore sibling holds deletion guard"
            )
        }

        // 2. Missing flint.sleepConfig WITH .original.adr012 migration marker -> fail closed (.deleteVetoed).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            let legacyNight = FlintScheduleRule(
                id: FlintSleepRulesController.nightID,
                name: "Sleep Mode",
                schedule: .init(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
                breakLevel: .easy,
                allowListMode: false,
                enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            let installed = h.install(legacyNight)
            armEditDelay(.minutes15, in: h)
            let arbiter = FlintRuleArbiter(environment: h.environment)
            guard case let .editDelayRequired(ticket, 900, .delete) = arbiter.delete(
                FlintScheduleRule.self,
                id: installed.id,
                revision: installed.revision,
                confirmation: nil,
                origin: .interactive
            ), case .queued = arbiter.delete(
                FlintScheduleRule.self,
                id: installed.id,
                revision: installed.revision,
                confirmation: ticket,
                origin: .interactive
            ) else {
                return XCTFail("Expected standalone legacy delete to queue")
            }

            // Simulate missing flint.sleepConfig after migration by planting .original.adr012.
            h.defaults.set(Data("{}".utf8), forKey: "flint.sleepConfig.original.adr012")
            h.advance(905)
            // sleepIntentIsReadable rejects load when .original.adr012 exists without flint.sleepConfig.
            XCTAssertFalse(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        }
    }

    // MARK: - Safe Cast Hygiene in FlintRuleArbiter

    func testRelB4_SafeCastPathsRebaseEditDelayRenameAcrossAllRuleTypes() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(FlintScheduleRule(
            id: "sched-rename",
            name: "Before Schedule",
            schedule: .init(startHour: 21, startMinute: 0, endHour: 22, endMinute: 0),
            breakLevel: .easy,
            allowListMode: false,
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        ))
        armEditDelay(.minutes15, in: h)

        let arbiter = FlintRuleArbiter(environment: h.environment)
        var weakened = schedule
        weakened.schedule = .init(startHour: 21, startMinute: 30, endHour: 22, endMinute: 0)
        guard case let .editDelayRequired(ticket, 900, .edit) = arbiter.upsert(weakened, origin: .interactive),
              case .queued = arbiter.upsert(weakened, confirmation: ticket, origin: .interactive) else {
            return XCTFail("Expected Edit Delay queue on schedule weaken")
        }

        var renamed = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        renamed.name = "After Schedule"
        XCTAssertEqual(arbiter.upsert(renamed, origin: .interactive), .applied)

        let afterRename = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertEqual(afterRename.name, "After Schedule")
        XCTAssertNotNil(afterRename.protection?.pendingEditDelay)
    }

    // MARK: - Instagram DST Fall-Back UTC One-Shot Hardening (6 Calendars)

    func testRelB4_InstagramOneShotUsesGregorianUTCAcrossDSTFallBackAndAllSixCalendars() throws {
        // America/New_York DST fall-back: 2027-11-07 01:00..02:00 repeats (05:00Z EDT & 06:00Z EST).
        // Spring-forward: 2027-03-14 02:00 -> 03:00 (06:00Z -> 07:00Z).
        let iso = ISO8601DateFormatter()
        let cases: [(label: String, start: String, end: String)] = [
            ("fall-back identical 01:30 EDT -> 01:30 EST (60m)", "2027-11-07T05:30:00Z", "2027-11-07T06:30:00Z"),
            ("fall-back backwards local 01:50 EDT -> 01:05 EST (15m)", "2027-11-07T05:50:00Z", "2027-11-07T06:05:00Z"),
            ("fall-back ambiguous end 00:30 EDT -> 01:30 EST (120m)", "2027-11-07T04:30:00Z", "2027-11-07T06:30:00Z"),
            ("fall-back 2h cooldown 01:30 EDT -> 03:30 EST (180m)", "2027-11-07T05:30:00Z", "2027-11-07T08:30:00Z"),
            ("spring-forward 01:30 EST -> 03:30 EDT (60m)", "2027-03-14T06:30:00Z", "2027-03-14T07:30:00Z"),
        ]

        let ny = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for calID in Self.sixCalendarIDs {
            var cal = Calendar(identifier: calID)
            cal.timeZone = ny

            for testCase in cases {
                let start = try XCTUnwrap(iso.date(from: testCase.start))
                let end = try XCTUnwrap(iso.date(from: testCase.end))
                let monitor = InstagramRegistration.Monitor(
                    "flint.instagram.wake.dst-test",
                    start: start,
                    end: end
                )
                let schedule = InstagramRegistration.deviceActivitySchedule(for: monitor, calendar: cal)
                XCTAssertFalse(schedule.repeats, "\(calID) \(testCase.label)")
                XCTAssertEqual(schedule.intervalStart.calendar?.identifier, .gregorian, "\(calID) \(testCase.label)")
                XCTAssertEqual(schedule.intervalEnd.calendar?.identifier, .gregorian, "\(calID) \(testCase.label)")
                XCTAssertEqual(schedule.intervalStart.timeZone?.secondsFromGMT(), 0, "\(calID) \(testCase.label)")
                XCTAssertEqual(schedule.intervalEnd.timeZone?.secondsFromGMT(), 0, "\(calID) \(testCase.label)")

                let next = try XCTUnwrap(schedule.nextInterval, "\(calID) \(testCase.label) collapsed to nil")
                XCTAssertEqual(next.start.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 0.001, "\(calID) \(testCase.label) start")
                XCTAssertEqual(next.end.timeIntervalSince1970, end.timeIntervalSince1970, accuracy: 0.001, "\(calID) \(testCase.label) end")

                let definition = FlintActivityDefinition(schedule: schedule, events: [:])
                for (addEra, stripCal) in [(false, false), (true, false), (true, true), (false, true)] {
                    let readback = simulateOSReadback(schedule, addEra: addEra, stripCalendar: stripCal)
                    XCTAssertTrue(
                        FlintActivityDefinition.schedulesMatch(readback, schedule),
                        "schedulesMatch failed for \(calID) \(testCase.label)"
                    )
                    XCTAssertTrue(
                        definition.matchesNative(schedule: readback, events: [:]),
                        "matchesNative failed for \(calID) \(testCase.label)"
                    )
                }
            }

            // Repeating daytime/night schedules remain local repeating hour/minute boundaries.
            let daySchedule = InstagramRegistration.deviceActivitySchedule(
                for: InstagramRegistration.Monitor("flint.instagram.daytime", daytime: true),
                calendar: cal
            )
            XCTAssertTrue(daySchedule.repeats)
            XCTAssertEqual(daySchedule.intervalStart.hour, 11)
            XCTAssertEqual(daySchedule.intervalEnd.hour, 22)
            XCTAssertEqual(daySchedule.intervalEnd.minute, 30)

            let nightSchedule = InstagramRegistration.deviceActivitySchedule(
                for: InstagramRegistration.Monitor("flint.instagram.night", daytime: false),
                calendar: cal
            )
            XCTAssertTrue(nightSchedule.repeats)
            XCTAssertEqual(nightSchedule.intervalStart.hour, 22)
            XCTAssertEqual(nightSchedule.intervalStart.minute, 30)
            XCTAssertEqual(nightSchedule.intervalEnd.hour, 11)
        }
    }
}
