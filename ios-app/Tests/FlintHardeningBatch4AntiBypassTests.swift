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

            // 1. Usage Cooldown & Delayed Block schedule builder
            let cdSchedule = FlintUsageCooldownRegistration.deviceActivitySchedule(for: cooldownSpec, calendar: cal)
            XCTAssertEqual(cdSchedule.intervalStart.calendar?.identifier, .gregorian, "Calendar \(calID) must normalize to Gregorian")
            XCTAssertEqual(cdSchedule.intervalEnd.calendar?.identifier, .gregorian, "Calendar \(calID) must normalize to Gregorian")
            XCTAssertEqual(cdSchedule.intervalStart.timeZone?.identifier, cal.timeZone.identifier)
            XCTAssertEqual(cdSchedule.intervalEnd.timeZone?.identifier, cal.timeZone.identifier)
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

            // 2. Instagram one-shot schedule builder
            let igSchedule = InstagramRegistration.deviceActivitySchedule(for: igMonitor, calendar: cal)
            XCTAssertEqual(igSchedule.intervalStart.calendar?.identifier, .gregorian, "Instagram \(calID) must normalize to Gregorian")
            XCTAssertEqual(igSchedule.intervalEnd.calendar?.identifier, .gregorian, "Instagram \(calID) must normalize to Gregorian")
            XCTAssertEqual(igSchedule.intervalStart.timeZone?.identifier, cal.timeZone.identifier)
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
}
