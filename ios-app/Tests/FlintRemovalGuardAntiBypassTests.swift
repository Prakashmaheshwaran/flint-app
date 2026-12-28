import XCTest
import DeviceActivity
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// Regression tests for Priority P0 Anti-Bypass Batch 2 — App Deletion Guard Hardening:
///  - P0-4: `hardcoreOnly` covers Instagram Preset, Delayed Blocks, and Usage Cooldowns
///    (including legacy Codable backwards compatibility, deferred off, and Emergency Pass release).
///  - P0-5: Clock/timezone shifts keep active guards pending owner repair (`.keep`, never `.release`),
///    normalized `DateComponents` round-trips verify cleanly via `FlintActivityDefinition.schedulesMatch`,
///    crash-recovered sessions persist `lastRearmAt` in `finishInstallation`, and `FlintProtectionReconciler`
///    defers guard reconciliation until after domain repairs.
///  - P1-2: Raising an active Schedule, Sleep, Daily Time Limit, or Daily Open Limit to Hardcore
///    captures `removalGuard` + `hardcoreGeneration`.
///  - P1-3: `withConsent` uses a dedicated consent lock and captures both scopes even while
///    `FlintSessionTransitionLock` is contended.
///  - Luma Section 3: Scope-honesty disclosure copy names Instagram Preset, Delayed Blocks,
///    Usage Cooldowns, and open-ended Easy exclusion.
final class FlintRemovalGuardAntiBypassTests: XCTestCase {

    // MARK: - P0-4: hardcoreOnly covers strict no-early-stop rules + legacy Codable

    func testHardcoreOnlyCoversUsageCooldownDelayedBlockAndInstagramPreset() throws {
        // 1. Usage Cooldown under hardcoreOnly (allFinite OFF)
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let ctrl = rig.cooldownController()
            let added = try ctrl.addRule(name: "IG", selection: try rig.appSelection("ig"),
                                         usageMinutes: 5, cooldownMinutes: 25).get()
            rig.advance(310)
            _ = ctrl.reconcile(activity: added.meterActivity, event: added.thresholdEvent)

            let armed = rig.reconcileGuard()
            XCTAssertEqual(armed.decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
            XCTAssertNotNil(armed.hardcoreUntil)
            XCTAssertNil(armed.allFiniteUntil)

            // Deferred off waits until cooldown ends, then finalizes off cleanly.
            let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
            guard case .deferred = settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false) else {
                return XCTFail("Expected deferred off for active Usage Cooldown under hardcoreOnly")
            }
            rig.advance(25 * 60 + 5)
            _ = ctrl.reconcile()
            let released = rig.reconcileGuard()
            XCTAssertEqual(released.decision, .release)
            XCTAssertNil(rig.guardValue)
            XCTAssertFalse(settings.dualStatus().hardcore.enabled)
        }

        // 2. Delayed Block under hardcoreOnly (allFinite OFF)
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let ctrl = rig.delayedBlockController()
            _ = try ctrl.trigger(scopeName: "Social", selection: try rig.appSelection("ig"),
                                 graceMinutes: 3, blockMinutes: 20).get()
            let armed = rig.reconcileGuard()
            XCTAssertEqual(armed.decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
            XCTAssertNotNil(armed.hardcoreUntil)
            XCTAssertNil(armed.allFiniteUntil)

            // Emergency Pass releases cleanly.
            try rig.suspendWithEmergencyPass()
            let suspended = rig.reconcileGuard()
            XCTAssertEqual(suspended.decision, .release)
            XCTAssertNil(rig.guardValue)
        }

        // 3. Instagram Preset (night + cooldown) under hardcoreOnly (allFinite OFF)
        do {
            let night23 = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!
            let rig = try GuardBatch2Rig(now: night23); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let gen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
            let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-hardcore") as ApplicationToken)
            var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
            cycle.installing = false
            cycle.retired = false
            cycle.disabled = nil
            cycle.pending = false
            cycle.guardWindow = InstagramCycle.occurrence(rig.now, calendar: rig.calendar)
            cycle.guardAnchor = rig.instant
            cycle.removalGuard = true
            cycle.hardcoreGeneration = gen
            try rig.ledger.transaction { $0.instagram = cycle }.get()
            try rig.center.startMonitoring(.init(cycle.night), during: .init(
                intervalStart: DateComponents(hour: 22, minute: 30),
                intervalEnd: DateComponents(hour: 11, minute: 0),
                repeats: true
            ), events: [:])

            let armedNight = rig.reconcileGuard()
            XCTAssertEqual(armedNight.decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
            XCTAssertNotNil(armedNight.hardcoreUntil)
            XCTAssertNil(armedNight.allFiniteUntil)

            // Cooldown capture under hardcoreOnly
            let day15 = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!
            let rig2 = try GuardBatch2Rig(now: day15); defer { rig2.clean() }
            try rig2.optInHardcoreOnly()
            let gen2 = FlintRemovalGuardSettings.hardcoreGeneration(rig2.defaults)
            var cooling = InstagramCycle(token: tokenData, now: rig2.instant, calendar: rig2.calendar)
            cooling.installing = false; cooling.retired = false; cooling.pending = false
            let meter = cooling.meter; let event = cooling.event
            rig2.advance(300)
            cooling.advance(rig2.instant, calendar: rig2.calendar, activity: meter, threshold: event)
            XCTAssertTrue(cooling.cooling)
            cooling.cooldownRemovalGuard = true
            cooling.cooldownHardcoreGeneration = gen2
            cooling.wakeUnavailable = false
            try rig2.ledger.transaction { $0.instagram = cooling }.get()
            let reg = InstagramRegistration(cooling, calendar: rig2.calendar)
            let backup = try XCTUnwrap(reg.backup)
            let interval = try XCTUnwrap(backup.interval)
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            try rig2.center.startMonitoring(.init(backup.name), during: .init(
                intervalStart: rig2.calendar.dateComponents(fields, from: interval.start),
                intervalEnd: rig2.calendar.dateComponents(fields, from: interval.end),
                repeats: false
            ), events: [:])

            let armedCooldown = rig2.reconcileGuard()
            XCTAssertEqual(armedCooldown.decision, .deny)
            XCTAssertEqual(rig2.guardValue, true)
            XCTAssertNotNil(armedCooldown.hardcoreUntil)
            XCTAssertNil(armedCooldown.allFiniteUntil)
        }
    }

    func testLegacyCodableRecordsWithoutRemovalGuardFieldsDecodeCleanly() throws {
        let now = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!
        let instant = FlintLedgerInstant(wall: now, monotonic: 1000, bootID: "boot-1")
        let sel = try JSONEncoder().encode(FamilyActivitySelection())

        // Usage cooldown legacy decode (stripping removalGuard / hardcoreGeneration)
        let rule = FlintUsageCooldownRule(name: "Legacy", selectionData: sel, usageMinutes: 5, cooldownMinutes: 25, now: instant)
        var ruleObj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(rule)) as? [String: Any])
        ruleObj.removeValue(forKey: "removalGuard")
        ruleObj.removeValue(forKey: "hardcoreGeneration")
        let decodedRule = try JSONDecoder().decode(FlintUsageCooldownRule.self,
                                                   from: JSONSerialization.data(withJSONObject: ruleObj))
        XCTAssertNil(decodedRule.removalGuard)
        XCTAssertNil(decodedRule.hardcoreGeneration)

        // Delayed block legacy decode
        let block = FlintDelayedBlock(scopeName: "Legacy", selectionData: sel, graceMinutes: 3, blockMinutes: 15,
                                      now: instant, calendar: Calendar(identifier: .gregorian))
        var blockObj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(block)) as? [String: Any])
        blockObj.removeValue(forKey: "removalGuard")
        blockObj.removeValue(forKey: "hardcoreGeneration")
        let decodedBlock = try JSONDecoder().decode(FlintDelayedBlock.self,
                                                    from: JSONSerialization.data(withJSONObject: blockObj))
        XCTAssertNil(decodedBlock.removalGuard)
        XCTAssertNil(decodedBlock.hardcoreGeneration)

        // Instagram cycle legacy decode
        let cycle = InstagramCycle(token: Data([1, 2, 3]), now: instant, calendar: Calendar(identifier: .gregorian))
        var cycleObj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cycle)) as? [String: Any])
        for key in ["removalGuard", "hardcoreGeneration", "cooldownRemovalGuard", "cooldownHardcoreGeneration"] {
            cycleObj.removeValue(forKey: key)
        }
        let decodedCycle = try JSONDecoder().decode(InstagramCycle.self,
                                                    from: JSONSerialization.data(withJSONObject: cycleObj))
        XCTAssertNil(decodedCycle.removalGuard)
        XCTAssertNil(decodedCycle.hardcoreGeneration)
        XCTAssertNil(decodedCycle.cooldownRemovalGuard)
        XCTAssertNil(decodedCycle.cooldownHardcoreGeneration)
    }

    // MARK: - P0-5: Clock/timezone shift keeps pending repair, normalized DateComponents, finishInstallation

    func testClockAndTimezoneShiftsReturnKeepPendingRepairAcrossDomains() throws {
        // (a) Active Easy allFinite Focus Session: timezone shift keeps guard intact.
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            let consent = try rig.optInAllFinite()
            let end = rig.now.addingTimeInterval(1800)
            let plan = FlintSessionAutoClearPlan.make(start: rig.now, end: end, calendar: rig.calendar)
            let session = FlintActiveSession(
                id: "S-tz", name: "Focus", startedAt: rig.now, endsAt: end, breakLevel: .easy,
                monitorName: "flint.session.Stz", monotonicStart: rig.monotonic, bootSessionID: rig.boot,
                autoClearTimeZoneID: plan.timeZoneIdentifier, autoClearUTCOffset: plan.utcOffsetAtEnd,
                usesEndWarning: plan.usesEndWarning, contractVersion: 1, plannedDuration: 1800,
                startRequestID: "req-tz", allFiniteGuard: consent
            ).checkpointed(clock: rig.clock)
            try rig.ledger.transaction { state in
                try state.sessionAuthority?.install(session, selection: Data(), source: .manual,
                    operationID: "req-tz", fingerprint: "fp", expectedRevision: 0, at: rig.instant)
                try state.sessionAuthority?.markApplied(session)
            }.get()
            rig.store.active = session
            try rig.center.startMonitoring(.init(session.monitorName), during: .init(
                intervalStart: plan.intervalStart, intervalEnd: plan.intervalEnd, repeats: false, warningTime: plan.warningTime
            ), events: [:])

            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            // Timezone changes +5h before session layer repairs: MUST keep (never release).
            rig.tz = TimeZone(secondsFromGMT: 5 * 3600)!
            let shifted = rig.reconcileGuard()
            XCTAssertEqual(shifted.decision, .keep)
            XCTAssertEqual(rig.guardValue, true)
        }

        // (b) Active Delayed Block: wall shift keeps guard intact pending repair.
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let ctrl = rig.delayedBlockController()
            _ = try ctrl.trigger(scopeName: "Social", selection: try rig.appSelection("ig"),
                                 graceMinutes: 3, blockMinutes: 20).get()
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            // Wall jumps +1h (same boot, monotonic +10s) before delayedBlock reconciles.
            rig.now = rig.now.addingTimeInterval(3610)
            rig.monotonic += 10
            let shifted = rig.reconcileGuard()
            XCTAssertEqual(shifted.decision, .keep)
            XCTAssertEqual(rig.guardValue, true)
        }

        // (c) Active Usage Cooldown: timezone shift keeps guard intact pending repair.
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let ctrl = rig.cooldownController()
            let rule = try ctrl.addRule(name: "IG", selection: try rig.appSelection("ig"),
                                        usageMinutes: 5, cooldownMinutes: 25).get()
            rig.advance(310)
            _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            rig.tz = TimeZone(secondsFromGMT: -7 * 3600)!
            let shifted = rig.reconcileGuard()
            XCTAssertEqual(shifted.decision, .keep)
            XCTAssertEqual(rig.guardValue, true)
        }
    }

    func testNormalizedDateComponentsRoundTripVerifiesWhileRejectingTamperedYear() throws {
        let cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 0)!
        let expected = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 22, minute: 30),
            intervalEnd: DateComponents(hour: 11, minute: 0),
            repeats: true,
            warningTime: DateComponents(minute: 10)
        )
        let osRoundTripped = DeviceActivitySchedule(
            intervalStart: DateComponents(calendar: cal, timeZone: tz, hour: 22, minute: 30, second: 0),
            intervalEnd: DateComponents(calendar: cal, timeZone: tz, hour: 11, minute: 0, second: 0),
            repeats: true,
            warningTime: DateComponents(calendar: cal, timeZone: tz, minute: 10, second: 0)
        )
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(osRoundTripped, expected))

        let tamperedYear = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 22, minute: 30),
            intervalEnd: DateComponents(year: 2031, hour: 11, minute: 0),
            repeats: true,
            warningTime: DateComponents(minute: 10)
        )
        XCTAssertFalse(FlintActivityDefinition.schedulesMatch(tamperedYear, expected))

        // End-to-end reconciler check with OS-normalized DateComponents on an active session.
        let rig = try GuardBatch2Rig(); defer { rig.clean() }
        let consent = try rig.optInAllFinite()
        let end = rig.now.addingTimeInterval(1800)
        let plan = FlintSessionAutoClearPlan.make(start: rig.now, end: end, calendar: rig.calendar)
        let session = FlintActiveSession(
            id: "S-norm", name: "Focus", startedAt: rig.now, endsAt: end, breakLevel: .easy,
            monitorName: "flint.session.Snorm", monotonicStart: rig.monotonic, bootSessionID: rig.boot,
            autoClearTimeZoneID: plan.timeZoneIdentifier, autoClearUTCOffset: plan.utcOffsetAtEnd,
            usesEndWarning: plan.usesEndWarning, contractVersion: 1, plannedDuration: 1800,
            startRequestID: "req-norm", allFiniteGuard: consent
        ).checkpointed(clock: rig.clock)
        try rig.ledger.transaction { state in
            try state.sessionAuthority?.install(session, selection: Data(), source: .manual,
                operationID: "req-norm", fingerprint: "fp", expectedRevision: 0, at: rig.instant)
            try state.sessionAuthority?.markApplied(session)
        }.get()
        rig.store.active = session
        var normStart = plan.intervalStart; normStart.calendar = cal; normStart.timeZone = tz; normStart.second = normStart.second ?? 0
        var normEnd = plan.intervalEnd; normEnd.calendar = cal; normEnd.timeZone = tz; normEnd.second = normEnd.second ?? 0
        try rig.center.startMonitoring(.init(session.monitorName), during: .init(
            intervalStart: normStart, intervalEnd: normEnd, repeats: false, warningTime: plan.warningTime
        ), events: [:])

        XCTAssertEqual(rig.reconcileGuard().decision, .deny)
    }

    func testFinishInstallationPersistsLastRearmAtSoCrashRecoveredSessionPassesValidSessionWake() throws {
        let rig = try GuardBatch2Rig(); defer { rig.clean() }
        let consent = try rig.optInAllFinite()
        let end = rig.now.addingTimeInterval(1800)
        let plan = FlintSessionAutoClearPlan.make(start: rig.now, end: end, calendar: rig.calendar)
        let session = FlintActiveSession(
            id: "S-crash", name: "Crash", startedAt: rig.now, endsAt: end, breakLevel: .easy,
            monitorName: "flint.session.Scrash", monotonicStart: rig.monotonic, bootSessionID: rig.boot,
            autoClearTimeZoneID: plan.timeZoneIdentifier, autoClearUTCOffset: plan.utcOffsetAtEnd,
            usesEndWarning: plan.usesEndWarning, contractVersion: 1, plannedDuration: 1800,
            startRequestID: "req-crash", allFiniteGuard: consent
        ).checkpointed(clock: rig.clock)
        let selData = try JSONEncoder().encode(try rig.appSelection("ig"))
        try rig.ledger.transaction { state in
            try state.sessionAuthority?.install(session, selection: selData, source: .manual,
                operationID: "req-crash", fingerprint: "fp", expectedRevision: 0, at: rig.instant)
        }.get()

        // Crash before registration; recover 120s later.
        rig.advance(120)
        let registrar = GuardBatch2Registrar()
        let sessionEnv = FlintSessionEnvironment(
            store: { rig.store }, shield: GuardBatch2Shield(), webRestrictions: GuardBatch2Web(),
            registrar: registrar, isAuthorized: { true }, clock: rig.clock,
            healthDefaults: { rig.defaults }, ledger: { rig.ledger },
            publishStatus: {}, transitionLock: { FlintSessionTransitionLock(directory: rig.dir, timeout: 0.2) },
            reconcileRemovalGuard: {}
        )
        let resolved = FlintSessionPersistence(environment: sessionEnv).resolve(in: rig.store)
        XCTAssertTrue(resolved.available)
        XCTAssertEqual(resolved.session?.lastRearmAt, FlintSessionAutoClearPlan.wholeSecond(atOrAfter: rig.now))

        let recoveredPlan = try XCTUnwrap(registrar.held[session.monitorName])
        try rig.center.startMonitoring(.init(session.monitorName), during: .init(
            intervalStart: recoveredPlan.intervalStart, intervalEnd: recoveredPlan.intervalEnd,
            repeats: false, warningTime: recoveredPlan.warningTime
        ), events: [:])
        XCTAssertEqual(rig.reconcileGuard().decision, .deny)
    }

    @MainActor
    func testProtectionReconcilerRunsRemovalGuardStrictlyAfterAllDomainRepairs() async {
        var order: [String] = []
        struct OrderedLayer: FlintProtectionLayer {
            let domain: String
            let record: () -> Void
            func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
                record()
                return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
            }
        }
        let engine = FlintProtectionReconciler(layers: [
            OrderedLayer(domain: "session") { order.append("session") },
            OrderedLayer(domain: "schedules") { order.append("schedules") },
            OrderedLayer(domain: "limits") { order.append("limits") },
            OrderedLayer(domain: "openLimits") { order.append("openLimits") },
            OrderedLayer(domain: "usageCooldowns") { order.append("usageCooldowns") },
            OrderedLayer(domain: "delayedBlock") { order.append("delayedBlock") },
            OrderedLayer(domain: "removalGuard") { order.append("removalGuard") }
        ], persist: { _ in }, prepare: { order.append("prepare") })
        _ = await engine.reconcile(trigger: .timeZoneChange)
        XCTAssertEqual(order.last, "removalGuard")
        XCTAssertEqual(order, ["prepare", "session", "schedules", "limits", "openLimits", "usageCooldowns", "delayedBlock", "removalGuard"])
    }

    // MARK: - P1-2: Raising active Schedule, Sleep, Daily Time Limit, and Open Limit to Hardcore

    func testRaisingActiveScheduleSleepLimitAndOpenLimitToHardcoreCapturesRemovalGuard() throws {
        // 1. Active Schedule raised from Easy -> Hardcore
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)
            let rule = FlintScheduleRule(
                id: "sched-raise", name: "Work",
                schedule: .init(startHour: 14, startMinute: 0, endHour: 17, endMinute: 0),
                breakLevel: .easy, selection: try rig.appSelection("ig"), enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            XCTAssertEqual(arbiter.upsert(rule, creating: true), .applied)
            var saved = try XCTUnwrap(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: rig.defaults, migrating: false)?.first)
            XCTAssertNotEqual(saved.protection?.removalGuard, true)

            saved.breakLevel = .hardcore
            guard case let .confirmationRequired(ticket, true) = arbiter.upsert(saved) else {
                return XCTFail("Expected confirmationRequired raising Schedule to Hardcore")
            }
            XCTAssertEqual(arbiter.upsert(saved, confirmation: ticket), .applied)
            let raised = try XCTUnwrap(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: rig.defaults, migrating: false)?.first)
            XCTAssertEqual(raised.protection?.removalGuard, true)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        }

        // 2. Active Sleep rule (night window) raised from Harder -> Hardcore
        do {
            let night23 = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!
            let rig = try GuardBatch2Rig(now: night23); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)
            let sleepConfig = FlintSleepConfig(enabled: true, sleepAssist: .fullAssist, morningAssist: .off,
                                               nightBreakLevel: .harder, revision: 1)
            let sleepData1 = try JSONEncoder().encode(sleepConfig)
            let sleepRule = FlintScheduleRule(
                id: FlintSleepRulesController.nightID, name: "Sleep",
                schedule: .init(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
                breakLevel: .harder, selection: try rig.appSelection("ig"), enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            XCTAssertEqual(arbiter.mutate([.init(id: sleepRule.id, proposed: sleepRule, action: .edit,
                                                 expectedRevision: 1, creating: true)],
                                          confirmation: nil, sleepData: sleepData1), .applied)
            var saved = try XCTUnwrap(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: rig.defaults, migrating: false)?.first)
            XCTAssertNotEqual(saved.protection?.removalGuard, true)

            saved.breakLevel = .hardcore
            var nextSleep = sleepConfig; nextSleep.nightBreakLevel = .hardcore; nextSleep.revision = 2
            let sleepData2 = try JSONEncoder().encode(nextSleep)
            guard case let .confirmationRequired(ticket, true) = arbiter.mutate(
                [.init(id: saved.id, proposed: saved, action: .edit, expectedRevision: saved.revision)],
                confirmation: nil, sleepData: sleepData2
            ) else { return XCTFail("Expected confirmationRequired raising Sleep to Hardcore") }
            XCTAssertEqual(arbiter.mutate(
                [.init(id: saved.id, proposed: saved, action: .edit, expectedRevision: saved.revision)],
                confirmation: ticket, sleepData: sleepData2
            ), .applied)
            let raised = try XCTUnwrap(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: rig.defaults, migrating: false)?.first)
            XCTAssertEqual(raised.protection?.removalGuard, true)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        }

        // 3. Active Daily Time Limit raised from Easy -> Hardcore
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)
            let limit = FlintLimitRule(id: "lim-raise", name: "Social", thresholdMinutes: 30,
                                       selection: try rig.appSelection("ig"), breakLevel: .easy,
                                       enabled: true, protection: .init(timeZoneID: "UTC"))
            XCTAssertEqual(arbiter.upsert(limit, creating: true), .applied)
            var saved = try XCTUnwrap(FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: rig.defaults, migrating: false)?.first)
            saved.breakLevel = .hardcore
            guard case let .confirmationRequired(ticket, true) = arbiter.upsert(saved) else {
                return XCTFail("Expected confirmationRequired raising Limit to Hardcore")
            }
            XCTAssertEqual(arbiter.upsert(saved, confirmation: ticket), .applied)
            let raised = try XCTUnwrap(FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: rig.defaults, migrating: false)?.first)
            XCTAssertEqual(raised.protection?.removalGuard, true)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        }

        // 4. Active Daily Open Limit raised from Harder -> Hardcore
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)
            let open = FlintOpenLimitRule(id: "open-raise", name: "Social", opensAllowed: 3,
                                          selection: try rig.appSelection("ig"), breakLevel: .harder,
                                          enabled: true, protection: .init(timeZoneID: "UTC"))
            XCTAssertEqual(arbiter.upsert(open, creating: true), .applied)
            var saved = try XCTUnwrap(FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: rig.defaults, migrating: false)?.first)
            saved.breakLevel = .hardcore
            guard case let .confirmationRequired(ticket, true) = arbiter.upsert(saved) else {
                return XCTFail("Expected confirmationRequired raising Open Limit to Hardcore")
            }
            XCTAssertEqual(arbiter.upsert(saved, confirmation: ticket), .applied)
            let raised = try XCTUnwrap(FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: rig.defaults, migrating: false)?.first)
            XCTAssertEqual(raised.protection?.removalGuard, true)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        }
    }

    // MARK: - P1-3: Consent capture survives session transition contention

    func testConsentCaptureSurvivesSessionTransitionLockContention() throws {
        let rig = try GuardBatch2Rig(); defer { rig.clean() }
        try rig.optInHardcoreOnly()
        let finiteConsent = try rig.optInAllFinite()

        // Hold `FlintSessionTransitionLock` (`session.lock`) in the same directory to simulate
        // heavy cross-process session transition contention!
        let sessionLock = FlintSessionTransitionLock(directory: rig.dir, timeout: 0.2)
        let hold = try XCTUnwrap(sessionLock.acquire())
        defer { hold.end() }

        // Confirm `session.lock` IS genuinely contended.
        let competing = FlintSessionTransitionLock(directory: rig.dir, timeout: 0.05)
        XCTAssertNil(competing.acquire(), "session.lock must be held during this contention test")

        // `withConsent` uses its dedicated consent lock, so BOTH scopes capture without collapsing to nil!
        let captured = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir, timeout: 0.5) { $0 }
        XCTAssertTrue(captured.hardcore)
        XCTAssertEqual(captured.finite, finiteConsent)
    }

    // MARK: - Luma Section 3: Disclosure scope honesty

    func testLumaSection3DisclosuresReflectStrictRuleCoverageAndEasyExclusion() {
        XCTAssertEqual(
            FlintRemovalGuardSettings.disclosure,
            "Flint will ask Screen Time to block deleting any app on this iPhone, including Flint, while a strict block is active. This covers Hardcore focus sessions, schedules, Sleep, and limits, plus Instagram Preset, Delayed Blocks, and Usage Cooldowns. Turning this off waits until active strict blocks end. Using an available Emergency Pass releases it, and you can revoke Flint’s access in iOS Settings → Screen Time at any time. Results vary by iOS version."
        )
        XCTAssertEqual(
            FlintRemovalGuardSettings.allFiniteDisclosure,
            "Flint will ask Screen Time to block deleting any app on this iPhone, including Flint, during any timed block—including Easy, Harder, and Hardcore focus sessions, schedules, Sleep, limits, Instagram Preset, Delayed Blocks (from the start of grace), and Usage Cooldowns. Open-ended Easy focus without an end time is excluded. Turning this off waits until active blocks end. Using an available Emergency Pass releases it, and you can revoke Flint’s access in iOS Settings → Screen Time at any time. Results vary by iOS version."
        )
    }

    // MARK: - Batch 2 Hold Fixes (B1, B2, B3a, B3b, B5, schedule & past-activity hardening)

    /// Blocker 1: `guardWindow` must not roll over on raw wall-clock jumps (forward past 11:00
    /// after deferred-off, or backward before `disclosedAt`) before monotonic expiry of the prior window.
    func testInstagramGuardWindowDoesNotRollOverOnWallClockJump() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let night23 = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!
        let rig = try GuardBatch2Rig(now: night23); defer { rig.clean() }
        try rig.optInHardcoreOnly()
        let finiteConsent = try rig.optInAllFinite()
        let hardcoreGen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-b1") as ApplicationToken)

        var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
        cycle.installing = false; cycle.retired = false; cycle.disabled = nil; cycle.pending = false
        let initialWindow = try XCTUnwrap(InstagramCycle.occurrence(rig.now, calendar: rig.calendar))
        let initialAnchor = rig.instant
        cycle.guardWindow = initialWindow
        cycle.guardAnchor = initialAnchor
        cycle.removalGuard = true
        cycle.hardcoreGeneration = hardcoreGen
        cycle.allFiniteGuard = finiteConsent
        try rig.ledger.transaction { $0.instagram = cycle }.get()
        try rig.center.startMonitoring(.init(cycle.night), during: .init(
            intervalStart: DateComponents(hour: 22, minute: 30),
            intervalEnd: DateComponents(hour: 11, minute: 0),
            repeats: true
        ), events: [:])

        XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        XCTAssertEqual(rig.guardValue, true)

        // Queue deferred-off on both scopes so any premature rollover would capture false/nil.
        let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
        guard case .deferred = settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false),
              case .deferred = settings.request(scope: .allFiniteActiveBlocks, enabled: false, disclosureAccepted: false) else {
            return XCTFail("Expected deferred off for active Instagram guardWindow")
        }
        let offConsent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }
        XCTAssertFalse(offConsent.hardcore)
        XCTAssertNil(offConsent.finite)

        // (a) Forward wall jump +13h past 11:00 with only +10s monotonic elapsed: MUST NOT roll over.
        rig.now = night23.addingTimeInterval(13 * 3600)
        rig.monotonic += 10
        let afterForward = try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
            return state.instagram
        }.get()
        XCTAssertEqual(afterForward?.guardWindow, initialWindow)
        XCTAssertEqual(afterForward?.guardAnchor, initialAnchor)
        XCTAssertEqual(afterForward?.removalGuard, true)
        XCTAssertEqual(afterForward?.allFiniteGuard, finiteConsent)
        XCTAssertEqual(rig.reconcileGuard().decision, .keep)
        XCTAssertEqual(rig.guardValue, true)

        // (a2) Same forward wall jump +13h under iOS 27 boottime: shift (monotonic +10s): MUST NOT roll over.
        rig.boot = "boottime:1798359200"
        try rig.ledger.transaction { state in
            state.instagram?.guardAnchor = FlintLedgerInstant(wall: initialAnchor.wall, monotonic: initialAnchor.monotonic, bootID: "boottime:1798359200")
        }.get()
        rig.now = night23.addingTimeInterval(13 * 3600)
        rig.monotonic = initialAnchor.monotonic + 20
        rig.boot = "boottime:\(1798359200 + 13 * 3600 - 20)"
        let afterBoottimeJump = try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
            return state.instagram
        }.get()
        XCTAssertEqual(afterBoottimeJump?.guardWindow, initialWindow)
        XCTAssertEqual(afterBoottimeJump?.removalGuard, true)
        XCTAssertEqual(afterBoottimeJump?.allFiniteGuard, finiteConsent)
        XCTAssertEqual(rig.reconcileGuard().decision, .keep)
        XCTAssertEqual(rig.guardValue, true)

        // Restore real boot for (b) and (c).
        rig.boot = "boot-1"
        try rig.ledger.transaction { state in
            state.instagram?.guardAnchor = initialAnchor
        }.get()

        // (b) Backward wall jump -24h before disclosedAt: MUST NOT roll over.
        rig.now = night23.addingTimeInterval(-24 * 3600)
        rig.monotonic += 10
        let afterBackward = try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
            return state.instagram
        }.get()
        XCTAssertEqual(afterBackward?.guardWindow, initialWindow)
        XCTAssertEqual(afterBackward?.guardAnchor, initialAnchor)
        XCTAssertEqual(afterBackward?.removalGuard, true)
        XCTAssertEqual(afterBackward?.allFiniteGuard, finiteConsent)
        XCTAssertEqual(rig.reconcileGuard().decision, .keep)
        XCTAssertEqual(rig.guardValue, true)

        // (c) Legitimate monotonic expiry past 11:00 (priorSpan = 12h, advance 12h05m): MUST roll over and release.
        rig.now = night23.addingTimeInterval(12 * 3600 + 300)
        rig.monotonic = initialAnchor.monotonic + 12 * 3600 + 300
        let afterExpiry = try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
            return state.instagram
        }.get()
        XCTAssertEqual(afterExpiry?.guardWindow, InstagramCycle.occurrence(rig.now, calendar: rig.calendar))
        XCTAssertEqual(afterExpiry?.removalGuard, false)
        XCTAssertNil(afterExpiry?.allFiniteGuard)
        XCTAssertEqual(rig.reconcileGuard().decision, .release)
        XCTAssertNil(rig.guardValue)
    }

    /// Blocker 2: A normal 20ms backward NTP slew with fractional cooldown `wake`/`cooldownEnd`
    /// must stay `.deny` (never fail-open `.release` on Instagram Cooldown or strand `.keep` on Usage Cooldown).
    func testTwentyMillisecondNTPSlewWithFractionalWakePreservesDenyOnInstagramAndUsageCooldown() throws {
        // (a) Instagram Cooldown with fractional start (.010s -> wake ends at .010s, ceil(wake) is +0.990s)
        for useSuccessorWake in [false, true] {
            let start = Date(timeIntervalSince1970: 1_793_199_600.010) // 2026-10-28T15:00:00.010Z
            let rig = try GuardBatch2Rig(now: start); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let gen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
            let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-b2") as ApplicationToken)

            var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
            cycle.installing = false; cycle.retired = false; cycle.pending = false
            let meter = cycle.meter; let event = cycle.event
            rig.advance(300)
            cycle.advance(rig.instant, calendar: rig.calendar, activity: meter, threshold: event)
            XCTAssertTrue(cycle.cooling)
            cycle.cooldownRemovalGuard = true
            cycle.cooldownHardcoreGeneration = gen
            cycle.wakeUnavailable = false
            try rig.ledger.transaction { $0.instagram = cycle }.get()

            let reg = InstagramRegistration(cycle, calendar: rig.calendar)
            let monitor = useSuccessorWake ? try XCTUnwrap(reg.meters.first) : try XCTUnwrap(reg.backup)
            let interval = try XCTUnwrap(monitor.interval)
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            try rig.center.startMonitoring(.init(monitor.name), during: .init(
                intervalStart: rig.calendar.dateComponents(fields, from: interval.start),
                intervalEnd: rig.calendar.dateComponents(fields, from: interval.end),
                repeats: false
            ), events: [:])

            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            // 20ms backward NTP slew: monotonic +10.000s, wall +9.980s.
            rig.monotonic += 10.000
            rig.now = rig.now.addingTimeInterval(9.980)
            let afterSlew = rig.reconcileGuard()
            XCTAssertEqual(afterSlew.decision, .deny, "20ms NTP slew must not fail-open or strand keep (successor=\(useSuccessorWake))")
            XCTAssertEqual(rig.guardValue, true)

            // Genuine 5s wall jump still enters pendingRepair (.keep, never .release).
            rig.now = rig.now.addingTimeInterval(5.0)
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)
        }

        // (b) Usage Cooldown with fractional cooldownEnd (.010s -> meterWindowStart is ceil = +0.990s)
        do {
            let start = Date(timeIntervalSince1970: 1_793_199_600.010)
            let rig = try GuardBatch2Rig(now: start); defer { rig.clean() }
            try rig.optInHardcoreOnly()
            let ctrl = rig.cooldownController()
            let added = try ctrl.addRule(name: "IG", selection: try rig.appSelection("cd-b2"),
                                         usageMinutes: 5, cooldownMinutes: 25).get()
            rig.advance(310)
            _ = ctrl.reconcile(activity: added.meterActivity, event: added.thresholdEvent)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            // 20ms backward NTP slew: monotonic +10.000s, wall +9.980s.
            rig.monotonic += 10.000
            rig.now = rig.now.addingTimeInterval(9.980)
            _ = ctrl.reconcile()
            let afterSlew = rig.reconcileGuard()
            XCTAssertEqual(afterSlew.decision, .deny, "20ms NTP slew must not strand Usage Cooldown in .keep")
            XCTAssertEqual(rig.guardValue, true)
        }
    }

    /// Blocker 3a: Reboot within an active Instagram Night `guardWindow` re-anchors `guardAnchor`
    /// with bounded remaining time so guard stays `.deny` and deferred-off is never stuck `.unavailable`.
    func testInstagramNightRebootWithinGuardWindowReanchorsBoundedAndUnblocksDeferredOff() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let night23 = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!
        let rig = try GuardBatch2Rig(now: night23); defer { rig.clean() }
        try rig.optInHardcoreOnly()
        let finiteConsent = try rig.optInAllFinite()
        let gen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-b3a") as ApplicationToken)

        var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
        cycle.installing = false; cycle.retired = false; cycle.disabled = nil; cycle.pending = false
        let initialWindow = try XCTUnwrap(InstagramCycle.occurrence(rig.now, calendar: rig.calendar))
        cycle.guardWindow = initialWindow
        cycle.guardAnchor = rig.instant
        cycle.removalGuard = true
        cycle.hardcoreGeneration = gen
        cycle.allFiniteGuard = finiteConsent
        try rig.ledger.transaction { $0.instagram = cycle }.get()
        try rig.center.startMonitoring(.init(cycle.night), during: .init(
            intervalStart: DateComponents(hour: 22, minute: 30),
            intervalEnd: DateComponents(hour: 11, minute: 0),
            repeats: true
        ), events: [:])
        XCTAssertEqual(rig.reconcileGuard().decision, .deny)

        // Confirmed reboot 2h later within the same guardWindow (Day 2 01:00Z, boot-2, monotonic 120).
        rig.now = night23.addingTimeInterval(2 * 3600)
        rig.monotonic = 120
        rig.boot = "boot-2"
        let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }
        let afterReboot = try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
            return state.instagram
        }.get()

        XCTAssertEqual(afterReboot?.guardWindow, initialWindow)
        XCTAssertEqual(afterReboot?.guardAnchor?.bootID, "boot-2")
        XCTAssertEqual(afterReboot?.guardAnchor?.monotonic, 120)
        XCTAssertEqual(afterReboot?.removalGuard, true)
        XCTAssertEqual(afterReboot?.allFiniteGuard, finiteConsent)
        XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        XCTAssertEqual(rig.guardValue, true)

        // Deferred-off works cleanly instead of returning `.unavailable`.
        let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
        XCTAssertEqual(
            settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false),
            .deferred(until: initialWindow.end)
        )

        // Second confirmed reboot with backward wall clock (-4h to 21:00Z): remaining stays bounded <= 10h!
        rig.now = night23.addingTimeInterval(-2 * 3600)
        rig.monotonic = 60
        rig.boot = "boot-3"
        let afterRollbackReboot = try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
            return state.instagram
        }.get()
        let reanchoredWall = try XCTUnwrap(afterRollbackReboot?.guardAnchor?.wall)
        let boundedRemaining = initialWindow.end.timeIntervalSince(reanchoredWall)
        XCTAssertEqual(afterRollbackReboot?.guardAnchor?.bootID, "boot-3")
        XCTAssertLessThanOrEqual(boundedRemaining, 10 * 3600 + 0.001, "Rollback across reboot must never extend remaining guardWindow")
    }

    /// Blocker 3b: On iOS 27, a sub-1s NTP step crossing `tv_sec` shifts `boottime:<sec>` without
    /// triggering >1s wall repair; guard reconciler and advance() must not strand `.keep` or rotate generation.
    func testSubSecondBoottimeStepDoesNotStrandKeepOrRotateGeneration() throws {
        // (a) Usage Cooldown under iOS 27 boottime: fallback
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            rig.boot = "boottime:1798359200"
            try rig.optInHardcoreOnly()
            let ctrl = rig.cooldownController()
            let added = try ctrl.addRule(name: "IG", selection: try rig.appSelection("cd-b3b"),
                                         usageMinutes: 5, cooldownMinutes: 25).get()
            rig.advance(310)
            _ = ctrl.reconcile(activity: added.meterActivity, event: added.thresholdEvent)
            let before = try XCTUnwrap(ctrl.rules().first)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            // +20ms NTP step crosses boottime tv_sec boundary (same boot, monotonic +10s, wall +10.02s).
            rig.monotonic += 10.0
            rig.now = rig.now.addingTimeInterval(10.02)
            rig.boot = "boottime:1798359201"

            // Even before advance(), reconciler stays .deny (not stranded .keep).
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            // Reconcile re-anchors boottime: without rotating monitor generation.
            _ = ctrl.reconcile()
            let after = try XCTUnwrap(ctrl.rules().first)
            XCTAssertEqual(after.generation, before.generation)
            XCTAssertEqual(after.anchor.bootID, "boottime:1798359201")
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        }

        // (b) Delayed Block under iOS 27 boottime: fallback
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            rig.boot = "boottime:1798359200"
            try rig.optInHardcoreOnly()
            let ctrl = rig.delayedBlockController()
            _ = try ctrl.trigger(scopeName: "Social", selection: try rig.appSelection("db-b3b"),
                                 graceMinutes: 3, blockMinutes: 20).get()
            let before = try XCTUnwrap(try rig.ledger.peek().get().delayedBlock)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            rig.monotonic += 10.0
            rig.now = rig.now.addingTimeInterval(10.02)
            rig.boot = "boottime:1798359201"
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            let after = try rig.ledger.transaction { state -> FlintDelayedBlock? in
                state.delayedBlock?.advance(at: rig.instant, calendar: rig.calendar)
                return state.delayedBlock
            }.get()
            XCTAssertEqual(after?.generation, before.generation)
            XCTAssertEqual(after?.anchor.bootID, "boottime:1798359201")
            XCTAssertEqual(after?.needsRepair, false)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        }

        // (c) Instagram Night under iOS 27 boottime: fallback + negative check (>1s skew stays .keep)
        do {
            let night23 = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!
            let rig = try GuardBatch2Rig(now: night23); defer { rig.clean() }
            rig.boot = "boottime:1798359200"
            try rig.optInHardcoreOnly()
            let gen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
            let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-b3b") as ApplicationToken)
            var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
            cycle.installing = false; cycle.retired = false; cycle.pending = false
            cycle.guardWindow = InstagramCycle.occurrence(rig.now, calendar: rig.calendar)
            cycle.guardAnchor = rig.instant
            cycle.removalGuard = true
            cycle.hardcoreGeneration = gen
            try rig.ledger.transaction { $0.instagram = cycle }.get()
            try rig.center.startMonitoring(.init(cycle.night), during: .init(
                intervalStart: DateComponents(hour: 22, minute: 30),
                intervalEnd: DateComponents(hour: 11, minute: 0),
                repeats: true
            ), events: [:])
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            rig.monotonic += 10.0
            rig.now = rig.now.addingTimeInterval(10.02)
            rig.boot = "boottime:1798359201"
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            if #available(iOS 17.4, *) {
                let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }
                let after = try rig.ledger.transaction { state -> InstagramCycle? in
                    FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
                    return state.instagram
                }.get()
                XCTAssertEqual(after?.guardAnchor?.bootID, "boottime:1798359201")
                XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            }

            // Large wall skew (+10s) with shifted boottime: must still return .keep (not accepted as NTP jitter).
            rig.monotonic += 5.0
            rig.now = rig.now.addingTimeInterval(15.0)
            rig.boot = "boottime:1798359211"
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
        }
    }

    /// Blocker 5: When a single delayed `advance()` expires one Instagram cooldown and enters the
    /// next cooldown in the same call, `cooldownRemovalGuard`/`cooldownHardcoreGeneration`/`cooldownGuard`
    /// must be captured (mirroring Usage Cooldown `!wasActiveCooldown`).
    func testInstagramConsecutiveCooldownInSingleAdvanceCapturesRemovalGuard() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let day15 = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!
        let rig = try GuardBatch2Rig(now: day15); defer { rig.clean() }
        try rig.optInHardcoreOnly()
        let finiteConsent = try rig.optInAllFinite()
        let gen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
        let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-b5") as ApplicationToken)

        var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
        cycle.installing = false; cycle.retired = false; cycle.pending = false
        cycle.guardWindow = InstagramCycle.occurrence(rig.now, calendar: rig.calendar)
        cycle.guardAnchor = rig.instant
        let firstMeter = cycle.meter; let firstEvent = cycle.event
        try rig.ledger.transaction { $0.instagram = cycle }.get()

        // Enter Cooldown #1 after 5 minutes of usage.
        rig.advance(305)
        let cd1 = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent,
                                        activity: firstMeter, threshold: firstEvent)
            return state.instagram
        }.get())
        XCTAssertTrue(cd1.cooling)
        XCTAssertEqual(cd1.cooldownGuard, finiteConsent)
        XCTAssertEqual(cd1.cooldownRemovalGuard, true)
        XCTAssertEqual(cd1.cooldownHardcoreGeneration, gen)

        // Advance past Cooldown #1 (25m) + 5m of successor usage (total 30m05s) without intermediate reconcile,
        // and deliver the successor threshold event in one delayed advance().
        let nextMeter = try XCTUnwrap(cd1.windows?.first?.meter)
        let nextEvent = try XCTUnwrap(cd1.windows?.first?.event)
        rig.advance(25 * 60 + 5 * 60 + 5)
        let cd2 = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent,
                                        activity: nextMeter, threshold: nextEvent)
            return state.instagram
        }.get())

        XCTAssertTrue(cd2.cooling)
        XCTAssertNotEqual(cd2.generation, cd1.generation)
        XCTAssertEqual(cd2.cooldownGuard, finiteConsent, "Consecutive cooldown in one advance() must capture cooldownGuard")
        XCTAssertEqual(cd2.cooldownRemovalGuard, true, "Consecutive cooldown in one advance() must capture cooldownRemovalGuard")
        XCTAssertEqual(cd2.cooldownHardcoreGeneration, gen, "Consecutive cooldown in one advance() must capture cooldownHardcoreGeneration")

        // Timezone shift while Cooldown #2 is still active must preserve its captured consent even if preference turns off.
        let offConsent = FlintRemovalGuardSettings.CaptureConsent()
        rig.advance(60)
        rig.tz = TimeZone(secondsFromGMT: -5 * 3600)!
        let shifted = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
            FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
            return state.instagram
        }.get())
        XCTAssertTrue(shifted.cooling)
        XCTAssertEqual(shifted.cooldownGuard, finiteConsent)
        XCTAssertEqual(shifted.cooldownRemovalGuard, true)
        XCTAssertEqual(shifted.cooldownHardcoreGeneration, gen)
    }

    /// Staging polish: `schedulesMatch` tolerates `era` nil-vs-1 and `warningTime` duration normalization,
    /// rejects negative cancellation / `Int.max` overflow, and reconciler rejects `includesPastActivity == false` tamper.
    func testScheduleMatchingEraWarningTimeNegativeOverflowAndPastActivityTamper() throws {
        let cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 0)!

        // 1. era nil vs 1 (Gregorian CE round-trip) passes; era 0 (BC) or 2 fails.
        let expectedDated = DeviceActivitySchedule(
            intervalStart: DateComponents(year: 2026, month: 10, day: 28, hour: 15, minute: 0, second: 0),
            intervalEnd: DateComponents(year: 2026, month: 10, day: 28, hour: 16, minute: 0, second: 0),
            repeats: false
        )
        let osEraOne = DeviceActivitySchedule(
            intervalStart: DateComponents(calendar: cal, timeZone: tz, era: 1, year: 2026, month: 10, day: 28, hour: 15, minute: 0, second: 0),
            intervalEnd: DateComponents(calendar: cal, timeZone: tz, era: 1, year: 2026, month: 10, day: 28, hour: 16, minute: 0, second: 0),
            repeats: false
        )
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(osEraOne, expectedDated))

        let tamperedEraZero = DeviceActivitySchedule(
            intervalStart: DateComponents(era: 0, year: 2026, month: 10, day: 28, hour: 15, minute: 0, second: 0),
            intervalEnd: DateComponents(era: 1, year: 2026, month: 10, day: 28, hour: 16, minute: 0, second: 0),
            repeats: false
        )
        XCTAssertFalse(FlintActivityDefinition.schedulesMatch(tamperedEraZero, expectedDated))

        // 2. warningTime duration normalization (60m == 1h, 1d == 24h).
        let warnMinutes = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 15, minute: 0),
            intervalEnd: DateComponents(hour: 16, minute: 0),
            repeats: false,
            warningTime: DateComponents(minute: 60)
        )
        let warnHours = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 15, minute: 0, second: 0),
            intervalEnd: DateComponents(hour: 16, minute: 0, second: 0),
            repeats: false,
            warningTime: DateComponents(hour: 1)
        )
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(warnHours, warnMinutes))

        let warnDay = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 15, minute: 0),
            intervalEnd: DateComponents(hour: 16, minute: 0),
            repeats: false,
            warningTime: DateComponents(day: 1)
        )
        let warn24h = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 15, minute: 0),
            intervalEnd: DateComponents(hour: 16, minute: 0),
            repeats: false,
            warningTime: DateComponents(hour: 24)
        )
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(warnDay, warn24h))

        // 3. Negative component cancellation must be rejected (both interval times and warningTime).
        let baseZero = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0),
            intervalEnd: DateComponents(hour: 1, minute: 0),
            repeats: false,
            warningTime: DateComponents(minute: 10)
        )
        let negInterval = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 1, minute: -60),
            intervalEnd: DateComponents(hour: 1, minute: 0),
            repeats: false,
            warningTime: DateComponents(minute: 10)
        )
        XCTAssertFalse(FlintActivityDefinition.schedulesMatch(negInterval, baseZero))

        let negWarning = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0),
            intervalEnd: DateComponents(hour: 1, minute: 0),
            repeats: false,
            warningTime: DateComponents(hour: 1, minute: -50)
        )
        XCTAssertFalse(FlintActivityDefinition.schedulesMatch(negWarning, baseZero))

        // 3b. Overflow-safe arithmetic (near-Int.max in interval or warningTime must return false, never trap;
        //     note Foundation maps exact Int.max to NSDateComponentUndefined == nil).
        let huge = Int.max - 1
        let overflowInterval = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: huge, minute: 0),
            intervalEnd: DateComponents(hour: 1, minute: 0),
            repeats: false,
            warningTime: DateComponents(minute: 10)
        )
        XCTAssertFalse(FlintActivityDefinition.schedulesMatch(overflowInterval, baseZero))

        let overflowWarning = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0),
            intervalEnd: DateComponents(hour: 1, minute: 0),
            repeats: false,
            warningTime: DateComponents(day: huge)
        )
        XCTAssertFalse(FlintActivityDefinition.schedulesMatch(overflowWarning, baseZero))

        // 3c. Threshold normalization (60m == 1h, rejects negative cancellation & overflow).
        XCTAssertTrue(FlintActivityDefinition.thresholdsMatch(DateComponents(hour: 1, minute: 0), DateComponents(minute: 60)))
        XCTAssertFalse(FlintActivityDefinition.thresholdsMatch(DateComponents(hour: 1, minute: -30), DateComponents(minute: 30)))
        XCTAssertFalse(FlintActivityDefinition.thresholdsMatch(DateComponents(day: huge), DateComponents(minute: 30)))

        // 4. includesPastActivity == false tamper on active Easy allFinite Daily Time Limit releases
        //    (never arms or stays kept even if wall clock shifts simultaneously).
        if #available(iOS 17.4, *) {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            _ = try rig.optInAllFinite()
            let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)
            let limit = FlintLimitRule(id: "lim-past", name: "Social", thresholdMinutes: 30,
                                       selection: try rig.appSelection("ig-past"), breakLevel: .easy,
                                       enabled: true, protection: .init(timeZoneID: "UTC"))
            XCTAssertEqual(arbiter.upsert(limit, creating: true), .applied)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            let saved = try XCTUnwrap(FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: rig.defaults, migrating: false)?.first)
            let actName = DeviceActivityName(saved.activityName)
            let orig = try XCTUnwrap(rig.center.held[actName])
            let tamperedEvents = orig.events.mapValues { ev in
                DeviceActivityEvent(applications: ev.applications, categories: ev.categories,
                                    webDomains: ev.webDomains, threshold: ev.threshold,
                                    includesPastActivity: false)
            }
            rig.center.held[actName] = .init(schedule: orig.schedule, events: tamperedEvents)
            XCTAssertEqual(rig.reconcileGuard().decision, .release)
            XCTAssertNil(rig.guardValue)

            // Even combined with a wall-clock shift, includesPastActivity == false must still reject (never .keep).
            rig.now = rig.now.addingTimeInterval(3600)
            XCTAssertEqual(rig.reconcileGuard().decision, .release)
        }
    }

    // MARK: - Batch 2 v3 Hold Fixes (Blocker 1, Blocker 2, Blocker 3)

    /// Blocker 1: East/west timezone shifts + confirmed reboot after `prevWindow.end` must not
    /// strand `.keep` lockout (even when `boundedRemaining == 0`), and same-boot westward travel
    /// during an active Night block must roll over and keep `.deny` instead of releasing early.
    func testInstagramGuardWindowEastWestTimezoneShiftAndRebootAvoidsKeepLockoutAndWestwardPrematureRelease() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let night23 = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!

        func setupNightRig() throws -> (GuardBatch2Rig, DateInterval, UUID, UUID?) {
            let rig = try GuardBatch2Rig(now: night23)
            try rig.optInHardcoreOnly()
            let finiteConsent = try rig.optInAllFinite()
            let gen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
            let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-v3-b1") as ApplicationToken)

            var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
            cycle.installing = false; cycle.retired = false; cycle.disabled = nil; cycle.pending = false
            let initialWindow = try XCTUnwrap(InstagramCycle.occurrence(rig.now, calendar: rig.calendar))
            cycle.guardWindow = initialWindow
            cycle.guardAnchor = rig.instant
            cycle.removalGuard = true
            cycle.hardcoreGeneration = gen
            cycle.allFiniteGuard = finiteConsent
            try rig.ledger.transaction { $0.instagram = cycle }.get()
            try rig.center.startMonitoring(.init(cycle.night), during: .init(
                intervalStart: DateComponents(hour: 22, minute: 30),
                intervalEnd: DateComponents(hour: 11, minute: 0),
                repeats: true
            ), events: [:])
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
            return (rig, initialWindow, finiteConsent, gen)
        }

        // (a) Same-boot westward travel (UTC -> UTC-5) after prevWindow.end during active Night block (07:00 local):
        //     must roll over into UTC-5 window and keep Removal Guard active (.deny), never premature .release.
        do {
            let (rig, _, finiteConsent, gen) = try setupNightRig(); defer { rig.clean() }
            let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }

            rig.tz = TimeZone(secondsFromGMT: -5 * 3600)!
            rig.advance(13 * 3600) // 2026-10-29T12:00:00Z == 07:00-05:00 local (active Night block until 11:00-05:00)
            let expectedWestWindow = try XCTUnwrap(InstagramCycle.occurrence(rig.now, calendar: rig.calendar))

            let after = try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
                return state.instagram
            }.get()
            XCTAssertEqual(after?.guardWindow, expectedWestWindow)
            XCTAssertEqual(after?.guardAnchor, rig.instant)
            XCTAssertEqual(after?.removalGuard, true)
            XCTAssertEqual(after?.hardcoreGeneration, gen)
            XCTAssertEqual(after?.allFiniteGuard, finiteConsent)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
        }

        // (b) Eastward TZ shift (UTC -> UTC+5) + deferred-off + confirmed reboot after prevWindow.end:
        //     must roll over and release cleanly (no .keep lockout, deferred-off finalizes).
        do {
            let (rig, _, _, _) = try setupNightRig(); defer { rig.clean() }
            let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
            guard case .deferred = settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false),
                  case .deferred = settings.request(scope: .allFiniteActiveBlocks, enabled: false, disclosureAccepted: false) else {
                return XCTFail("Expected deferred off for active Instagram Night window")
            }
            let offConsent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }

            rig.tz = TimeZone(secondsFromGMT: 5 * 3600)!
            rig.now = night23.addingTimeInterval(12 * 3600 + 1800) // 2026-10-29T11:30:00Z == 16:30+05:00
            rig.monotonic = 90
            rig.boot = "boot-east-reboot"
            let expectedEastWindow = try XCTUnwrap(InstagramCycle.occurrence(rig.now, calendar: rig.calendar))

            let after = try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
                return state.instagram
            }.get()
            XCTAssertEqual(after?.guardWindow, expectedEastWindow)
            XCTAssertEqual(after?.guardAnchor?.bootID, "boot-east-reboot")
            XCTAssertEqual(after?.removalGuard, false)
            XCTAssertNil(after?.allFiniteGuard)
            XCTAssertEqual(rig.reconcileGuard().decision, .release)
            XCTAssertNil(rig.guardValue)
            XCTAssertFalse(settings.dualStatus().hardcore.enabled)
            XCTAssertFalse(settings.dualStatus().allFinite.enabled)
        }

        // (c) Westward TZ shift (UTC -> UTC-5) + confirmed reboot after prevWindow.end with consent ON:
        //     must roll over to UTC-5 window, stay .deny (not .keep lockout), and allow deferred-off.
        do {
            let (rig, _, finiteConsent, _) = try setupNightRig(); defer { rig.clean() }
            let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }

            rig.tz = TimeZone(secondsFromGMT: -5 * 3600)!
            rig.now = night23.addingTimeInterval(13 * 3600) // 2026-10-29T12:00:00Z == 07:00-05:00
            rig.monotonic = 90
            rig.boot = "boot-west-reboot"
            let expectedWestWindow = try XCTUnwrap(InstagramCycle.occurrence(rig.now, calendar: rig.calendar))

            let after = try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
                return state.instagram
            }.get()
            XCTAssertEqual(after?.guardWindow, expectedWestWindow)
            XCTAssertEqual(after?.guardAnchor?.bootID, "boot-west-reboot")
            XCTAssertEqual(after?.removalGuard, true)
            XCTAssertEqual(after?.allFiniteGuard, finiteConsent)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
            XCTAssertEqual(
                settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false),
                .deferred(until: expectedWestWindow.end)
            )
        }

        // (d) Confirmed reboot with `boundedRemaining == 0` when rollover cannot fire (`priorSpan == 0`
        //     before `prevWindow.end`): must still re-anchor `guardAnchor` to `now.bootID` so it never
        //     strands stale pre-reboot bootID -> `.keep` lockout.
        do {
            let (rig, initialWindow, _, _) = try setupNightRig(); defer { rig.clean() }
            let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }
            try rig.ledger.transaction { state in
                state.instagram?.guardAnchor = FlintLedgerInstant(
                    wall: initialWindow.end,
                    monotonic: rig.monotonic,
                    bootID: rig.boot
                )
            }.get()

            rig.now = initialWindow.end.addingTimeInterval(-60) // same window -> rollover does not fire; priorSpan == 0
            rig.monotonic = 45
            rig.boot = "boot-zero-remaining"

            let after = try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
                return state.instagram
            }.get()
            XCTAssertEqual(after?.guardAnchor?.bootID, "boot-zero-remaining")
            XCTAssertEqual(after?.guardAnchor?.monotonic, 45)
            XCTAssertEqual(after?.guardAnchor?.wall, initialWindow.end)
            XCTAssertEqual(rig.reconcileGuard().decision, .release)
            XCTAssertNil(rig.guardValue)
        }
    }

    /// Blocker 2: Same-boot iOS 27 `boottime:` +10m and +30m wall-clock jumps during an active
    /// Instagram cooldown must never clear `cooling`/shield/Removal Guard or bank fake elapsed time,
    /// while a confirmed reboot recovers remaining time and releases cleanly after true expiry.
    func testInstagramCooldownBoottimeWallClockJumpsDoNotBypassOrBankTimeAndConfirmedRebootRecovers() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let day15 = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!

        func registerBackupWake(_ cycle: InstagramCycle, in rig: GuardBatch2Rig) throws {
            let reg = InstagramRegistration(cycle, calendar: rig.calendar)
            let backup = try XCTUnwrap(reg.backup)
            let interval = try XCTUnwrap(backup.interval)
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            try rig.center.startMonitoring(.init(backup.name), during: .init(
                intervalStart: rig.calendar.dateComponents(fields, from: interval.start),
                intervalEnd: rig.calendar.dateComponents(fields, from: interval.end),
                repeats: false
            ), events: [:])
        }

        func setupCoolingRig() throws -> (GuardBatch2Rig, InstagramCycle, UUID) {
            let rig = try GuardBatch2Rig(now: day15)
            rig.boot = "boottime:1798359200"
            try rig.optInHardcoreOnly()
            let finiteConsent = try rig.optInAllFinite()
            let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }
            let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-v3-b2") as ApplicationToken)

            var cycle = InstagramCycle(token: tokenData, now: rig.instant, calendar: rig.calendar)
            cycle.installing = false; cycle.retired = false; cycle.pending = false
            let meter = cycle.meter; let event = cycle.event
            try rig.ledger.transaction { $0.instagram = cycle }.get()

            rig.advance(300)
            let cooling = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent,
                                            activity: meter, threshold: event)
                state.instagram?.pending = false
                return state.instagram
            }.get())
            XCTAssertTrue(cooling.cooling)
            XCTAssertEqual(cooling.cooldownRemovalGuard, true)
            XCTAssertEqual(cooling.cooldownGuard, finiteConsent)
            try registerBackupWake(cooling, in: rig)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
            return (rig, cooling, finiteConsent)
        }

        // (a) Same-boot +10m wall jump on iOS 27 boottime: (mono +10s): must NOT bank 10 fake minutes.
        do {
            let (rig, cooling, finiteConsent) = try setupCoolingRig(); defer { rig.clean() }
            let offConsent = FlintRemovalGuardSettings.CaptureConsent()

            rig.monotonic += 10
            rig.now = rig.now.addingTimeInterval(610)
            rig.boot = "boottime:1798359800"

            XCTAssertEqual(cooling.elapsed(at: rig.instant), 10, accuracy: 0.001, "elapsed(at:) must use monotonic delta on boottime: shift")
            XCTAssertTrue(InstagramCycle.shields(owner: cooling, enforcing: true, at: rig.instant,
                                                 calendar: rig.calendar, nightReady: true, meterReady: true).cooldown)
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)

            let after = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
                return state.instagram
            }.get())
            XCTAssertTrue(after.cooling)
            XCTAssertEqual(after.cooldownRemovalGuard, true)
            XCTAssertEqual(after.cooldownGuard, finiteConsent)
            XCTAssertEqual(after.elapsed(at: rig.instant), 10, accuracy: 0.001, "advance() must not bank 10 fake minutes")
            XCTAssertEqual(InstagramCycle.cooldown - after.elapsed(at: rig.instant), 1490, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(after.wake).timeIntervalSince(rig.now), 1490, accuracy: 0.001)
            XCTAssertTrue(InstagramCycle.shields(owner: after, enforcing: true, at: rig.instant,
                                                 calendar: rig.calendar, nightReady: true, meterReady: true).cooldown)
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)

            // Even after registering the rotated wake while wall clock remains shifted,
            // Removal Guard fails closed (.keep, guardValue == true) because boottime: moved > 2s.
            try registerBackupWake(after, in: rig)
            try rig.ledger.transaction { $0.instagram?.pending = false }.get()
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)

            // Returning wall clock to true time on the same boot restores .deny cleanly.
            rig.monotonic += 10
            rig.now = day15.addingTimeInterval(320)
            rig.boot = "boottime:1798359200"
            let restored = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
                state.instagram?.pending = false
                return state.instagram
            }.get())
            XCTAssertTrue(restored.cooling)
            XCTAssertEqual(restored.elapsed(at: rig.instant), 20, accuracy: 0.001)
            try registerBackupWake(restored, in: rig)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
        }

        // (b) Same-boot +30m wall jump (> 25m cooldown) on iOS 27 boottime: (mono +10s): must NOT expire
        //     cooldown shield or Removal Guard, even across repeated forward jumps.
        do {
            let (rig, cooling, finiteConsent) = try setupCoolingRig(); defer { rig.clean() }
            let offConsent = FlintRemovalGuardSettings.CaptureConsent()

            rig.monotonic += 10
            rig.now = rig.now.addingTimeInterval(1810)
            rig.boot = "boottime:1798361000"

            XCTAssertEqual(cooling.elapsed(at: rig.instant), 10, accuracy: 0.001)
            XCTAssertTrue(InstagramCycle.shields(owner: cooling, enforcing: true, at: rig.instant,
                                                 calendar: rig.calendar, nightReady: true, meterReady: true).cooldown)
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)

            let after = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
                return state.instagram
            }.get())
            XCTAssertTrue(after.cooling, "+30m same-boot boottime: wall jump must never clear Instagram cooldown")
            XCTAssertEqual(after.cooldownRemovalGuard, true)
            XCTAssertEqual(after.cooldownGuard, finiteConsent)
            XCTAssertEqual(after.elapsed(at: rig.instant), 10, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(after.wake).timeIntervalSince(rig.now), 1490, accuracy: 0.001)
            XCTAssertTrue(InstagramCycle.shields(owner: after, enforcing: true, at: rig.instant,
                                                 calendar: rig.calendar, nightReady: true, meterReady: true).cooldown)
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)

            try registerBackupWake(after, in: rig)
            try rig.ledger.transaction { $0.instagram?.pending = false }.get()
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)

            // A second +30m same-boot wall jump still tracks true monotonic elapsed (20s), never banking fake time.
            rig.monotonic += 10
            rig.now = rig.now.addingTimeInterval(1810)
            rig.boot = "boottime:1798362800"
            let afterSecondJump = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: offConsent)
                return state.instagram
            }.get())
            XCTAssertTrue(afterSecondJump.cooling)
            XCTAssertEqual(afterSecondJump.elapsed(at: rig.instant), 20, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(afterSecondJump.wake).timeIntervalSince(rig.now), 1480, accuracy: 0.001)
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
            XCTAssertEqual(rig.guardValue, true)
        }

        // (c) Confirmed reboot recovery: mid-cooldown re-anchors cleanly without dropping guard,
        //     and post-expiry reboot clears cooldown and releases Removal Guard.
        do {
            let (rig, cooling, finiteConsent) = try setupCoolingRig(); defer { rig.clean() }
            let consent = FlintRemovalGuardSettings.withConsent(defaults: rig.defaults, lockDirectory: rig.dir) { $0 }

            // Confirmed reboot 10m into cooldown (monotonic drops to 60 < 50_300).
            rig.now = rig.now.addingTimeInterval(600)
            rig.monotonic = 60
            rig.boot = "boottime:1798410040"
            let midReboot = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
                state.instagram?.pending = false
                return state.instagram
            }.get())
            XCTAssertTrue(midReboot.cooling)
            XCTAssertEqual(midReboot.generation, cooling.generation)
            XCTAssertEqual(midReboot.anchor.bootID, "boottime:1798410040")
            XCTAssertEqual(midReboot.elapsed(at: rig.instant), 600, accuracy: 0.001)
            XCTAssertEqual(midReboot.cooldownRemovalGuard, true)
            XCTAssertEqual(midReboot.cooldownGuard, finiteConsent)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            // Confirmed reboot 16m later (total 26m > 25m cooldown): expires and releases cleanly.
            rig.now = rig.now.addingTimeInterval(960)
            rig.monotonic = 30
            rig.boot = "boottime:1798411030"
            let expiredReboot = try XCTUnwrap(try rig.ledger.transaction { state -> InstagramCycle? in
                FlintInstagram.advanceState(&state, now: rig.instant, calendar: rig.calendar, consent: consent)
                return state.instagram
            }.get())
            XCTAssertFalse(expiredReboot.cooling)
            XCTAssertNil(expiredReboot.cooldownRemovalGuard)
            XCTAssertNil(expiredReboot.cooldownGuard)
            XCTAssertEqual(rig.reconcileGuard().decision, .release)
            XCTAssertNil(rig.guardValue)
        }
    }

    /// Blocker 3: `FlintUsageClockMath.isSameBootFallbackWithinNTPJitter` must strictly require
    /// canonical positive `Int64` `boottime:<sec>`, finite non-negative monotonic readings, and
    /// `abs(newSec - oldSec) <= 2` via overflow-safe subtraction.
    func testBoottimeFallbackNTPJitterRejectsMalformedFormsNegativeMonotonicAndLargeJumps() {
        let baseWall = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!

        func instant(wallOffset: TimeInterval, mono: TimeInterval, bootID: String?) -> FlintLedgerInstant {
            FlintLedgerInstant(wall: baseWall.addingTimeInterval(wallOffset), monotonic: mono, bootID: bootID)
        }

        // Valid sub-1s NTP jitter crossing 1s or 2s `tv_sec` boundary (both directions).
        let validBase = instant(wallOffset: 0, mono: 1000, bootID: "boottime:1798359200")
        XCTAssertTrue(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: validBase, now: instant(wallOffset: 10.02, mono: 1010, bootID: "boottime:1798359201")))
        XCTAssertTrue(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: validBase, now: instant(wallOffset: 10.50, mono: 1010, bootID: "boottime:1798359202")))
        XCTAssertTrue(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: validBase, now: instant(wallOffset: 9.98, mono: 1010, bootID: "boottime:1798359199")))
        XCTAssertTrue(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: validBase, now: instant(wallOffset: 9.50, mono: 1010, bootID: "boottime:1798359198")))

        // Identical bootID is not a shifted fallback.
        XCTAssertFalse(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: validBase, now: instant(wallOffset: 10, mono: 1010, bootID: "boottime:1798359200")))

        // All malformed `boottime:` forms rejected in both anchor and now positions.
        let malformed = [
            "boottime:",
            "boottime:abc",
            "boottime:0",
            "boottime:-5",
            "boottime:+100",
            "boottime:00100",
            "boottime: 100",
            "boottime:100 ",
            "boottime:99999999999999999999999",
            "boottime:100.5",
        ]
        for bad in malformed {
            XCTAssertFalse(
                FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
                    anchor: validBase,
                    now: instant(wallOffset: 10, mono: 1010, bootID: bad)
                ),
                "Malformed now bootID '\(bad)' must be rejected"
            )
            XCTAssertFalse(
                FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
                    anchor: instant(wallOffset: 0, mono: 1000, bootID: bad),
                    now: instant(wallOffset: 10, mono: 1010, bootID: "boottime:1798359201")
                ),
                "Malformed anchor bootID '\(bad)' must be rejected"
            )
        }
        // Leading-zero non-canonical pair (`boottime:100` vs `boottime:00100`).
        XCTAssertFalse(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: instant(wallOffset: 0, mono: 1000, bootID: "boottime:100"),
            now: instant(wallOffset: 10, mono: 1010, bootID: "boottime:00100")
        ))

        // Large `tv_sec` deltas rejected even when wallDelta == monoDelta (including overflow-safe extremes).
        let largeJumps: [(String, String)] = [
            ("boottime:1798359200", "boottime:1798359203"), // +3s
            ("boottime:1798359200", "boottime:1798359197"), // -3s
            ("boottime:1798359200", "boottime:1798373600"), // +14400s (+4h)
            ("boottime:1798359200", "boottime:2776000000"), // ~31y
            ("boottime:1", "boottime:\(Int64.max)"),        // overflow-safe extreme forward
            ("boottime:\(Int64.max)", "boottime:1"),        // overflow-safe extreme backward
        ]
        for (oldBoot, newBoot) in largeJumps {
            XCTAssertFalse(
                FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
                    anchor: instant(wallOffset: 0, mono: 1000, bootID: oldBoot),
                    now: instant(wallOffset: 10, mono: 1010, bootID: newBoot)
                ),
                "Large tv_sec jump \(oldBoot) -> \(newBoot) must be rejected"
            )
        }

        // Negative or non-finite monotonic values rejected.
        XCTAssertFalse(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: instant(wallOffset: 0, mono: -1, bootID: "boottime:1798359200"),
            now: instant(wallOffset: 11, mono: 10, bootID: "boottime:1798359201")
        ))
        XCTAssertFalse(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: instant(wallOffset: 0, mono: -10, bootID: "boottime:1798359200"),
            now: instant(wallOffset: 5, mono: -5, bootID: "boottime:1798359201")
        ))
        XCTAssertFalse(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: instant(wallOffset: 0, mono: .nan, bootID: "boottime:1798359200"),
            now: instant(wallOffset: 10, mono: 1010, bootID: "boottime:1798359201")
        ))
        XCTAssertFalse(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: instant(wallOffset: 0, mono: 1000, bootID: "boottime:1798359200"),
            now: instant(wallOffset: 10, mono: .infinity, bootID: "boottime:1798359201")
        ))
        XCTAssertFalse(FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(
            anchor: instant(wallOffset: 0, mono: -.infinity, bootID: "boottime:1798359200"),
            now: instant(wallOffset: 10, mono: 1010, bootID: "boottime:1798359201")
        ))
    }

    // MARK: - Batch 2A Hardening Regressions (R1, R2, R3)

    /// R1: After Emergency Pass recovery expires (`recoveryGate == .enforcing`) while
    /// `releasePending == true` is still unacknowledged and `old.deferredOffUntil == nil`,
    /// a brand-new `request(enabled: false)` must be refused (`.unavailable`) rather than
    /// writing `deferredOffUntil` and letting `reconcile()` immediately finalize it off
    /// against `owners: []` during active Hardcore/strict rules.
    func testExpiredPassWithPendingReleaseRefusesNewDeferredOffAndNeverReleasesActiveHardcoreR1() throws {
        for scope in [FlintRemovalGuardScope.hardcoreOnly, .allFiniteActiveBlocks] {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
            XCTAssertEqual(settings.request(scope: scope, enabled: true, disclosureAccepted: true), .saved)

            let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)
            let schedule = FlintScheduleRule(
                id: "r1-work",
                name: "Work",
                schedule: .init(daysOfWeek: Set(1...7), startHour: 9, endHour: 19),
                breakLevel: .hardcore,
                selection: try rig.appSelection("r1-work"),
                enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            guard case let .confirmationRequired(ticket, _) = arbiter.upsert(schedule, creating: true) else {
                return XCTFail("Expected confirmation ticket for Hardcore schedule")
            }
            XCTAssertEqual(arbiter.upsert(schedule, confirmation: ticket, creating: true), .applied)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)

            // Commit Emergency Pass whose release fails mid-flight (leaving releasePending == true).
            let pass = FlintEmergencyPassController(environment: .init(
                ledger: { rig.ledger },
                clock: rig.clock,
                scope: { state, now in
                    try FlintEmergencyPassScope.load(
                        state: state, at: now, defaults: rig.defaults, calendar: rig.calendar
                    )
                },
                registerCarrier: { _, _, _ in },
                stopCarrier: { _ in },
                terminate: { _, _ in },
                release: { _ in throw FlintEmergencyPassError.applying },
                resume: { _, _ in },
                emit: { _ in }
            ))
            let preview = try pass.preview().get()
            XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "r1-\(scope)").get()) {
                XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
            }

            // Recovery expires (T+61m) while releasePending is STILL true and deferredOffUntil is nil.
            rig.advance(61 * 60)
            let state = try rig.ledger.peek().get()
            XCTAssertEqual(FlintPassRecoveryGate.evaluate(state, at: rig.instant), .enforcing)
            XCTAssertEqual(state.emergencyRecovery?.releasePending, true)

            // Brand-new toggle-off request must be refused and must NOT disarm denyAppRemoval.
            XCTAssertEqual(
                settings.request(scope: scope, enabled: false, disclosureAccepted: false),
                .unavailable,
                "R1: request(enabled: false) must fail closed while pass releasePending is true (\(scope))"
            )
            let store = scope == .hardcoreOnly ? rig.hardcorePref : rig.finitePref
            guard case let .value(pref, _) = store.load() else { return XCTFail() }
            XCTAssertTrue(pref.enabled)
            XCTAssertNil(pref.deferredOffUntil)
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
        }
    }

    /// R2: On iOS 27 `boottime:` fallback, a routine +20ms NTP step crossing a whole second
    /// must NOT strand Focus Sessions (`project()`), Schedules, Daily Time Limits, or Daily
    /// Open Limits (`append()`) in `.keep` / `"Protection state unavailable"`.
    func testSubSecondBoottimeStepDoesNotStrandSessionScheduleLimitOrOpenLimitR2() throws {
        // (a) Focus Session under iOS 27 boottime: fallback
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            rig.boot = "boottime:1798359200"
            try rig.optInHardcoreOnly()
            let gen = FlintRemovalGuardSettings.hardcoreGeneration(rig.defaults)
            let session = FlintActiveSession(
                id: "session-r2",
                name: "Deep Work",
                startedAt: rig.now,
                endsAt: rig.now.addingTimeInterval(3600),
                breakLevel: .hardcore,
                monitorName: "flint.session.r2",
                monotonicStart: rig.monotonic,
                bootSessionID: rig.boot,
                contractVersion: FlintActiveSession.currentContractVersion,
                plannedDuration: 3600,
                removalGuard: true,
                hardcoreGeneration: gen
            )
            rig.store.active = session
            try rig.ledger.transaction { state in
                var auth = FlintSessionAuthority(initializedAt: rig.now)
                auth.adopt(session)
                state.sessionAuthority = auth
                state.sessionAuthorityVersion = 1
            }.get()
            try rig.center.startMonitoring(.init(session.monitorName), during: .init(
                intervalStart: DateComponents(hour: 15, minute: 0),
                intervalEnd: DateComponents(hour: 16, minute: 0),
                repeats: false
            ), events: [:])
            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            // +20ms NTP step crosses boottime tv_sec boundary
            rig.monotonic += 10.0
            rig.now = rig.now.addingTimeInterval(10.02)
            rig.boot = "boottime:1798359201"

            let report = rig.reconcileGuard()
            XCTAssertEqual(report.decision, .deny)
            XCTAssertEqual(rig.guardValue, true)
            let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
            XCTAssertFalse(settings.dualStatus().isUnavailable)
            guard case .deferred = settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false) else {
                return XCTFail("Expected deferred off rather than unavailable for Focus Session across +20ms NTP step")
            }

            // Negative check: +10s manual wall/boottime jump stays .keep
            rig.monotonic += 5.0
            rig.now = rig.now.addingTimeInterval(15.0)
            rig.boot = "boottime:1798359211"
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
        }

        // (b) Schedule, Daily Time Limit, and Daily Open Limit under iOS 27 boottime: fallback
        do {
            let rig = try GuardBatch2Rig(); defer { rig.clean() }
            rig.boot = "boottime:1798359200"
            try rig.optInHardcoreOnly()
            let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)

            let schedule = FlintScheduleRule(
                id: "sched-r2", name: "Schedule",
                schedule: .init(daysOfWeek: Set(1...7), startHour: 9, endHour: 19),
                breakLevel: .hardcore,
                selection: try rig.appSelection("sched-r2"),
                enabled: true,
                protection: .init(timeZoneID: "UTC")
            )
            guard case let .confirmationRequired(sTicket, _) = arbiter.upsert(schedule, creating: true) else {
                return XCTFail("Expected schedule confirmation")
            }
            XCTAssertEqual(arbiter.upsert(schedule, confirmation: sTicket, creating: true), .applied)

            var limit = FlintLimitRule(
                id: "limit-r2", name: "Limit", thresholdMinutes: 30,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")
            )
            limit.selection = try rig.appSelection("limit-r2")
            guard case let .confirmationRequired(lTicket, _) = arbiter.upsert(limit, creating: true) else {
                return XCTFail("Expected limit confirmation")
            }
            XCTAssertEqual(arbiter.upsert(limit, confirmation: lTicket, creating: true), .applied)

            var openLimit = FlintOpenLimitRule(
                id: "open-r2", name: "Open", opensAllowed: 3,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")
            )
            openLimit.selection = try rig.appSelection("open-r2")
            guard case let .confirmationRequired(oTicket, _) = arbiter.upsert(openLimit, creating: true) else {
                return XCTFail("Expected open-limit confirmation")
            }
            XCTAssertEqual(arbiter.upsert(openLimit, confirmation: oTicket, creating: true), .applied)

            XCTAssertEqual(rig.reconcileGuard().decision, .deny)

            // +20ms NTP step crosses boottime tv_sec boundary
            rig.monotonic += 10.0
            rig.now = rig.now.addingTimeInterval(10.02)
            rig.boot = "boottime:1798359201"

            XCTAssertEqual(rig.reconcileGuard().decision, .deny)
            let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
            XCTAssertFalse(settings.dualStatus().isUnavailable)
            guard case .deferred = settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false) else {
                return XCTFail("Expected deferred off for rules across +20ms NTP step")
            }

            // Negative check: +10s manual wall/boottime jump stays .keep
            rig.monotonic += 5.0
            rig.now = rig.now.addingTimeInterval(15.0)
            rig.boot = "boottime:1798359211"
            XCTAssertEqual(rig.reconcileGuard().decision, .keep)
        }
    }

    /// R3: In `.enforcing` with `pendingPassRelease() == true`, a `.keep` decision
    /// (`applied == false`, e.g., transient unreadable sibling domain) must NOT return
    /// `offFinalized == true`, so Emergency Pass resume keeps `resumePending == true`
    /// until `denyAppRemoval` is actually reconciled.
    func testPendingPassReleaseKeepDecisionDoesNotReportOffFinalizedOrAcknowledgeResumeR3() throws {
        let rig = try GuardBatch2Rig(); defer { rig.clean() }
        let settings = FlintRemovalGuardSettings(environment: rig.guardEnv)
        XCTAssertEqual(settings.request(scope: .hardcoreOnly, enabled: true, disclosureAccepted: true), .saved)

        let arbiter = FlintRuleArbiter(environment: rig.ruleEnv)
        let schedule = FlintScheduleRule(
            id: "r3-work", name: "Work",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 9, endHour: 19),
            breakLevel: .hardcore,
            selection: try rig.appSelection("r3-work"),
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        )
        guard case let .confirmationRequired(ticket, _) = arbiter.upsert(schedule, creating: true) else {
            return XCTFail()
        }
        XCTAssertEqual(arbiter.upsert(schedule, confirmation: ticket, creating: true), .applied)
        XCTAssertEqual(rig.reconcileGuard().decision, .deny)
        XCTAssertEqual(rig.guardValue, true)

        // Defer turning off hardcoreOnly before Emergency Pass.
        guard case .deferred = settings.request(scope: .hardcoreOnly, enabled: false, disclosureAccepted: false) else {
            return XCTFail()
        }

        // Inject transient unreadable inventory during resume after recovery expires.
        var inventoryUnavailable = false
        var env = rig.guardEnv
        let baseInventory = env.inventory
        env.inventory = { clock in
            inventoryUnavailable ? nil : baseInventory(clock)
        }

        let pass = FlintEmergencyPassController(environment: .init(
            ledger: { rig.ledger },
            clock: rig.clock,
            scope: { state, now in
                try FlintEmergencyPassScope.load(
                    state: state, at: now, defaults: rig.defaults, calendar: rig.calendar
                )
            },
            registerCarrier: { _, _, _ in },
            stopCarrier: { _ in },
            terminate: { _, _ in },
            release: { _ in throw FlintEmergencyPassError.applying },
            resume: { _, _ in
                let report = FlintRemovalGuardReconciler(environment: env).reconcile()
                guard report.offFinalized && report.decision != .keep && report.applied else {
                    throw FlintEmergencyPassError.applying
                }
            },
            emit: { _ in }
        ))
        let preview = try pass.preview().get()
        XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "r3-keep").get()) {
            XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
        }

        // Advance past recovery (recoveryGate == .enforcing, releasePending == true).
        rig.advance(61 * 60)
        inventoryUnavailable = true

        // Reconcile returns .keep (applied == false) and MUST report offFinalized == false.
        let keepReport = FlintRemovalGuardReconciler(environment: env).reconcile()
        XCTAssertEqual(keepReport.decision, .keep)
        XCTAssertFalse(keepReport.applied)
        XCTAssertFalse(keepReport.offFinalized)

        // Pass resume must fail and keep resumePending == true until denyAppRemoval reconciles.
        XCTAssertEqual(pass.reconcile(), .failure(.applying))
        XCTAssertEqual(try rig.ledger.peek().get().emergencyRecovery?.resumePending, true)
        XCTAssertEqual(rig.guardValue, true)

        // Once inventory recovers, resume reconciles denyAppRemoval (releasing it) and acknowledges.
        inventoryUnavailable = false
        _ = try pass.reconcile().get()
        XCTAssertEqual(try rig.ledger.peek().get().emergencyRecovery?.resumePending, false)
        XCTAssertEqual(try rig.ledger.peek().get().emergencyRecovery?.releasePending, false)
        XCTAssertNil(rig.guardValue)
    }
}

// MARK: - Private Test Harness

private final class GuardBatch2Center: FlintActivityRegistering {
    struct Entry { let schedule: DeviceActivitySchedule; let events: [DeviceActivityEvent.Name: DeviceActivityEvent] }
    var held: [DeviceActivityName: Entry] = [:]
    var activities: [DeviceActivityName] { Array(held.keys) }
    func schedule(for name: DeviceActivityName) -> DeviceActivitySchedule? { held[name]?.schedule }
    func events(for name: DeviceActivityName) -> [DeviceActivityEvent.Name: DeviceActivityEvent] { held[name]?.events ?? [:] }
    func startMonitoring(_ name: DeviceActivityName, during schedule: DeviceActivitySchedule,
                         events: [DeviceActivityEvent.Name: DeviceActivityEvent]) throws {
        held[name] = Entry(schedule: schedule, events: events)
    }
    func stopMonitoring(_ names: [DeviceActivityName]) {
        for name in names { held.removeValue(forKey: name) }
    }
}

private final class GuardBatch2Store: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var selection: FamilyActivitySelection?
    var selections: [String: FamilyActivitySelection] = [:]
    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) { active = session }
    func clearActiveSession() { active = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) { selections[sessionID] = selection }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { selections[sessionID] }
    func clearSessionSelection() { selections.removeAll() }
    func isProtectionStateReadable() -> Bool { true }
}

private final class GuardBatch2Registrar: FlintSessionActivityRegistering {
    var held: [String: FlintSessionAutoClearPlan] = [:]
    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws { held[name] = plan }
    func stopMonitoring(_ names: [String]) { for name in names { held.removeValue(forKey: name) } }
    func registeredActivityNames() -> Set<String> { Set(held.keys) }
}

private final class GuardBatch2Shield: FlintSessionShielding {
    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        .init(applications: selection.applicationTokens.count,
              categories: selection.categoryTokens.count,
              webDomains: selection.webDomainTokens.count)
    }
    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        .init(applications: Set(selection.applicationTokens.map(AnyHashable.init)))
    }
    func fingerprint(of selection: FamilyActivitySelection) -> String { "fp" }
    func applyBlockList(_ selection: FamilyActivitySelection) throws {}
    func clear() {}
    func retainsAppliedSettings() -> Bool { false }
}

private final class GuardBatch2Web: FlintSessionWebRestricting {
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class GuardBatch2Rig {
    let dir: URL
    let preferences = FlintTestPreferences()
    var defaults: UserDefaults { preferences.defaults }
    let center = GuardBatch2Center()
    let store = GuardBatch2Store()
    var now: Date
    var monotonic: TimeInterval = 50_000
    var boot: String? = "boot-1"
    var tz = TimeZone(secondsFromGMT: 0)!
    var guardValue: Bool?

    init(now: Date = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!) throws {
        self.now = now
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defaults.set(dir.lastPathComponent, forKey: "flint.fixture.pairDirectory")
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: ruleEnv))
        _ = try ledger.read().get()
        try ledger.transaction { $0.importLegacyPass(.absent, at: self.instant) }.get()
    }

    func clean() {
        preferences.finish()
        try? FileManager.default.removeItem(at: dir)
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        monotonic += seconds
    }

    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c
    }

    var clock: FlintClock {
        FlintClock(now: { [unowned self] in self.now },
                   monotonic: { [unowned self] in self.monotonic },
                   bootSessionID: { [unowned self] in self.boot },
                   calendar: { [unowned self] in self.calendar })
    }

    var instant: FlintLedgerInstant { FlintLedgerInstant(clock: clock) }

    var ledger: FlintProtectionLedger {
        FlintProtectionLedger(directory: dir, clock: clock,
                              initializedMarker: { self.defaults.object(forKey: FlintProtectionLedger.initializedMarkerKey) as? Date },
                              setInitializedMarker: { self.defaults.set($0, forKey: FlintProtectionLedger.initializedMarkerKey) })
    }

    var ruleEnv: FlintRuleReloadEnvironment {
        FlintRuleReloadEnvironment(
            defaults: defaults,
            center: center,
            clearStore: { _ in },
            applyOpenShield: { _ in true },
            record: { _, _ in },
            clock: clock,
            ledger: { self.ledger },
            lockDirectory: dir,
            applyRuleShield: { _, _ in true },
            applyLimitShield: { _, _ in true },
            withTransitionBoundary: { body in body(); return true },
            publishStatus: {},
            addRuleShield: { _, _ in true },
            addLimitShield: { _, _ in true },
            addOpenShield: { _ in true },
            recoveryDirectory: dir,
            recoveryGate: { .enforcing },
            reconcileRemovalGuard: {}
        )
    }

    var hardcorePref: FlintRemovalGuardPreference.Store {
        .init(defaults: defaults, key: FlintRemovalGuardPreference.key)
    }
    var finitePref: FlintRemovalGuardPreference.Store {
        .init(defaults: defaults, key: FlintRemovalGuardPreference.allActiveBlocksKey)
    }

    var guardEnv: FlintRemovalGuardReconciler.Environment {
        .init(
            clock: clock,
            withAuthority: { body in
                FlintRuleStoreLock.withLock(environment: self.ruleEnv) { body(); return true } ?? false
            },
            withConsentLock: { body in
                FlintRemovalGuardConsentLock(directory: self.dir).withLock(body) != nil
            },
            recoveryGate: { c in .read(ledger: self.ledger, at: .init(clock: c)) },
            pendingPassRelease: {
                guard case let .success(state) = self.ledger.peek(), state.hasValidPassRecovery else { return nil }
                return state.emergencyRecovery?.releasePending == true
            },
            storageReady: { FlintSleepPair.ready(self.defaults) },
            inventory: { c in FlintRemovalGuardInventory.load(environment: self.ruleEnv, store: self.store, clock: c) },
            isAuthorized: { true },
            write: { _, v in self.guardValue = v },
            migrationComplete: { true },
            clearLegacy: {},
            markMigration: {},
            preference: hardcorePref,
            allFinitePreference: finitePref
        )
    }

    func optInHardcoreOnly() throws {
        try hardcorePref.save(.init(enabled: true, disclosedAt: now, disclosureVersion: 1))
    }

    @discardableResult
    func optInAllFinite() throws -> UUID {
        let settings = FlintRemovalGuardSettings(environment: guardEnv)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        return try XCTUnwrap(FlintRemovalGuardSettings.captureFinite(defaults: defaults))
    }

    func reconcileGuard() -> FlintRemovalGuardReconciler.Report {
        FlintRemovalGuardReconciler(environment: guardEnv).reconcile()
    }

    func appSelection(_ sentinel: String) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken(sentinel) as ApplicationToken]
        return selection
    }

    func usageEnv() -> FlintUsageEngineEnvironment {
        FlintUsageEngineEnvironment(
            ledger: { self.ledger },
            clock: clock,
            rulesEnvironment: ruleEnv,
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { Set(self.center.activities.map(\.rawValue)) },
            hasMonitorEvent: { act, ev in self.center.events(for: .init(act))[.init(ev)] != nil },
            ensureMonitor: { spec, cal in
                let schedule = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
                let events = FlintUsageCooldownRegistration.deviceActivityEvents(for: spec) ?? [:]
                try? self.center.startMonitoring(.init(spec.name), during: schedule, events: events)
                return true
            },
            stopMonitors: { self.center.stopMonitoring($0.map { DeviceActivityName($0) }) },
            applyShield: { _, _ in true },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
    }

    func cooldownController() -> FlintUsageCooldownController {
        FlintUsageCooldownController(environment: usageEnv())
    }

    func delayedBlockController() -> FlintDelayedBlockController {
        FlintDelayedBlockController(environment: usageEnv())
    }

    func suspendWithEmergencyPass() throws {
        let pass = FlintEmergencyPassController(environment: .init(
            ledger: { self.ledger },
            clock: clock,
            scope: { state, now in
                try FlintEmergencyPassScope.load(
                    state: state,
                    at: now,
                    defaults: self.defaults,
                    calendar: self.calendar
                )
            },
            registerCarrier: { _, _, _ in },
            stopCarrier: { _ in },
            terminate: { _, _ in },
            release: { _ in
                _ = self.reconcileGuard()
            },
            resume: { _, _ in
                _ = self.reconcileGuard()
            },
            emit: { _ in }
        ))
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "batch2-pass-\(UUID().uuidString)").get()
    }
}
