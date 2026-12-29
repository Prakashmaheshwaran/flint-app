import XCTest
import DeviceActivity
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// Regression tests for Top-Priority Anti-Bypass Hardening Batch 4:
///  - CORE-P1-1: Non-Gregorian `DeviceActivitySchedule` Gregorian normalization & `FlintRemovalGuard` preservation across 6 calendars.
///  - CORE-P1-2: Usage Cooldown same-boot backward (`-5m`) & forward (`+24h`) wall-clock jump anti-bypass.
///  - CORE-P1-3: Instagram Hardcore Night & 5-minute daytime threshold same-boot wall-clock jump anti-bypass.
///  - CORE-P2-1: Post-reboot midnight realignment & repeating carrier recovery on `.limits` / `.openLimits` (preserving PC-60).
///  - CORE-P2-2: `FlintUsageClockMath.elapsed` fail-closed handling for corrupt future `anchor.monotonic` on same real boot UUID.
///  - CORE-P3-1: `FlintRuleArbiter.reconcilePendingEditDelays` explicit `.unavailable` recoveryGate parity.
final class FlintHardeningBatch4AntiBypassTests: XCTestCase {

    // MARK: - Helpers

    private static let sixCalendarIDs: [Calendar.Identifier] = [
        .gregorian,
        .buddhist,
        .japanese,
        .islamicUmmAlQura,
        .hebrew,
        .chinese,
    ]

    private func makeCalendar(_ id: Calendar.Identifier, tzID: String = "America/New_York") -> Calendar {
        var cal = Calendar(identifier: id)
        cal.timeZone = TimeZone(identifier: tzID)!
        return cal
    }

    private func makeSelection(_ label: String) throws -> Data {
        var sel = FamilyActivitySelection()
        sel.applicationTokens = [try fictionalRuleToken(label)]
        return try JSONEncoder().encode(sel)
    }

    private func simulateOSReadback(_ schedule: DeviceActivitySchedule, addEra: Bool, stripCalendar: Bool) -> DeviceActivitySchedule {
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

    // MARK: - CORE-P1-1: Non-Gregorian DeviceActivity & Removal Guard Preservation

    func testCoreP1_1_NonGregorianOneShotSchedulesMatchAcrossAllSixCalendars() throws {
        let start = ISO8601DateFormatter().date(from: "2026-12-28T15:30:00Z")!
        let end = start.addingTimeInterval(3_600)
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "America/New_York")!
        let expectedStart = gregorian.dateComponents([.year, .month, .day, .hour, .minute, .second], from: start)
        let expectedEnd = gregorian.dateComponents([.year, .month, .day, .hour, .minute, .second], from: end)

        let cooldownSpec = FlintUsageCooldownRegistration.MonitorSpec(
            name: "flint.cooldown.m.test.00000000-0000-0000-0000-000000000001",
            schedule: .datedOneShot(start: start, end: end, warningMinutes: nil)
        )
        let igMonitor = InstagramRegistration.Monitor(
            "flint.instagram.wake.00000000-0000-0000-0000-000000000001",
            start: start,
            end: end
        )

        for calID in Self.sixCalendarIDs {
            let cal = makeCalendar(calID)

            // 1. Usage Cooldown & Delayed Block schedule builder (Gregorian UTC for DST safety)
            let gmt = TimeZone(secondsFromGMT: 0)!
            let cdSchedule = FlintUsageCooldownRegistration.deviceActivitySchedule(for: cooldownSpec, calendar: cal)
            XCTAssertEqual(cdSchedule.intervalStart.calendar?.identifier, .gregorian, "Calendar \(calID) must normalize to Gregorian")
            XCTAssertEqual(cdSchedule.intervalEnd.calendar?.identifier, .gregorian, "Calendar \(calID) must normalize to Gregorian")
            XCTAssertEqual(cdSchedule.intervalStart.timeZone?.identifier, gmt.identifier)
            XCTAssertEqual(cdSchedule.intervalEnd.timeZone?.identifier, gmt.identifier)
            XCTAssertEqual(cdSchedule.intervalStart.year, expectedStart.year, "Calendar \(calID) year")
            XCTAssertEqual(cdSchedule.intervalStart.month, expectedStart.month, "Calendar \(calID) month")
            XCTAssertEqual(cdSchedule.intervalStart.day, expectedStart.day, "Calendar \(calID) day")
            XCTAssertEqual(cdSchedule.intervalEnd.year, expectedEnd.year, "Calendar \(calID) end year")

            let cdDef = FlintActivityDefinition(schedule: cdSchedule, events: [:])
            for (addEra, stripCal) in [(false, false), (true, false), (true, true), (false, true)] {
                let readback = simulateOSReadback(cdSchedule, addEra: addEra, stripCalendar: stripCal)
                XCTAssertTrue(
                    FlintActivityDefinition.schedulesMatch(readback, cdSchedule),
                    "schedulesMatch failed for \(calID) (addEra=\(addEra), stripCal=\(stripCal))"
                )
                XCTAssertTrue(
                    cdDef.matchesNative(schedule: readback, events: [:]),
                    "Endpoint.matchesNative failed for \(calID) (addEra=\(addEra), stripCal=\(stripCal))"
                )
            }

            // 2. Instagram one-shot schedule builder (Gregorian UTC for DST safety)
            let igSchedule = InstagramRegistration.deviceActivitySchedule(for: igMonitor, calendar: cal)
            XCTAssertEqual(igSchedule.intervalStart.calendar?.identifier, .gregorian, "Instagram \(calID) must normalize to Gregorian")
            XCTAssertEqual(igSchedule.intervalEnd.calendar?.identifier, .gregorian, "Instagram \(calID) must normalize to Gregorian")
            XCTAssertEqual(igSchedule.intervalStart.timeZone?.identifier, gmt.identifier)
            XCTAssertEqual(igSchedule.intervalEnd.timeZone?.identifier, gmt.identifier)
            XCTAssertEqual(igSchedule.intervalStart.year, expectedStart.year)
            XCTAssertEqual(igSchedule.intervalEnd.year, expectedEnd.year)

            let igDef = FlintActivityDefinition(schedule: igSchedule, events: [:])
            for (addEra, stripCal) in [(false, false), (true, false), (true, true), (false, true)] {
                let readback = simulateOSReadback(igSchedule, addEra: addEra, stripCalendar: stripCal)
                XCTAssertTrue(
                    FlintActivityDefinition.schedulesMatch(readback, igSchedule),
                    "Instagram schedulesMatch failed for \(calID)"
                )
                XCTAssertTrue(
                    igDef.matchesNative(schedule: readback, events: [:]),
                    "Instagram matchesNative failed for \(calID)"
                )
            }
        }
    }

    func testCoreP1_1_RemovalGuardStaysDenyAcrossAllSixCalendars() throws {
        let nowDate = ISO8601DateFormatter().date(from: "2026-12-28T15:00:00Z")!
        let nowInstant = FlintLedgerInstant(wall: nowDate, monotonic: 5_000, bootID: "boot-cal")
        let selData = try makeSelection("non-gregorian-guard")
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-cal") as ApplicationToken)
        let hcGen = UUID()

        for calID in Self.sixCalendarIDs {
            let cal = makeCalendar(calID, tzID: "UTC")
            let clock = FlintClock(
                now: { nowDate },
                monotonic: { 5_000 },
                bootSessionID: { "boot-cal" },
                calendar: { cal }
            )

            // 1. Active Hardcore Usage Cooldown
            var cdRule = FlintUsageCooldownRule(
                id: "cd1", name: "CD", selectionData: selData,
                usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: nowInstant
            )
            let afterUsage = FlintLedgerInstant(
                wall: nowDate.addingTimeInterval(310),
                monotonic: 5_310,
                bootID: "boot-cal"
            )
            cdRule.advance(at: afterUsage, calendar: cal, activity: cdRule.meterActivity, event: cdRule.thresholdEvent)
            XCTAssertTrue(cdRule.cooling)
            cdRule.usageRegistered = true
            cdRule.pending = false
            cdRule.removalGuard = true
            cdRule.hardcoreGeneration = hcGen

            let cdClock = FlintClock(
                now: { afterUsage.wall },
                monotonic: { afterUsage.monotonic },
                bootSessionID: { "boot-cal" },
                calendar: { cal }
            )
            var cdState = FlintLedgerState(initializedAt: nowDate)
            cdState.importLegacyPass(.absent, at: nowInstant)
            cdState.usageCooldowns = FlintUsageCooldownState(rules: [cdRule])
            let cdSpec = try XCTUnwrap(FlintUsageCooldownRegistration.cooldownSpecs(for: cdState.usageCooldowns!).first { $0.name == cdRule.meterActivity })
            let cdNative = simulateOSReadback(
                FlintUsageCooldownRegistration.deviceActivitySchedule(for: cdSpec, calendar: cal),
                addEra: true, stripCalendar: true
            )
            let cdOwners = try XCTUnwrap(FlintRemovalGuardInventory.independentOwners(
                cdState,
                schedules: [cdRule.meterActivity: cdNative],
                clock: cdClock
            ))
            XCTAssertEqual(cdOwners.count, 1, "Cooldown owner count for \(calID)")
            XCTAssertEqual(cdOwners.first?.registration, .observed, "Cooldown must be .observed (not .notObserved) for \(calID)")
            XCTAssertEqual(
                FlintRemovalGuard.decide(owners: cdOwners, clock: cdClock),
                .deny,
                "Removal Guard must stay .deny for Usage Cooldown under \(calID)"
            )

            // 2. Active Hardcore Delayed Block
            var db = FlintDelayedBlock(
                scopeName: "Focus", selectionData: selData,
                graceMinutes: 3, blockMinutes: 20, now: nowInstant, calendar: cal
            )
            db.removalGuard = true
            db.hardcoreGeneration = hcGen
            var dbState = FlintLedgerState(initializedAt: nowDate)
            dbState.importLegacyPass(.absent, at: nowInstant)
            dbState.delayedBlock = db
            let dbSpec = try XCTUnwrap(FlintUsageCooldownRegistration.delayedBlockSpec(for: db, at: nowInstant))
            let dbNative = simulateOSReadback(
                FlintUsageCooldownRegistration.deviceActivitySchedule(for: dbSpec, calendar: cal),
                addEra: true, stripCalendar: true
            )
            let dbOwners = try XCTUnwrap(FlintRemovalGuardInventory.independentOwners(
                dbState,
                schedules: [db.activityName: dbNative],
                clock: clock
            ))
            XCTAssertEqual(dbOwners.count, 1, "DelayedBlock owner count for \(calID)")
            XCTAssertEqual(dbOwners.first?.registration, .observed, "DelayedBlock must be .observed for \(calID)")
            XCTAssertEqual(
                FlintRemovalGuard.decide(owners: dbOwners, clock: clock),
                .deny,
                "Removal Guard must stay .deny for Delayed Block under \(calID)"
            )

            // 3. Active Hardcore Instagram Cooldown
            var ig = InstagramCycle(token: tokenData, now: nowInstant, calendar: cal)
            ig.installing = false
            ig.retired = false
            ig.disabled = nil
            ig.pending = false
            ig.advance(afterUsage, calendar: cal, activity: ig.meter, threshold: ig.event)
            XCTAssertTrue(ig.cooling)
            ig.cooldownRemovalGuard = true
            ig.cooldownHardcoreGeneration = hcGen
            var igState = FlintLedgerState(initializedAt: nowDate)
            igState.importLegacyPass(.absent, at: nowInstant)
            igState.instagram = ig
            let igPlan = InstagramRegistration(ig, calendar: cal, now: afterUsage.wall)
            let igBackup = try XCTUnwrap(igPlan.backup)
            let igNative = simulateOSReadback(
                InstagramRegistration.deviceActivitySchedule(for: igBackup, calendar: cal),
                addEra: true, stripCalendar: true
            )
            let igOwners = try XCTUnwrap(FlintRemovalGuardInventory.independentOwners(
                igState,
                schedules: [igBackup.name: igNative],
                clock: cdClock
            ))
            let igCooldownOwner = try XCTUnwrap(igOwners.first { $0.cause?.causeID == ig.backup })
            XCTAssertEqual(igCooldownOwner.registration, .observed, "Instagram cooldown must be .observed for \(calID)")
            XCTAssertEqual(
                FlintRemovalGuard.decide(owners: igOwners, clock: cdClock),
                .deny,
                "Removal Guard must stay .deny for Instagram cooldown under \(calID)"
            )
        }
    }

    // MARK: - CORE-P1-2: Usage Cooldown Same-Boot Wall-Clock Anti-Bypass

    func testCoreP1_2_SameBootBackwardAndForwardWallJumpsCannotDefeatThresholdOrWipeMeter() throws {
        let cal = makeCalendar(.gregorian, tzID: "UTC")
        let t0 = ISO8601DateFormatter().date(from: "2026-12-28T12:00:00Z")!
        let startInstant = FlintLedgerInstant(wall: t0, monotonic: 1_000, bootID: "boot-1")
        let selData = try makeSelection("cd-wall-bypass")

        // PROBE_2A: Same-boot -5m backward wall jump after 10m02s monotonic usage -> MUST enter cooldown.
        do {
            var rule = FlintUsageCooldownRule(
                id: "cd2a", name: "Social", selectionData: selData,
                usageMinutes: 10, cooldownMinutes: 30, enabled: true, now: startInstant
            )
            rule.usageRegistered = true
            let jumpedBack = FlintLedgerInstant(
                wall: t0.addingTimeInterval(-5 * 60),
                monotonic: 1_000 + 602,
                bootID: "boot-1"
            )
            let changed = rule.advance(at: jumpedBack, calendar: cal, activity: rule.meterActivity, event: rule.thresholdEvent)
            XCTAssertTrue(changed)
            XCTAssertTrue(rule.cooling, "CORE-P1-2: same-boot -5m wall jump must not defeat valid threshold callback")
        }

        // PROBE_2B: Same-boot +24h forward wall jump after 10m02s monotonic usage -> MUST enter cooldown (threshold & repair).
        for useRepair in [false, true] {
            var rule = FlintUsageCooldownRule(
                id: "cd2b", name: "Social", selectionData: selData,
                usageMinutes: 10, cooldownMinutes: 30, enabled: true, now: startInstant
            )
            rule.usageRegistered = true
            let elapsed: TimeInterval = useRepair ? 662 : 602
            let jumpedForward = FlintLedgerInstant(
                wall: t0.addingTimeInterval(24 * 3600),
                monotonic: 1_000 + elapsed,
                bootID: "boot-1"
            )
            let event = useRepair ? rule.repairEvent : rule.thresholdEvent
            let changed = rule.advance(at: jumpedForward, calendar: cal, activity: rule.meterActivity, event: event)
            XCTAssertTrue(changed)
            XCTAssertTrue(rule.cooling, "CORE-P1-2: same-boot +24h wall jump must not defeat threshold/repair callback")
        }

        // PROBE_2C: Same-boot +24h forward wall jump at 9m00s monotonic -> MUST NOT wipe accrued meter on reconcile or premature end.
        do {
            var rule = FlintUsageCooldownRule(
                id: "cd2c", name: "Social", selectionData: selData,
                usageMinutes: 10, cooldownMinutes: 30, enabled: true, now: startInstant
            )
            rule.usageRegistered = true
            rule.pending = false
            let originalGen = rule.generation
            let originalStart = rule.meterWindowStart
            let originalEnd = rule.meterWindowEnd

            let jumped = FlintLedgerInstant(
                wall: t0.addingTimeInterval(24 * 3600),
                monotonic: 1_000 + 9 * 60,
                bootID: "boot-1"
            )
            XCTAssertFalse(rule.advance(at: jumped, calendar: cal))
            XCTAssertEqual(rule.generation, originalGen, "CORE-P1-2: foreground reconcile after +24h wall jump must not wipe meter")
            XCTAssertEqual(rule.meterWindowStart, originalStart)
            XCTAssertEqual(rule.meterWindowEnd, originalEnd)

            // Premature intervalDidEnd (activity == meterActivity, event == nil) on same boot after +24h wall jump also must not wipe meter.
            XCTAssertFalse(rule.advance(at: jumped, calendar: cal, activity: rule.meterActivity, event: nil))
            XCTAssertEqual(rule.generation, originalGen)

            // Once real 23h55m monotonic window elapses on the same boot, rollover MUST succeed cleanly.
            let fullWindowElapsed = FlintLedgerInstant(
                wall: t0.addingTimeInterval(FlintUsageCooldownRule.postCooldownWindowSpan + 5),
                monotonic: 1_000 + FlintUsageCooldownRule.postCooldownWindowSpan + 5,
                bootID: "boot-1"
            )
            XCTAssertTrue(rule.advance(at: fullWindowElapsed, calendar: cal))
            XCTAssertNotEqual(rule.generation, originalGen, "Legitimate monotonic window rollover must still rotate meter")
            XCTAssertFalse(rule.cooling)
        }

        // Confirmed reboot past windowEnd still rolls over; confirmed reboot with wall < windowStart - 1 still rejects threshold.
        do {
            var rule = FlintUsageCooldownRule(
                id: "cd2d", name: "Social", selectionData: selData,
                usageMinutes: 10, cooldownMinutes: 30, enabled: true, now: startInstant
            )
            let originalGen = rule.generation
            let rebootPastEnd = FlintLedgerInstant(
                wall: t0.addingTimeInterval(25 * 3600),
                monotonic: 10,
                bootID: "boot-2"
            )
            XCTAssertTrue(rule.advance(at: rebootPastEnd, calendar: cal))
            XCTAssertNotEqual(rule.generation, originalGen)

            var ruleBack = FlintUsageCooldownRule(
                id: "cd2e", name: "Social", selectionData: selData,
                usageMinutes: 10, cooldownMinutes: 30, enabled: true, now: startInstant
            )
            let rebootBeforeStart = FlintLedgerInstant(
                wall: t0.addingTimeInterval(-120),
                monotonic: 10,
                bootID: "boot-2"
            )
            XCTAssertTrue(ruleBack.advance(at: rebootBeforeStart, calendar: cal, activity: ruleBack.meterActivity, event: ruleBack.thresholdEvent))
            XCTAssertFalse(ruleBack.cooling)
        }
    }

    // MARK: - CORE-P1-3: Instagram Hardcore Night & 5m Daytime Threshold Anti-Bypass

    func testCoreP1_3_InstagramNightShieldAndDaytimeThresholdSurviveSameBootWallJumps() throws {
        let cal = makeCalendar(.gregorian, tzID: "UTC")
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-p1-3") as ApplicationToken)

        // PROBE_3A: Active Hardcore Night (23:00) + same-boot forward wall jump to 12:00 next day -> night shield MUST stay ON.
        do {
            let night23 = ISO8601DateFormatter().date(from: "2026-12-28T23:00:00Z")!
            let startInstant = FlintLedgerInstant(wall: night23, monotonic: 1_000, bootID: "boot-1")
            var cycle = InstagramCycle(token: tokenData, now: startInstant, calendar: cal)
            cycle.installing = false
            cycle.retired = false
            cycle.disabled = nil
            cycle.guardWindow = InstagramCycle.occurrence(night23, calendar: cal)
            cycle.guardAnchor = startInstant

            let before = InstagramCycle.shields(
                owner: cycle, enforcing: true, at: startInstant,
                calendar: cal, nightReady: true, meterReady: true
            )
            XCTAssertTrue(before.night)

            // Same-boot forward wall jump to next day 12:00 (+13h wall, +10s monotonic).
            let jumped = FlintLedgerInstant(
                wall: night23.addingTimeInterval(13 * 3600),
                monotonic: 1_010,
                bootID: "boot-1"
            )
            let afterJump = InstagramCycle.shields(
                owner: cycle, enforcing: true, at: jumped,
                calendar: cal, nightReady: true, meterReady: true
            )
            XCTAssertTrue(afterJump.night, "CORE-P1-3: same-boot forward wall jump must not drop active Hardcore Night shield")

            // Same forward wall jump under iOS 27 boottime: shift (+20s monotonic).
            var btCycle = cycle
            btCycle.guardAnchor = FlintLedgerInstant(wall: night23, monotonic: 1_000, bootID: "boottime:1798497800")
            let btJumped = FlintLedgerInstant(
                wall: night23.addingTimeInterval(13 * 3600),
                monotonic: 1_020,
                bootID: "boottime:1798544580"
            )
            let afterBoottimeJump = InstagramCycle.shields(
                owner: btCycle, enforcing: true, at: btJumped,
                calendar: cal, nightReady: true, meterReady: true
            )
            XCTAssertTrue(afterBoottimeJump.night, "CORE-P1-3: iOS 27 boottime: wall jump must not drop active Night shield")

            // Legitimate monotonic morning expiry (12h00m01s later -> 11:00:01) releases night shield cleanly.
            let morning = FlintLedgerInstant(
                wall: night23.addingTimeInterval(12 * 3600 + 1),
                monotonic: 1_000 + 12 * 3600 + 1,
                bootID: "boot-1"
            )
            let afterMorning = InstagramCycle.shields(
                owner: cycle, enforcing: true, at: morning,
                calendar: cal, nightReady: true, meterReady: true
            )
            XCTAssertFalse(afterMorning.night, "Legitimate 11:00 morning expiry must release Night shield")

            // Confirmed reboot past 11:00 also releases cleanly.
            let rebootMorning = FlintLedgerInstant(
                wall: night23.addingTimeInterval(13 * 3600),
                monotonic: 20,
                bootID: "boot-2"
            )
            let afterReboot = InstagramCycle.shields(
                owner: cycle, enforcing: true, at: rebootMorning,
                calendar: cal, nightReady: true, meterReady: true
            )
            XCTAssertFalse(afterReboot.night)
        }

        // PROBE_3B & 3B2: Daytime 5m threshold with same-boot backward wall jumps (11:02:05 and 10:59:00) -> MUST enter cooldown.
        let day11 = ISO8601DateFormatter().date(from: "2026-12-28T11:00:00Z")!
        let dayStart = FlintLedgerInstant(wall: day11, monotonic: 2_000, bootID: "boot-1")
        for (label, wallOffset) in [("PROBE_3B (11:02:05)", 125.0), ("PROBE_3B2 (10:59:00)", -60.0)] {
            var cycle = InstagramCycle(token: tokenData, now: dayStart, calendar: cal)
            cycle.installing = false
            let jumpedBack = FlintLedgerInstant(
                wall: day11.addingTimeInterval(wallOffset),
                monotonic: 2_000 + 305,
                bootID: "boot-1"
            )
            cycle.advance(jumpedBack, calendar: cal, activity: cycle.meter, threshold: cycle.event)
            XCTAssertTrue(cycle.cooling, "CORE-P1-3 \(label): same-boot backward wall jump must not defeat 5m threshold")
        }

        // PROBE_3C: Daytime forward wall jump (+12h to 23:00) at 4m50s must not wipe meter; at 5m05s with threshold MUST enter cooldown.
        do {
            var cycle = InstagramCycle(token: tokenData, now: dayStart, calendar: cal)
            cycle.installing = false
            let originalGen = cycle.generation
            let originalMeter = cycle.meter
            let originalEvent = cycle.event

            let jumpedAt4m50 = FlintLedgerInstant(
                wall: day11.addingTimeInterval(12 * 3600),
                monotonic: 2_000 + 290,
                bootID: "boot-1"
            )
            cycle.advance(jumpedAt4m50, calendar: cal)
            XCTAssertEqual(cycle.generation, originalGen, "CORE-P1-3 PROBE_3C: same-boot +12h wall jump must not wipe daytime meter")
            XCTAssertEqual(cycle.meter, originalMeter)

            let jumpedAt5m05 = FlintLedgerInstant(
                wall: day11.addingTimeInterval(12 * 3600 + 15),
                monotonic: 2_000 + 305,
                bootID: "boot-1"
            )
            cycle.advance(jumpedAt5m05, calendar: cal, activity: originalMeter, threshold: originalEvent)
            XCTAssertTrue(cycle.cooling, "CORE-P1-3: 5m05s threshold after same-boot +12h forward wall jump must still enter cooldown")
        }
    }

    // MARK: - CORE-P2-1: Post-Reboot Midnight Realignment & Repeating Carrier Recovery

    func testCoreP2_1_PostRebootRealignmentRestoresRepeatingCarrierWithoutWeakeningPC60OrShorteningDays() throws {
        // 1. Backward-compatible JSON decode (omitted rebootedInPeriod / postRebootRealign default cleanly).
        do {
            let legacyJSON = """
            {
              "incarnation": "\(UUID().uuidString)",
              "revision": 1,
              "contractVersion": 12,
              "activityRevision": 1,
              "timeZoneID": "UTC",
              "usesLegacyActivityName": false,
              "requiresTierReview": false
            }
            """.data(using: .utf8)!
            let decoded = try JSONDecoder().decode(FlintRuleProtection.self, from: legacyJSON)
            XCTAssertFalse(decoded.rebootedInPeriod)
            XCTAssertNil(decoded.postRebootRealign)
            XCTAssertTrue(decoded.isValid)
        }

        // 2. End-to-end PROBE_10 on BOTH FlintLimitRule (.limits) and FlintOpenLimitRule (.openLimits).
        func verifyDailyDomain<Rule: FlintGatedRule>(_ makeRule: () -> Rule, label: String) throws {
            let h = try RuleHarness(); defer { h.clean() }
            let day1At10 = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
            h.now = day1At10
            h.monotonic = 1_000
            h.boot = "boot-1"

            let installed = h.install(makeRule())
            let day1Window = try XCTUnwrap(installed.protection?.occurrence)
            XCTAssertTrue(installed.registration(clock: h.clock).schedule.repeats, "\(label): initial carrier repeats")

            // 8-hour powered-off reboot: Dec 28 10:00Z -> Dec 28 18:00Z (boot-2, mono=10).
            h.now = day1At10.addingTimeInterval(8 * 3600)
            h.monotonic = 10
            h.boot = "boot-2"

            let afterReboot = try XCTUnwrap(h.environment.observedRules(Rule.self)?.first)
            // PC-60: reboot must NEVER mint a free daily reset; timeline stays at 10:00Z on Day 1.
            XCTAssertEqual(FlintRuleOccurrenceClock.date(for: afterReboot, clock: h.clock), day1At10)
            XCTAssertEqual(afterReboot.occurrence(at: h.now, clock: h.clock), day1Window, "\(label): PC-60 preserved across reboot")
            XCTAssertEqual(afterReboot.protection?.rebootedInPeriod, true)
            XCTAssertFalse(afterReboot.registration(clock: h.clock).schedule.repeats, "\(label): post-reboot lagged carrier is finite")

            // Register finite carrier as the OS monitor would.
            h.center.held[.init(afterReboot.activityName)] = afterReboot.registration(clock: h.clock)

            // 14h05m monotonic uptime passes on boot-2 -> wall = Dec 29 08:05Z (Day 1 finished monotonically!).
            h.advance(14 * 3600 + 300)
            let monitor = FlintRuleMonitor(environment: h.environment)
            _ = monitor.handle(.end, activity: afterReboot.activityName)

            let bridgeRule = try XCTUnwrap(h.load(Rule.self).first)
            XCTAssertNotEqual(bridgeRule.protection?.occurrence, day1Window, "\(label): Day 1 rolled over to Day 2")
            XCTAssertFalse(bridgeRule.protection?.rebootedInPeriod ?? true)
            let realign = try XCTUnwrap(bridgeRule.protection?.postRebootRealign, "\(label): bridge realign started")
            let expectedMidnight = ISO8601DateFormatter().date(from: "2026-12-31T00:00:00Z")!
            XCTAssertEqual(realign.targetMidnight, expectedMidnight)
            XCTAssertEqual(realign.holdRemaining, 15 * 3600 + 55 * 60, accuracy: 1.0)

            // Bridge carrier starts at or before now so Time Limit meters continuously, and ends at Dec 31 00:00Z.
            let bridgeReg = bridgeRule.registration(clock: h.clock)
            XCTAssertFalse(bridgeReg.schedule.repeats)
            XCTAssertEqual(
                FlintRuleOccurrenceClock.display(try XCTUnwrap(bridgeRule.protection?.occurrence), for: bridgeRule, clock: h.clock).end,
                expectedMidnight
            )

            // 24h into bridge (Dec 30 08:05Z): STILL in bridge (total 39h55m >= 1 full day, never shortened!).
            h.advance(24 * 3600)
            let midBridge = try XCTUnwrap(h.environment.observedRules(Rule.self)?.first)
            XCTAssertEqual(midBridge.occurrence(at: h.now, clock: h.clock), bridgeRule.protection?.occurrence,
                           "\(label): bridge period must remain active through full day until aligned midnight")

            // Remaining 15h55m elapses -> wall reaches Dec 31 00:00:00Z!
            h.advance(15 * 3600 + 55 * 60)
            _ = monitor.handle(.end, activity: bridgeRule.activityName)

            let realigned = try XCTUnwrap(h.load(Rule.self).first)
            XCTAssertNil(realigned.protection?.postRebootRealign, "\(label): bridge cleared after midnight snap")
            XCTAssertFalse(realigned.protection?.rebootedInPeriod ?? true)
            XCTAssertEqual(
                abs(h.now.timeIntervalSince(FlintRuleOccurrenceClock.date(for: realigned, clock: h.clock))),
                0,
                accuracy: 1.0,
                "\(label): timeline must realign to exact midnight boundary (0 lag)"
            )
            let restored = realigned.registration(clock: h.clock)
            XCTAssertTrue(restored.schedule.repeats, "\(label): repeating 00:00->23:59:59 carrier MUST be restored")
            XCTAssertEqual(restored.schedule.intervalStart.hour, 0)
            XCTAssertEqual(restored.schedule.intervalStart.minute, 0)
            XCTAssertEqual(restored.schedule.intervalEnd.hour, 23)
            XCTAssertEqual(restored.schedule.intervalEnd.minute, 59)
            XCTAssertEqual(restored.schedule.intervalEnd.second, 59)
            // Monitor automatically re-registered the repeating carrier on the trusted boundary callback!
            XCTAssertEqual(h.center.held[.init(realigned.activityName)]?.schedule.repeats, true,
                           "\(label): FlintRuleMonitor must restore repeating carrier on trustedBoundary")
        }

        try verifyDailyDomain({
            FlintLimitRule(id: "lim-realign", name: "Limit", thresholdMinutes: 15,
                           breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
        }, label: "FlintLimitRule")

        try verifyDailyDomain({
            FlintOpenLimitRule(id: "open-realign", name: "Opens", opensAllowed: 3,
                               breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
        }, label: "FlintOpenLimitRule")

        // 3. Adversarial 23:59:50 wall spoof right before Day 1 ends NEVER shortens Day 2 below 1 full day,
        //    and same-boot wall jumps (NO reboot) NEVER trigger realignment.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
            h.monotonic = 1_000
            h.boot = "boot-1"
            let installed = h.install(FlintLimitRule(
                id: "spoof-limit", name: "Limit", thresholdMinutes: 15,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")
            ))

            // Same-boot +24h wall spoof (NO reboot): rebootedInPeriod stays false, no realignment!
            h.now.addTimeInterval(24 * 3600)
            let sameBootObserved = try XCTUnwrap(h.environment.observedRules(FlintLimitRule.self)?.first)
            XCTAssertFalse(sameBootObserved.protection?.rebootedInPeriod ?? true)
            XCTAssertNil(sameBootObserved.protection?.postRebootRealign)

            // Now real reboot, then attacker spoofs wall to Dec 29 23:59:50Z right at Day 1 rollover!
            h.boot = "boot-2"
            h.monotonic = 10
            h.now = ISO8601DateFormatter().date(from: "2026-12-28T18:00:00Z")!
            _ = h.environment.observedRules(FlintLimitRule.self)

            // Advance 14h monotonically so Day 1 completes, while spoofing wall to Dec 29 23:59:50Z (10s before midnight).
            h.monotonic += 14 * 3600
            h.now = ISO8601DateFormatter().date(from: "2026-12-29T23:59:50Z")!
            let rolled = try XCTUnwrap(h.environment.observedRules(FlintLimitRule.self))
            let frozen = try XCTUnwrap(h.environment.freezeOccurrences(rolled)?.first)
            let day2Window = try XCTUnwrap(frozen.protection?.occurrence)
            XCTAssertNotEqual(day2Window, installed.protection?.occurrence)

            // 15 seconds later (wall = Dec 30 00:00:05Z): Day 2 MUST STILL be active (never shortened to 10s!).
            h.advance(15)
            XCTAssertEqual(frozen.occurrence(at: h.now, clock: h.clock), day2Window,
                           "Adversarial 23:59:50 wall spoof must never shorten post-reboot Day 2 below 1 full day")

            // 23h59m50s later (total 24h00m05s): STILL active until full 24h00m10s elapses!
            h.advance(23 * 3600 + 59 * 60 + 50)
            XCTAssertEqual(frozen.occurrence(at: h.now, clock: h.clock), day2Window)

            // Final 5s elapses (wall = Dec 31 00:00:00Z): now rolls over cleanly!
            h.advance(5)
            XCTAssertNotEqual(frozen.occurrence(at: h.now, clock: h.clock), day2Window)
        }
    }

    // MARK: - CORE-P2-2: FlintUsageClockMath Corrupt Future Anchor on Same Real Boot UUID

    func testCoreP2_2_CorruptFutureMonotonicOnSameRealBootFailsClosed() throws {
        let t0 = ISO8601DateFormatter().date(from: "2026-12-28T12:00:00Z")!
        let corruptAnchor = FlintLedgerInstant(wall: t0, monotonic: 50_000, bootID: "real-uuid-A")
        let sameRealBoot = FlintLedgerInstant(wall: t0.addingTimeInterval(3_600), monotonic: 1_000, bootID: "real-uuid-A")

        // PROBE_4C: Same real boot UUID with monotonic regression -> MUST fail conservatively (confirmedReboot == false, elapsed == carried).
        let result = FlintUsageClockMath.elapsed(from: corruptAnchor, carried: 120, to: sameRealBoot)
        XCTAssertFalse(result.confirmedReboot)
        XCTAssertEqual(result.elapsed, 120)

        // Active cooldown with corrupt future anchor on same real boot must NOT expire on raw wall jump.
        let selData = try makeSelection("cd-corrupt-anchor")
        let cal = makeCalendar(.gregorian, tzID: "UTC")
        var rule = FlintUsageCooldownRule(
            id: "cd4c", name: "App", selectionData: selData,
            usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: corruptAnchor
        )
        rule.cooling = true
        rule.anchor = corruptAnchor
        rule.carried = 0
        rule.cooldownEnd = t0.addingTimeInterval(25 * 60)
        XCTAssertTrue(rule.isActiveCooldown(at: sameRealBoot))
        XCTAssertEqual(rule.remainingCooldown(at: sameRealBoot), 25 * 60)
        _ = rule.advance(at: sameRealBoot, calendar: cal)
        XCTAssertTrue(rule.cooling)

        // Negative / NaN / Infinity monotonic and malformed/empty boot IDs must also fail conservatively.
        for badMono in [-1.0, .nan, .infinity, -.infinity] {
            let badNow = FlintLedgerInstant(wall: t0.addingTimeInterval(3_600), monotonic: badMono, bootID: "real-uuid-B")
            let r = FlintUsageClockMath.elapsed(from: corruptAnchor, carried: 45, to: badNow)
            XCTAssertFalse(r.confirmedReboot)
            XCTAssertEqual(r.elapsed, 45)
        }
        for badBoot in ["", "boottime:0", "boottime:abc"] {
            let badNow = FlintLedgerInstant(wall: t0.addingTimeInterval(3_600), monotonic: 1_000, bootID: badBoot)
            let r = FlintUsageClockMath.elapsed(from: corruptAnchor, carried: 45, to: badNow)
            XCTAssertFalse(r.confirmedReboot)
            XCTAssertEqual(r.elapsed, 45)

            // B4-P2-1: Malformed/empty boot IDs must ALSO fail closed when now.monotonic >= anchor.monotonic
            // (on now, on anchor, or when both carry the same malformed boot ID).
            let validAnchor = FlintLedgerInstant(wall: t0, monotonic: 1_000, bootID: "real-uuid-A")
            let forwardBadNow = FlintLedgerInstant(wall: t0.addingTimeInterval(4_000), monotonic: 5_000, bootID: badBoot)
            let rNow = FlintUsageClockMath.elapsed(from: validAnchor, carried: 45, to: forwardBadNow)
            XCTAssertFalse(rNow.confirmedReboot, "B4-P2-1: bad now.bootID=\(badBoot) must not confirm reboot")
            XCTAssertEqual(rNow.elapsed, 45, "B4-P2-1: bad now.bootID=\(badBoot) must not leak monotonic delta")

            let badAnchor = FlintLedgerInstant(wall: t0, monotonic: 1_000, bootID: badBoot)
            let forwardValidNow = FlintLedgerInstant(wall: t0.addingTimeInterval(4_000), monotonic: 5_000, bootID: "real-uuid-A")
            let rAnchor = FlintUsageClockMath.elapsed(from: badAnchor, carried: 45, to: forwardValidNow)
            XCTAssertFalse(rAnchor.confirmedReboot, "B4-P2-1: bad anchor.bootID=\(badBoot) must not confirm reboot")
            XCTAssertEqual(rAnchor.elapsed, 45, "B4-P2-1: bad anchor.bootID=\(badBoot) must not leak monotonic delta")

            let rBoth = FlintUsageClockMath.elapsed(from: badAnchor, carried: 45, to: forwardBadNow)
            XCTAssertFalse(rBoth.confirmedReboot, "B4-P2-1: matching bad bootID=\(badBoot) must not confirm reboot")
            XCTAssertEqual(rBoth.elapsed, 45, "B4-P2-1: matching bad bootID=\(badBoot) must not leak monotonic delta")
        }

        // Missing boot identity (nil) still preserves monotonic delta when now.monotonic >= anchor.monotonic.
        do {
            let nilAnchor = FlintLedgerInstant(wall: t0, monotonic: 1_000, bootID: nil)
            let nilNow = FlintLedgerInstant(wall: t0.addingTimeInterval(4_000), monotonic: 5_000, bootID: nil)
            let rNil = FlintUsageClockMath.elapsed(from: nilAnchor, carried: 45, to: nilNow)
            XCTAssertFalse(rNil.confirmedReboot)
            XCTAssertEqual(rNil.elapsed, 4_045)
        }

        // Real reboot (different real boot UUIDs, or boottime: with monotonic reset) STILL confirms reboot.
        let realReboot = FlintLedgerInstant(wall: t0.addingTimeInterval(3_600), monotonic: 1_000, bootID: "real-uuid-B")
        let rebootRes = FlintUsageClockMath.elapsed(from: corruptAnchor, carried: 120, to: realReboot)
        XCTAssertTrue(rebootRes.confirmedReboot)
        XCTAssertEqual(rebootRes.elapsed, 3_720)

        let btAnchor = FlintLedgerInstant(wall: t0, monotonic: 50_000, bootID: "boottime:1798359200")
        let btReboot = FlintLedgerInstant(wall: t0.addingTimeInterval(3_600), monotonic: 100, bootID: "boottime:1798359200")
        let btRes = FlintUsageClockMath.elapsed(from: btAnchor, carried: 120, to: btReboot)
        XCTAssertTrue(btRes.confirmedReboot)
        XCTAssertEqual(btRes.elapsed, 3_720)
    }

    // MARK: - CORE-P3-1: FlintRuleArbiter.reconcilePendingEditDelays `.unavailable` Guard

    func testCoreP3_1_ReconcilePendingEditDelaysRefusesMaturingEditAndTurnOffWhenRecoveryGateUnavailable() throws {
        for action in [FlintQueuedRuleChange.Action.turnOff, .edit] {
            let h = try RuleHarness(); defer { h.clean() }
            // Schedule 09:00-17:00 UTC, currently inactive at 06:00 UTC.
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T06:00:00Z")!
            var schedule = h.schedule(tier: .hardcore)
            schedule.protection = .init(timeZoneID: "UTC")
            let installed = h.install(schedule)

            // Arm 15-minute Voluntary Edit Delay in the ledger.
            let delayStore = FlintEditDelayStore(
                defaults: { h.defaults },
                ledger: { h.ledger },
                clock: h.clock,
                storageWritable: { true }
            )
            guard case .applied = delayStore.requestChange(to: .minutes15, confirmed: true, origin: .interactive) else {
                return XCTFail("Expected 15-minute Edit Delay to arm")
            }

            let arbiter = FlintRuleArbiter(environment: h.environment)
            if action == .turnOff {
                guard case let .editDelayRequired(ticket, 900, .turnOff) = arbiter.setEnabled(
                    FlintScheduleRule.self, id: installed.id, enabled: false,
                    revision: installed.revision, confirmation: nil, origin: .interactive
                ) else { return XCTFail("Expected editDelayRequired for turnOff") }
                XCTAssertEqual(
                    arbiter.setEnabled(FlintScheduleRule.self, id: installed.id, enabled: false,
                                       revision: installed.revision, confirmation: ticket, origin: .interactive),
                    .queued(until: h.now.addingTimeInterval(900))
                )
            } else {
                var weakened = installed
                weakened.breakLevel = .easy
                guard case let .editDelayRequired(ticket, 900, .edit) = arbiter.upsert(
                    weakened, confirmation: nil, origin: .interactive
                ) else { return XCTFail("Expected editDelayRequired for edit") }
                XCTAssertEqual(
                    arbiter.upsert(weakened, confirmation: ticket, origin: .interactive),
                    .queued(until: h.now.addingTimeInterval(900))
                )
            }

            // Advance 16 minutes past maturation while schedule is still inactive (06:16 UTC).
            h.advance(960)

            // Under `.unavailable` recovery gate, `applyQueued` -> `reconcilePendingEditDelays` MUST NOT apply `.edit`/`.turnOff`.
            var unavailableEnv = h.environment
            unavailableEnv.recoveryGate = { .unavailable }
            let unavailArbiter = FlintRuleArbiter(environment: unavailableEnv)
            XCTAssertTrue(unavailArbiter.applyQueued(FlintScheduleRule.self))

            let stillPending = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
            XCTAssertTrue(stillPending.enabled, "CORE-P3-1 (\(action)): must not disable while recoveryGate == .unavailable")
            XCTAssertEqual(stillPending.breakLevel, .hardcore, "CORE-P3-1 (\(action)): must not weaken while recoveryGate == .unavailable")
            XCTAssertNotNil(stillPending.protection?.pendingEditDelay, "CORE-P3-1 (\(action)): pendingEditDelay must remain preserved")

            // Once recovery gate recovers to `.enforcing`, next reconcile matures cleanly!
            XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self))
            let matured = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
            XCTAssertNil(matured.protection?.pendingEditDelay)
            if action == .turnOff {
                XCTAssertFalse(matured.enabled)
            } else {
                XCTAssertEqual(matured.breakLevel, .easy)
            }
        }
    }

    // MARK: - Batch 4 v2 Blocker Regressions (B4-P1-1..4, B4-P2-1..3)

    /// B4-P1-1 + B4-P2-2: During `PostRebootRealign`, `bridgeStart` anchors `displayed.start`
    /// immutably so `FlintLimitsController.reload()` performs 0 re-registrations (no usage wipe),
    /// `FlintRemovalGuard` stays `.deny`, and both Removal Guard & Deletion Guard include
    /// `remainingPostRebootHold` in `logicalEnd` / `endsAt`.
    func testB4_P1_1_And_P2_2_PostRebootRealignStableScheduleRemovalGuardAndEndTimes() throws {
        // 1. Backward-compatible PostRebootRealign JSON decode without `bridgeStart`, plus validation.
        do {
            let legacyRealignJSON = """
            {
              "holdRemaining": 57300,
              "bridgeEnd": 820281600,
              "targetMidnight": 820368000
            }
            """.data(using: .utf8)!
            let decoded = try JSONDecoder().decode(FlintRuleProtection.PostRebootRealign.self, from: legacyRealignJSON)
            XCTAssertNil(decoded.bridgeStart)
            XCTAssertTrue(decoded.isValid)

            let invalidStart = FlintRuleProtection.PostRebootRealign(
                holdRemaining: 3_600,
                bridgeEnd: ISO8601DateFormatter().date(from: "2026-12-30T00:00:00Z")!,
                targetMidnight: ISO8601DateFormatter().date(from: "2026-12-31T00:00:00Z")!,
                bridgeStart: ISO8601DateFormatter().date(from: "2026-12-31T00:00:00Z")!
            )
            XCTAssertFalse(invalidStart.isValid)
        }

        // 2. Full reload() + RemovalGuard + DeletionGuard verification across hold & bridge day.
        let h = try RuleHarness(); defer { h.clean() }
        let day1At10 = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
        h.now = day1At10
        h.monotonic = 1_000
        h.boot = "boot-1"

        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken("b4-p1-1-limit")]

        let hcConsentID = UUID()
        let allFiniteConsentID = UUID()
        var rule = FlintLimitRule(
            id: "lim-b4-bridge", name: "Bridge Limit", thresholdMinutes: 15,
            selection: selection, breakLevel: .hardcore,
            protection: .init(timeZoneID: "UTC")
        )
        rule.protection?.removalGuard = true
        rule.protection?.hardcoreGeneration = hcConsentID
        rule.protection?.allFiniteGuard = allFiniteConsentID
        let installed = h.install(rule)
        h.center.held[.init(installed.activityName)] = installed.registration(clock: h.clock)

        // 8h reboot: Dec 28 10:00Z -> Dec 28 18:00Z (boot-2, mono=10).
        h.now = day1At10.addingTimeInterval(8 * 3600)
        h.monotonic = 10
        h.boot = "boot-2"
        let afterReboot = try XCTUnwrap(h.environment.observedRules(FlintLimitRule.self)?.first)
        h.center.held[.init(afterReboot.activityName)] = afterReboot.registration(clock: h.clock)

        // 14h05m monotonic uptime on boot-2 -> Dec 29 08:05:00Z (Day 1 ends; PostRebootRealign starts).
        h.advance(14 * 3600 + 300)
        let bridgeT0 = h.now
        let expectedMidnight = ISO8601DateFormatter().date(from: "2026-12-31T00:00:00Z")!

        // Configure capture closures so Day 2 freeze retains both removalGuard and allFiniteGuard.
        let hcPref = FlintRemovalGuardPreference.Store(defaults: h.defaults, key: FlintRemovalGuardPreference.key)
        try hcPref.save(.init(enabled: true, disclosedAt: day1At10, disclosureVersion: 1, consentID: hcConsentID))
        let allFinitePref = FlintRemovalGuardPreference.Store(defaults: h.defaults, key: FlintRemovalGuardPreference.allActiveBlocksKey)
        try allFinitePref.save(.init(enabled: true, disclosedAt: day1At10, disclosureVersion: 1, consentID: allFiniteConsentID))

        let controller = FlintLimitsController(environment: h.environment)
        controller.reload()

        let atBridgeStart = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        let realignT0 = try XCTUnwrap(atBridgeStart.protection?.postRebootRealign)
        XCTAssertEqual(realignT0.bridgeStart, bridgeT0)
        XCTAssertEqual(realignT0.targetMidnight, expectedMidnight)
        let initialBridgeSchedule = try XCTUnwrap(h.center.held[.init(atBridgeStart.activityName)]?.schedule)
        let startsAfterBridgeInit = h.center.starts.count

        // Advance 14 minutes into PostRebootRealign hold (Dec 29 08:19:00Z):
        // reload() MUST produce the exact same DeviceActivitySchedule (0 re-registrations!).
        h.advance(14 * 60)
        controller.reload()
        XCTAssertEqual(h.center.starts.count, startsAfterBridgeInit,
                       "B4-P1-1: FlintLimitsController.reload() 14m into PostRebootRealign must not re-register or wipe usage")
        let scheduleAt14m = try XCTUnwrap(h.center.held[.init(atBridgeStart.activityName)]?.schedule)
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(scheduleAt14m, initialBridgeSchedule),
                      "B4-P1-1: bridge DeviceActivitySchedule must remain identical at T+14m")

        // Advance 1 more second (08:19:01Z) and verify Removal Guard & Deletion Guard.
        h.advance(1)
        let reloaded14m = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        XCTAssertTrue(
            FlintActivityDefinition.schedulesMatch(reloaded14m.registration(clock: h.clock).schedule, initialBridgeSchedule),
            "B4-P1-1: schedule must not shift second-by-second during hold"
        )

        let (guardEnv, sessionStore) = try makeDefaultsBackedGuardEnvironment(for: h)
        let owners = try XCTUnwrap(FlintRemovalGuardInventory.load(
            environment: guardEnv,
            store: sessionStore,
            clock: h.clock
        ))
        XCTAssertEqual(owners.count, 1)
        XCTAssertEqual(owners.first?.registration, .observed, "B4-P1-1: Removal Guard must stay .observed (not .pendingRepair)")
        XCTAssertEqual(FlintRemovalGuard.decide(owners: owners, clock: h.clock), .deny,
                       "B4-P1-1: FlintRemovalGuard.decide must stay .deny throughout hold")
        if case let .deferUntil(deferredUntil) = FlintRemovalGuard.decidePreferenceChange(to: false, owners: owners, clock: h.clock) {
            XCTAssertEqual(deferredUntil.timeIntervalSince(expectedMidnight), 0, accuracy: 1.0,
                           "B4-P2-2: Removal Guard preference deferral must match true bridge end")
        } else {
            XCTFail("B4-P2-2: expected Removal Guard preference deferral until Dec 31 00:00Z")
        }
        if case let .deferUntil(deferredAllFinite) = FlintRemovalGuard.decidePreferenceChange(
            to: false, owners: owners, clock: h.clock, scope: .allFiniteActiveBlocks
        ) {
            XCTAssertEqual(deferredAllFinite.timeIntervalSince(expectedMidnight), 0, accuracy: 1.0,
                           "B4-P2-2: allFiniteActiveBlocks preference deferral must match true bridge end")
        } else {
            XCTFail("B4-P2-2: expected allFiniteActiveBlocks preference deferral until Dec 31 00:00Z")
        }
        XCTAssertEqual(
            try XCTUnwrap(owners.first?.logicalEnd?.wall).timeIntervalSince(expectedMidnight),
            0,
            accuracy: 1.0,
            "B4-P2-2: FlintRemovalGuard logicalEnd must include remainingPostRebootHold"
        )

        let deletionState = FlintRuleDeletionGuard.locked(guardEnv)
        guard case let .blocked(blockers, nextOpportunity, hasOpenEnded) = deletionState else {
            return XCTFail("B4-P2-2: expected Deletion Guard .blocked during PostRebootRealign, got \(deletionState)")
        }
        XCTAssertFalse(hasOpenEnded)
        XCTAssertEqual(blockers.count, 1)
        XCTAssertEqual(try XCTUnwrap(blockers.first?.endsAt).timeIntervalSince(expectedMidnight), 0, accuracy: 1.0,
                       "B4-P2-2: Deletion Guard blocker endsAt must include remainingPostRebootHold")
        XCTAssertEqual(try XCTUnwrap(nextOpportunity).timeIntervalSince(expectedMidnight), 0, accuracy: 1.0,
                       "B4-P2-2: Deletion Guard nextOpportunity must include remainingPostRebootHold")

        // Also verify schedule stays identical AFTER holdRemaining reaches 0 during the bridge day (T0 + 20h = Dec 30 04:05:00Z).
        h.advance(20 * 3600 - 14 * 60 - 1)
        controller.reload()
        XCTAssertEqual(h.center.starts.count, startsAfterBridgeInit,
                       "B4-P1-1: bridge schedule must remain identical across hold-to-bridge-day transition")
    }

    /// B4-P1-2: `InstagramCycle.advance` must not double-count `carried` in `windowNow` after
    /// a reboot or an iOS 27 `boottime:` 1s NTP tick during cooldown (evicting today's evening meter).
    func testB4_P1_2_InstagramRebootAndNTPTickDoNotDoubleCountCarriedOrEvictEveningWindow() throws {
        let cal = makeCalendar(.gregorian, tzID: "UTC")
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-b4-p1-2") as ApplicationToken)
        let todayEnd = ISO8601DateFormatter().date(from: "2026-12-28T22:30:00Z")!

        // Scenario C1: Confirmed reboot 24m into 25m cooldown (21:45Z -> reboot at 22:09Z with 1m left).
        do {
            let start = ISO8601DateFormatter().date(from: "2026-12-28T21:40:00Z")!
            let t0 = FlintLedgerInstant(wall: start, monotonic: 1_000, bootID: "boot-1")
            var cycle = InstagramCycle(token: tokenData, now: t0, calendar: cal)
            cycle.installing = false

            // 5m05s usage -> enters 25m cooldown at 21:45:05Z (wake = 22:10:05Z; evening meter [22:10:05Z, 22:30:00Z]).
            let trig = FlintLedgerInstant(wall: start.addingTimeInterval(305), monotonic: 1_305, bootID: "boot-1")
            cycle.advance(trig, calendar: cal, activity: cycle.meter, threshold: cycle.event)
            XCTAssertTrue(cycle.cooling)
            XCTAssertEqual(cycle.windows?.first?.end, todayEnd)

            // Reboot at 22:09:05Z (24m elapsed -> carried = 1440, 1m remaining).
            let reboot = FlintLedgerInstant(wall: trig.wall.addingTimeInterval(24 * 60), monotonic: 50, bootID: "boot-2")
            cycle.advance(reboot, calendar: cal)
            XCTAssertTrue(cycle.cooling)
            XCTAssertEqual(cycle.carried, 1_440, accuracy: 0.5)
            XCTAssertEqual(cycle.windows?.first?.end, todayEnd)

            // 30s later on boot-2 (22:09:35Z, 30s left): MUST NOT double-count carried (1440s) and evict today!
            let plus30 = FlintLedgerInstant(wall: reboot.wall.addingTimeInterval(30), monotonic: 80, bootID: "boot-2")
            cycle.advance(plus30, calendar: cal)
            XCTAssertTrue(cycle.cooling)
            XCTAssertEqual(cycle.windows?.first?.end, todayEnd,
                           "B4-P1-2: C1 reboot during cooldown must not double-count carried and evict today's evening window")

            // 30s later (22:10:05Z, cooldown finishes): today's [22:10:05Z, 22:30:00Z] window MUST remain active!
            let cdDone = FlintLedgerInstant(wall: reboot.wall.addingTimeInterval(60), monotonic: 110, bootID: "boot-2")
            cycle.advance(cdDone, calendar: cal)
            XCTAssertFalse(cycle.cooling)
            XCTAssertEqual(cycle.windows?.first?.end, todayEnd,
                           "B4-P1-2: C1 evening window must survive cooldown completion after reboot")

            // 5m05s evening usage triggers next cooldown cleanly.
            let eveningTrig = FlintLedgerInstant(wall: cdDone.wall.addingTimeInterval(305), monotonic: 415, bootID: "boot-2")
            cycle.advance(eveningTrig, calendar: cal, activity: cycle.meter, threshold: cycle.event)
            XCTAssertTrue(cycle.cooling)
        }

        // Scenario C2: iOS 27 1s NTP tick during cooldown (24m into cooldown -> 22:06Z with 24m daytime left).
        do {
            let start = ISO8601DateFormatter().date(from: "2026-12-28T21:36:00Z")!
            let t0 = FlintLedgerInstant(wall: start, monotonic: 1_000, bootID: "boottime:1798490000")
            var cycle = InstagramCycle(token: tokenData, now: t0, calendar: cal)
            cycle.installing = false

            let trig = FlintLedgerInstant(wall: start.addingTimeInterval(300), monotonic: 1_300, bootID: "boottime:1798490000")
            cycle.advance(trig, calendar: cal, activity: cycle.meter, threshold: cycle.event)
            XCTAssertTrue(cycle.cooling)

            // 24m later with 1s boottime: NTP tick (22:05:00Z): re-anchors anchor = now, carried = 1440.
            let ntpTick = FlintLedgerInstant(
                wall: trig.wall.addingTimeInterval(24 * 60),
                monotonic: 1_300 + 24 * 60,
                bootID: "boottime:1798490001"
            )
            cycle.advance(ntpTick, calendar: cal)
            XCTAssertTrue(cycle.cooling)
            XCTAssertEqual(cycle.carried, 1_440, accuracy: 0.5)

            // 1m later (22:06:00Z, 24m daytime still left until 22:30:00Z): cooldown finishes, today MUST NOT be evicted!
            let afterCooldown = FlintLedgerInstant(
                wall: ntpTick.wall.addingTimeInterval(60),
                monotonic: ntpTick.monotonic + 60,
                bootID: "boottime:1798490001"
            )
            cycle.advance(afterCooldown, calendar: cal)
            XCTAssertFalse(cycle.cooling)
            XCTAssertEqual(cycle.windows?.first?.end, todayEnd,
                           "B4-P1-2: C2 iOS 27 1s NTP tick during cooldown must not evict today's remaining 24m evening window")
        }

        // Scenario C3: Post-reboot cooldown end with `since > now.monotonic` (`carried > 0` after cooldown).
        do {
            let start = ISO8601DateFormatter().date(from: "2026-12-28T21:30:00Z")!
            let t0 = FlintLedgerInstant(wall: start, monotonic: 5_000, bootID: "boot-1")
            var cycle = InstagramCycle(token: tokenData, now: t0, calendar: cal)
            cycle.installing = false

            let trig = FlintLedgerInstant(wall: start.addingTimeInterval(300), monotonic: 5_300, bootID: "boot-1")
            cycle.advance(trig, calendar: cal, activity: cycle.meter, threshold: cycle.event)
            XCTAssertTrue(cycle.cooling)

            // Reboot finishes cooldown 10m overdue (22:10:00Z) with small now.monotonic = 10 -> carried = 590.
            let rebootOverdue = FlintLedgerInstant(
                wall: trig.wall.addingTimeInterval(35 * 60),
                monotonic: 10,
                bootID: "boot-2"
            )
            cycle.advance(rebootOverdue, calendar: cal)
            XCTAssertFalse(cycle.cooling)
            XCTAssertEqual(cycle.carried, 590, accuracy: 0.5)
            XCTAssertEqual(cycle.windows?.first?.end, todayEnd)

            // 60s later on boot-2 (22:11:00Z, 19m daytime left): MUST NOT double-count carried=590s!
            let plus60 = FlintLedgerInstant(wall: rebootOverdue.wall.addingTimeInterval(60), monotonic: 70, bootID: "boot-2")
            cycle.advance(plus60, calendar: cal)
            XCTAssertEqual(cycle.windows?.first?.end, todayEnd,
                           "B4-P1-2: C3 post-cooldown carried anchor must not double-count carried on next advance")
        }
    }

    /// B4-P1-3: Eastbound timezone travel (NYC 01:00 EST -> Tokyo 15:01 JST) must NOT clamp
    /// `effectiveNow` to NYC's future `old.first.day` and skip 7.5h of Tokyo daytime metering.
    func testB4_P1_3_InstagramEastboundTravelNYCToTokyoPreservesAfternoonDaytimeMeter() throws {
        let nycCal = makeCalendar(.gregorian, tzID: "America/New_York")
        let tokyoCal = makeCalendar(.gregorian, tzID: "Asia/Tokyo")
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-b4-p1-3") as ApplicationToken)

        // 2026-12-28 01:00:00 EST == 2026-12-28 06:00:00Z; old.first.day = Dec 28 11:00 EST (16:00:00Z).
        let nycWall = ISO8601DateFormatter().date(from: "2026-12-28T06:00:00Z")!
        let nycInstant = FlintLedgerInstant(wall: nycWall, monotonic: 2_000, bootID: "boot-1")
        var cycle = InstagramCycle(token: tokenData, now: nycInstant, calendar: nycCal)
        cycle.installing = false
        XCTAssertEqual(cycle.windows?.first?.day, ISO8601DateFormatter().date(from: "2026-12-28T16:00:00Z")!)

        // Arrive in Tokyo at 2026-12-28 06:01:00Z == 2026-12-28 15:01:00 JST (7h29m left until 22:30 JST = 13:30:00Z).
        let tokyoInstant = FlintLedgerInstant(wall: nycWall.addingTimeInterval(60), monotonic: 2_060, bootID: "boot-1")
        cycle.advance(tokyoInstant, calendar: tokyoCal)

        let expectedTokyoStart = ISO8601DateFormatter().date(from: "2026-12-28T02:00:00Z")! // 11:00 JST
        let expectedTokyoEnd = ISO8601DateFormatter().date(from: "2026-12-28T13:30:00Z")!   // 22:30 JST
        XCTAssertEqual(cycle.windows?.first?.day, expectedTokyoStart,
                       "B4-P1-3: eastbound travel must meter today's Tokyo daytime instead of jumping to tomorrow")
        XCTAssertEqual(cycle.windows?.first?.end, expectedTokyoEnd,
                       "B4-P1-3: eastbound travel must keep today's 22:30 JST daytime end")

        // 5m05s of Tokyo afternoon usage triggers cooldown cleanly.
        let tokyoTrig = FlintLedgerInstant(wall: tokyoInstant.wall.addingTimeInterval(305), monotonic: 2_365, bootID: "boot-1")
        cycle.advance(tokyoTrig, calendar: tokyoCal, activity: cycle.meter, threshold: cycle.event)
        XCTAssertTrue(cycle.cooling, "B4-P1-3: Tokyo afternoon 5m threshold must enter cooldown")
    }

    /// B4-P1-4: Post-cooldown backward wall jump (`-15m`) must NOT clip `eligibleSince` against
    /// raw `now.wall` and bypass a direct successor threshold callback (`cooling == false`).
    func testB4_P1_4_UsageCooldownPostCooldownBackwardWallJumpCannotBypassSuccessorThreshold() throws {
        let cal = makeCalendar(.gregorian, tzID: "UTC")
        let t0 = ISO8601DateFormatter().date(from: "2026-12-28T12:00:00Z")!
        let selData = try makeSelection("cd-b4-p1-4")

        // Case 1: Direct successor threshold after 30m cooldown + 11m monotonic usage with -15m wall jump.
        do {
            let startInstant = FlintLedgerInstant(wall: t0, monotonic: 1_000, bootID: "boot-1")
            var rule = FlintUsageCooldownRule(
                id: "cdb4p14", name: "Social", selectionData: selData,
                usageMinutes: 10, cooldownMinutes: 30, enabled: true, now: startInstant
            )
            rule.cooling = true
            rule.anchor = startInstant
            rule.carried = 0
            rule.cooldownEnd = t0.addingTimeInterval(30 * 60)
            rule.meterWindowStart = t0.addingTimeInterval(30 * 60)
            rule.meterWindowEnd = t0.addingTimeInterval(30 * 60 + FlintUsageCooldownRule.postCooldownWindowSpan)
            rule.usageRegistered = true

            // Total monotonic elapsed = 41m (30m cooldown + 11m post-cooldown usage),
            // while wall jumped back -15m to 12:26:00Z (< meterWindowStart 12:30:00Z).
            let jumpedBack = FlintLedgerInstant(
                wall: t0.addingTimeInterval(41 * 60 - 15 * 60),
                monotonic: 1_000 + 41 * 60,
                bootID: "boot-1"
            )
            let changed = rule.advance(at: jumpedBack, calendar: cal, activity: rule.meterActivity, event: rule.thresholdEvent)
            XCTAssertTrue(changed)
            XCTAssertTrue(rule.cooling, "B4-P1-4: -15m backward wall jump must not bypass direct successor threshold callback")
        }

        // Case 2: Same -15m wall jump when `carried > 0` after an NTP tick during cooldown (no double-count).
        do {
            let ntpAnchor = FlintLedgerInstant(wall: t0.addingTimeInterval(20 * 60), monotonic: 2_200, bootID: "boottime:1798490001")
            var rule = FlintUsageCooldownRule(
                id: "cdb4p14c", name: "Social", selectionData: selData,
                usageMinutes: 10, cooldownMinutes: 30, enabled: true, now: ntpAnchor
            )
            rule.cooling = true
            rule.anchor = ntpAnchor
            rule.carried = 20 * 60
            rule.cooldownEnd = t0.addingTimeInterval(30 * 60)
            rule.meterWindowStart = t0.addingTimeInterval(30 * 60)
            rule.meterWindowEnd = t0.addingTimeInterval(30 * 60 + FlintUsageCooldownRule.postCooldownWindowSpan)
            rule.usageRegistered = true

            // 21m further monotonic elapsed (total 41m: 10m left of cooldown + 11m post-cooldown usage),
            // wall jumped back -15m to 12:26:00Z.
            let jumpedBack = FlintLedgerInstant(
                wall: t0.addingTimeInterval(41 * 60 - 15 * 60),
                monotonic: 2_200 + 21 * 60,
                bootID: "boottime:1798489101"
            )
            let changed = rule.advance(at: jumpedBack, calendar: cal, activity: rule.meterActivity, event: rule.thresholdEvent)
            XCTAssertTrue(changed)
            XCTAssertTrue(rule.cooling, "B4-P1-4: -15m backward wall jump with carried > 0 must not bypass successor threshold")
        }
    }

    /// B4-P2-3: `FlintRuleArbiter.applyQueued` must preserve `rebootedInPeriod` and
    /// `postRebootRealign` alongside `timeAnchor` so maturing a queued edit never leaves a
    /// daily limit permanently stuck on finite one-shot carriers.
    func testB4_P2_3_ApplyQueuedPreservesPostRebootRealignmentState() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let day1At10 = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
        h.now = day1At10
        h.monotonic = 1_000
        h.boot = "boot-1"

        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken("b4-p2-3-limit")]
        let installed = h.install(FlintLimitRule(
            id: "lim-queued-reboot", name: "Daily Limit", thresholdMinutes: 15,
            selection: selection, breakLevel: .hardcore,
            protection: .init(timeZoneID: "UTC")
        ))

        // Queue a weakening edit (15m -> 30m) for Day 2 BEFORE reboot (snapshot has rebootedInPeriod == false).
        let arbiter = FlintRuleArbiter(environment: h.environment)
        var weakened = installed
        weakened.thresholdMinutes = 30
        guard case let .deferRequired(ticket, _) = arbiter.upsert(weakened, confirmation: nil, origin: .interactive) else {
            return XCTFail("Expected deferRequired when weakening active Hardcore daily limit")
        }
        guard case .queued = arbiter.upsert(weakened, confirmation: ticket, origin: .interactive) else {
            return XCTFail("Expected confirmed weakening edit to queue for next occurrence")
        }

        // 8h reboot: Dec 28 10:00Z -> Dec 28 18:00Z (boot-2, mono=10).
        h.now = day1At10.addingTimeInterval(8 * 3600)
        h.monotonic = 10
        h.boot = "boot-2"
        let afterReboot = try XCTUnwrap(h.environment.observedRules(FlintLimitRule.self)?.first)
        XCTAssertEqual(afterReboot.protection?.rebootedInPeriod, true)
        XCTAssertNotNil(afterReboot.protection?.queuedChange)

        // Advance 14h05m monotonically (wall = Dec 29 08:05Z, timeline = Dec 29 00:05Z >= queue.window.end).
        h.advance(14 * 3600 + 300)
        XCTAssertTrue(arbiter.applyQueued(FlintLimitRule.self))

        let afterQueued = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        XCTAssertEqual(afterQueued.thresholdMinutes, 30, "Queued edit must apply cleanly")
        XCTAssertNil(afterQueued.protection?.queuedChange)
        XCTAssertEqual(afterQueued.protection?.rebootedInPeriod, true,
                       "B4-P2-3: applyQueued must preserve rebootedInPeriod so post-reboot realignment still runs")

        // Finish Day 2 monotonically (23h55m -> Dec 30 08:00Z): PostRebootRealign MUST start!
        h.advance(23 * 3600 + 55 * 60)
        let monitor = FlintRuleMonitor(environment: h.environment)
        _ = monitor.handle(.end, activity: afterQueued.activityName)

        let bridgeRule = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        let realign = try XCTUnwrap(bridgeRule.protection?.postRebootRealign,
                                    "B4-P2-3: post-reboot realignment bridge must start after Day 2 completes")
        let expectedMidnight = ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z")!
        XCTAssertEqual(realign.targetMidnight, expectedMidnight)

        // Complete the bridge (40h -> Jan 1 00:00Z): repeating 00:00->23:59:59 carrier MUST be restored!
        h.advance(40 * 3600)
        _ = monitor.handle(.end, activity: bridgeRule.activityName)

        let restored = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        XCTAssertNil(restored.protection?.postRebootRealign)
        XCTAssertFalse(restored.protection?.rebootedInPeriod ?? true)
        XCTAssertTrue(restored.registration(clock: h.clock).schedule.repeats,
                      "B4-P2-3: repeating 00:00->23:59:59 carrier must be restored after queued edit + bridge")
    }

    // MARK: - Batch 4 v3 Blocker Regressions (B4V2-P1-1, B4V2-P1-2, B4V2-P2-1, P3)

    private func makeDefaultsBackedGuardEnvironment(
        for h: RuleHarness,
        ledgerDirName: String = "ledger-defaults-backed"
    ) throws -> (env: FlintRuleReloadEnvironment, store: FlintGroupStore) {
        let ledger = FlintProtectionLedger(
            directory: h.directory.appendingPathComponent(ledgerDirName),
            clock: h.clock,
            initializedMarker: { h.defaults.object(forKey: FlintProtectionLedger.initializedMarkerKey) as? Date },
            setInitializedMarker: { h.defaults.set($0, forKey: FlintProtectionLedger.initializedMarkerKey) },
            migrate: { state, now in state.importLegacyPass(.absent, at: now) }
        )
        _ = try ledger.read().get()
        var env = h.environment
        env.ledger = { ledger }
        let store = FlintGroupStore(projectionDefaults: h.defaults)
        XCTAssertTrue(store.isProtectionStateReadable(),
                      "B4V2-P1-1: defaults-backed initialized ledger must make FlintGroupStore.isProtectionStateReadable() true")
        return (env, store)
    }

    /// B4V2-P2-1: `+100µs` / `-200µs` wall-vs-monotonic jitter during `PostRebootRealign` must
    /// snap `displayed.end` back to `realign.targetMidnight` (`00:00:00`) so `reload()` performs
    /// 0 re-registrations and `FlintRemovalGuard` stays `.observed` and `.deny`.
    func testB4V2_P2_1_PostRebootRealignWallMonotonicJitterDoesNotChurnOrStallRemovalGuard() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let day1At10 = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
        h.now = day1At10
        h.monotonic = 1_000
        h.boot = "boot-1"

        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken("b4v2-p2-1-jitter")]

        let hcConsentID = UUID()
        let allFiniteConsentID = UUID()
        var rule = FlintLimitRule(
            id: "lim-b4v2-jitter", name: "Jitter Limit", thresholdMinutes: 15,
            selection: selection, breakLevel: .hardcore,
            protection: .init(timeZoneID: "UTC")
        )
        rule.protection?.removalGuard = true
        rule.protection?.hardcoreGeneration = hcConsentID
        rule.protection?.allFiniteGuard = allFiniteConsentID
        let installed = h.install(rule)
        h.center.held[.init(installed.activityName)] = installed.registration(clock: h.clock)

        // 8h reboot -> Dec 28 18:00:00Z (boot-2, mono=10).
        h.now = day1At10.addingTimeInterval(8 * 3600)
        h.monotonic = 10
        h.boot = "boot-2"
        let afterReboot = try XCTUnwrap(h.environment.observedRules(FlintLimitRule.self)?.first)
        h.center.held[.init(afterReboot.activityName)] = afterReboot.registration(clock: h.clock)

        // 14h05m monotonic uptime -> Dec 29 08:05:00Z (PostRebootRealign bridge starts -> Dec 31 00:00:00Z).
        h.advance(14 * 3600 + 300)
        let hcPref = FlintRemovalGuardPreference.Store(defaults: h.defaults, key: FlintRemovalGuardPreference.key)
        try hcPref.save(.init(enabled: true, disclosedAt: day1At10, disclosureVersion: 1, consentID: hcConsentID))
        let allFinitePref = FlintRemovalGuardPreference.Store(defaults: h.defaults, key: FlintRemovalGuardPreference.allActiveBlocksKey)
        try allFinitePref.save(.init(enabled: true, disclosedAt: day1At10, disclosureVersion: 1, consentID: allFiniteConsentID))

        let (guardEnv, sessionStore) = try makeDefaultsBackedGuardEnvironment(for: h)
        let controller = FlintLimitsController(environment: guardEnv)
        controller.reload()

        let atBridgeStart = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        let initialSchedule = try XCTUnwrap(h.center.held[.init(atBridgeStart.activityName)]?.schedule)
        XCTAssertEqual(initialSchedule.intervalEnd.hour, 0)
        XCTAssertEqual(initialSchedule.intervalEnd.minute, 0)
        XCTAssertEqual(initialSchedule.intervalEnd.second, 0)
        let startsAfterBridgeInit = h.center.starts.count

        // +100µs positive wall-vs-monotonic jitter at T+14m: must NOT round intervalEnd up to 00:00:01!
        h.now = h.now.addingTimeInterval(14 * 60 + 0.0001)
        h.monotonic += 14 * 60
        controller.reload()
        XCTAssertEqual(h.center.starts.count, startsAfterBridgeInit,
                       "B4V2-P2-1: +100us wall-vs-monotonic jitter must cause 0 re-registrations")
        let schedPlus100 = try XCTUnwrap(h.center.held[.init(atBridgeStart.activityName)]?.schedule)
        XCTAssertEqual(schedPlus100.intervalEnd.second, 0)
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(schedPlus100, initialSchedule))

        let ownersPlus100 = try XCTUnwrap(FlintRemovalGuardInventory.load(
            environment: guardEnv, store: sessionStore, clock: h.clock
        ))
        XCTAssertEqual(ownersPlus100.count, 1)
        XCTAssertEqual(ownersPlus100.first?.registration, .observed,
                       "B4V2-P2-1: +100us jitter must keep Removal Guard .observed (not .pendingRepair)")
        XCTAssertEqual(FlintRemovalGuard.decide(owners: ownersPlus100, clock: h.clock), .deny,
                       "B4V2-P2-1: +100us jitter must keep FlintRemovalGuard.decide == .deny")

        // Oscillate to -200µs negative wall-vs-monotonic jitter at T+15m: must still stay 00:00:00 with 0 re-registrations.
        h.now = h.now.addingTimeInterval(60 - 0.0003)
        h.monotonic += 60
        controller.reload()
        XCTAssertEqual(h.center.starts.count, startsAfterBridgeInit,
                       "B4V2-P2-1: -200us wall-vs-monotonic jitter oscillation must cause 0 re-registrations")
        let schedMinus200 = try XCTUnwrap(h.center.held[.init(atBridgeStart.activityName)]?.schedule)
        XCTAssertEqual(schedMinus200.intervalEnd.second, 0)
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(schedMinus200, initialSchedule))

        let ownersMinus200 = try XCTUnwrap(FlintRemovalGuardInventory.load(
            environment: guardEnv, store: sessionStore, clock: h.clock
        ))
        XCTAssertEqual(ownersMinus200.first?.registration, .observed,
                       "B4V2-P2-1: -200us jitter must keep Removal Guard .observed")
        XCTAssertEqual(FlintRemovalGuard.decide(owners: ownersMinus200, clock: h.clock), .deny,
                       "B4V2-P2-1: -200us jitter must keep FlintRemovalGuard.decide == .deny")
    }

    /// B4V2-P1-2: `-10h` and `-48h` backward wall jumps during `PostRebootRealign` must shift
    /// `[intervalStart, intervalEnd]` once in lockstep and perform 0 extra re-registrations across
    /// subsequent `FlintLimitsController.reload()` calls.
    func testB4V2_P1_2_PostRebootRealignBackwardWallJumpKeepsBridgeWindowImmutable() throws {
        for jumpHours in [10.0, 48.0] {
            let h = try RuleHarness(); defer { h.clean() }
            let day1At10 = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
            h.now = day1At10
            h.monotonic = 1_000
            h.boot = "boot-1"

            var selection = FamilyActivitySelection()
            selection.applicationTokens = [try fictionalRuleToken("b4v2-p1-2-back-\(Int(jumpHours))")]
            let installed = h.install(FlintLimitRule(
                id: "lim-b4v2-back-\(Int(jumpHours))", name: "Back Jump Limit", thresholdMinutes: 15,
                selection: selection, breakLevel: .hardcore,
                protection: .init(timeZoneID: "UTC")
            ))
            h.center.held[.init(installed.activityName)] = installed.registration(clock: h.clock)

            // 8h reboot -> Dec 28 18:00:00Z (boot-2, mono=10), then 14h05m -> Dec 29 08:05:00Z.
            h.now = day1At10.addingTimeInterval(8 * 3600)
            h.monotonic = 10
            h.boot = "boot-2"
            let afterReboot = try XCTUnwrap(h.environment.observedRules(FlintLimitRule.self)?.first)
            h.center.held[.init(afterReboot.activityName)] = afterReboot.registration(clock: h.clock)
            h.advance(14 * 3600 + 300)

            let controller = FlintLimitsController(environment: h.environment)
            controller.reload()
            let bridgeRule = try XCTUnwrap(h.load(FlintLimitRule.self).first)
            XCTAssertNotNil(bridgeRule.protection?.postRebootRealign?.bridgeStart)

            // Backward wall jump (-10h or -48h) on same boot with elapsed == 0 (< 1).
            h.now = h.now.addingTimeInterval(-jumpHours * 3600)
            controller.reload()

            let afterJumpSchedule = try XCTUnwrap(h.center.held[.init(bridgeRule.activityName)]?.schedule)
            let startAfterJump = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: afterJumpSchedule.intervalStart))
            let endAfterJump = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: afterJumpSchedule.intervalEnd))
            XCTAssertLessThanOrEqual(
                startAfterJump, h.now,
                "B4V2-P1-2 (-\(Int(jumpHours))h): intervalStart must not sit in the future after backward wall jump"
            )
            XCTAssertEqual(
                endAfterJump.timeIntervalSince(startAfterJump),
                39 * 3600 + 55 * 60,
                accuracy: 1.0,
                "B4V2-P1-2 (-\(Int(jumpHours))h): [start, end] must shift in lockstep preserving exact bridge span"
            )
            let startsAfterJump = h.center.starts.count

            // Subsequent reloads at +14m and +28m MUST perform 0 extra re-registrations!
            h.advance(14 * 60)
            controller.reload()
            XCTAssertEqual(
                h.center.starts.count, startsAfterJump,
                "B4V2-P1-2 (-\(Int(jumpHours))h): +14m reload after backward jump must cause 0 extra re-registrations"
            )
            let sched14 = try XCTUnwrap(h.center.held[.init(bridgeRule.activityName)]?.schedule)
            XCTAssertTrue(FlintActivityDefinition.schedulesMatch(sched14, afterJumpSchedule))

            h.advance(14 * 60)
            controller.reload()
            XCTAssertEqual(
                h.center.starts.count, startsAfterJump,
                "B4V2-P1-2 (-\(Int(jumpHours))h): +28m reload after backward jump must cause 0 extra re-registrations"
            )
            let sched28 = try XCTUnwrap(h.center.held[.init(bridgeRule.activityName)]?.schedule)
            XCTAssertTrue(FlintActivityDefinition.schedulesMatch(sched28, afterJumpSchedule))
        }
    }

    /// B4V2-P1-2: Legacy persisted `PostRebootRealign` (`bridgeStart == nil`) must backfill
    /// `bridgeStart` once on first observation (including `elapsed < 1`) and stay stable with 0
    /// extra re-registrations on subsequent `reload()` calls.
    func testB4V2_P1_2_LegacyNilBridgeStartBackfillsOnceAndStaysStable() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let day1At10 = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
        h.now = day1At10
        h.monotonic = 1_000
        h.boot = "boot-1"

        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken("b4v2-p1-2-legacy")]
        let installed = h.install(FlintLimitRule(
            id: "lim-b4v2-legacy", name: "Legacy Realign Limit", thresholdMinutes: 15,
            selection: selection, breakLevel: .hardcore,
            protection: .init(timeZoneID: "UTC")
        ))
        h.center.held[.init(installed.activityName)] = installed.registration(clock: h.clock)

        // Enter PostRebootRealign at Dec 29 08:05:00Z.
        h.now = day1At10.addingTimeInterval(8 * 3600)
        h.monotonic = 10
        h.boot = "boot-2"
        let afterReboot = try XCTUnwrap(h.environment.observedRules(FlintLimitRule.self)?.first)
        h.center.held[.init(afterReboot.activityName)] = afterReboot.registration(clock: h.clock)
        h.advance(14 * 3600 + 300)

        let controller = FlintLimitsController(environment: h.environment)
        controller.reload()

        // Simulate a legacy v1 record decoded without `bridgeStart` (bridgeStart == nil).
        var legacyRule = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        var legacyRealign = try XCTUnwrap(legacyRule.protection?.postRebootRealign)
        let expectedBridgeStart = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: h.now)
        legacyRealign.bridgeStart = nil
        legacyRule.protection?.postRebootRealign = legacyRealign
        XCTAssertTrue(FlintDesiredRules.save([legacyRule], key: FlintLimitRule.domain, to: h.defaults))
        XCTAssertNil(try XCTUnwrap(h.load(FlintLimitRule.self).first).protection?.postRebootRealign?.bridgeStart)

        // First reload with elapsed == 0 (< 1) must backfill & persist bridgeStart once.
        controller.reload()
        let backfilled = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        XCTAssertEqual(
            backfilled.protection?.postRebootRealign?.bridgeStart,
            expectedBridgeStart,
            "B4V2-P1-2: legacy nil bridgeStart must be backfilled and persisted on first observe (even when elapsed < 1)"
        )
        let scheduleAfterBackfill = try XCTUnwrap(h.center.held[.init(backfilled.activityName)]?.schedule)
        let startsAfterBackfill = h.center.starts.count

        // Subsequent reloads at +14m and +28m MUST perform 0 extra re-registrations.
        h.advance(14 * 60)
        controller.reload()
        XCTAssertEqual(h.center.starts.count, startsAfterBackfill,
                       "B4V2-P1-2: +14m reload after legacy backfill must perform 0 extra re-registrations")
        let sched14 = try XCTUnwrap(h.center.held[.init(backfilled.activityName)]?.schedule)
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(sched14, scheduleAfterBackfill))

        h.advance(14 * 60)
        controller.reload()
        XCTAssertEqual(h.center.starts.count, startsAfterBackfill,
                       "B4V2-P1-2: +28m reload after legacy backfill must perform 0 extra re-registrations")
        let sched28 = try XCTUnwrap(h.center.held[.init(backfilled.activityName)]?.schedule)
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(sched28, scheduleAfterBackfill))
    }

    /// B4V2-P1-1 + P3: Verify Removal Guard ordinary `26h` cap, invalid `postRebootHoldRemaining`
    /// rejection, `48h59m30s` Fall-Back DST bridge acceptance, `>52h` fail-closed bound, and
    /// non-daily-limit `postRebootHoldRemaining > 0` fail-closed tightening.
    func testB4V2_P1_1_And_P3_RemovalGuardPostRebootHoldBoundsDSTAndNonDailyFailClosed() throws {
        let baseWall = ISO8601DateFormatter().date(from: "2026-12-29T08:05:00Z")!
        let baseMono: TimeInterval = 5_000
        let baseClock = FlintClock(
            now: { baseWall },
            monotonic: { baseMono },
            bootSessionID: { "boot-1" },
            calendar: { self.makeCalendar(.gregorian, tzID: "UTC") }
        )

        func makeOwner(
            kind: FlintCauseState.Kind,
            remaining: TimeInterval,
            holdRemaining: TimeInterval,
            nowWall: Date = baseWall,
            nowMono: TimeInterval = baseMono
        ) -> FlintRemovalGuardOwner {
            let endWall = nowWall.addingTimeInterval(remaining)
            let cause = FlintCauseState(
                causeID: "owner-\(kind.rawValue)",
                occurrenceID: "occ-1",
                revision: 1,
                kind: kind,
                tier: .hardcore,
                isActive: true,
                end: endWall
            )
            return FlintRemovalGuardOwner(
                cause: cause,
                registration: .observed,
                removalGuard: true,
                logicalEnd: .init(wall: endWall, monotonic: nowMono + remaining, bootID: "boot-1"),
                timeKnown: true,
                passRecovered: false,
                allFiniteGuard: UUID(),
                hardcoreGeneration: UUID(),
                postRebootHoldRemaining: holdRemaining
            )
        }

        // 1. Ordinary 26h cap strictly preserved when postRebootHoldRemaining == 0.
        let ordinaryAt26h = makeOwner(kind: .timeLimit, remaining: 26 * 3600, holdRemaining: 0)
        XCTAssertEqual(FlintRemovalGuard.decide(owners: [ordinaryAt26h], clock: baseClock), .deny)

        let ordinaryOver26h = makeOwner(kind: .timeLimit, remaining: 26 * 3600 + 1, holdRemaining: 0)
        XCTAssertEqual(FlintRemovalGuard.decide(owners: [ordinaryOver26h], clock: baseClock), .keep,
                       "B4V2-P1-1: ordinary owner with 26h + 1s remaining must fail closed (.keep)")
        XCTAssertEqual(
            FlintRemovalGuard.decidePreferenceChange(to: false, owners: [ordinaryOver26h], clock: baseClock),
            .deny(.stateUnavailable)
        )

        // 2. Invalid postRebootHoldRemaining (-1, .nan, .infinity, -.infinity, 26h + 1s) fail closed.
        let invalidHolds: [TimeInterval] = [-1, .nan, .infinity, -.infinity, 26 * 3600 + 1]
        for badHold in invalidHolds {
            for kind in [FlintCauseState.Kind.timeLimit, .openLimit] {
                let badOwner = makeOwner(kind: kind, remaining: 3_600, holdRemaining: badHold)
                XCTAssertEqual(
                    FlintRemovalGuard.decide(owners: [badOwner], clock: baseClock), .keep,
                    "B4V2-P1-1: invalid postRebootHoldRemaining (\(badHold)) on \(kind) must fail closed"
                )
                XCTAssertEqual(
                    FlintRemovalGuard.decidePreferenceChange(to: false, owners: [badOwner], clock: baseClock),
                    .deny(.stateUnavailable),
                    "B4V2-P1-1: invalid postRebootHoldRemaining (\(badHold)) preference change must fail closed"
                )
            }
        }

        // 3. 48h59m30s Fall-Back DST bridge (America/New_York: 2026-10-31 00:00:30 EDT -> 2026-11-02 00:00:00 EST).
        let nycCal = makeCalendar(.gregorian, tzID: "America/New_York")
        let dstStart = ISO8601DateFormatter().date(from: "2026-10-31T04:00:30Z")! // 2026-10-31 00:00:30 EDT
        let dstTarget = ISO8601DateFormatter().date(from: "2026-11-02T05:00:00Z")! // 2026-11-02 00:00:00 EST
        let dstSpan = dstTarget.timeIntervalSince(dstStart) // 48h59m30s = 176,370s (23h59m30s hold + 25h DST bridge day)
        XCTAssertEqual(dstSpan, 48 * 3600 + 59 * 60 + 30, accuracy: 0.001)
        let dstHold: TimeInterval = 23 * 3600 + 59 * 60 + 30
        let dstClock = FlintClock(
            now: { dstStart },
            monotonic: { baseMono },
            bootSessionID: { "boot-1" },
            calendar: { nycCal }
        )
        for kind in [FlintCauseState.Kind.timeLimit, .openLimit] {
            let dstOwner = makeOwner(kind: kind, remaining: dstSpan, holdRemaining: dstHold, nowWall: dstStart, nowMono: baseMono)
            XCTAssertEqual(FlintRemovalGuard.decide(owners: [dstOwner], clock: dstClock), .deny,
                           "B4V2-P1-1: 48h59m30s Fall-Back DST bridge on \(kind) must stay .deny")
            if case let .deferUntil(deferredUntil) = FlintRemovalGuard.decidePreferenceChange(
                to: false, owners: [dstOwner], clock: dstClock, scope: .allFiniteActiveBlocks
            ) {
                XCTAssertEqual(deferredUntil.timeIntervalSince(dstTarget), 0, accuracy: 1.0)
            } else {
                XCTFail("B4V2-P1-1: expected .deferUntil(dstTarget) for 48h59m30s Fall-Back DST bridge on \(kind)")
            }
        }

        // > 52h even with max 26h hold fails closed.
        let over52h = makeOwner(kind: .timeLimit, remaining: 52 * 3600 + 1, holdRemaining: 26 * 3600)
        XCTAssertEqual(FlintRemovalGuard.decide(owners: [over52h], clock: baseClock), .keep,
                       "B4V2-P1-1: >52h remaining even with 26h hold must fail closed")
        XCTAssertEqual(
            FlintRemovalGuard.decidePreferenceChange(to: false, owners: [over52h], clock: baseClock),
            .deny(.stateUnavailable)
        )

        // 4. P3 tightening: non-daily-limit owners with postRebootHoldRemaining > 0 must fail closed.
        let nonDailyKinds: [FlintCauseState.Kind] = [.session, .pomodoro, .recurringSchedule, .oneShotSchedule, .sleep]
        for nonDaily in nonDailyKinds {
            let invalidNonDaily = makeOwner(kind: nonDaily, remaining: 3_600, holdRemaining: 3_600)
            XCTAssertEqual(
                FlintRemovalGuard.decide(owners: [invalidNonDaily], clock: baseClock), .keep,
                "P3: non-daily-limit owner (\(nonDaily)) with postRebootHoldRemaining > 0 must fail closed"
            )
            XCTAssertEqual(
                FlintRemovalGuard.decidePreferenceChange(to: false, owners: [invalidNonDaily], clock: baseClock),
                .deny(.stateUnavailable),
                "P3: non-daily-limit owner (\(nonDaily)) with postRebootHoldRemaining > 0 must deny preference change"
            )
        }
        for dailyKind in [FlintCauseState.Kind.timeLimit, .openLimit] {
            let validDaily = makeOwner(kind: dailyKind, remaining: 3_600, holdRemaining: 3_600)
            XCTAssertEqual(
                FlintRemovalGuard.decide(owners: [validDaily], clock: baseClock), .deny,
                "P3: daily-limit owner (\(dailyKind)) with valid postRebootHoldRemaining > 0 must stay .deny"
            )
        }
    }
}
