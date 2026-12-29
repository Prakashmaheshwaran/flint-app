import XCTest
import DeviceActivity
import FamilyControls
import ManagedSettings
@testable import Flint
@testable import FlintCore

/// Regression tests for Hardening Batch 6 Part 1:
///  - B6-P1-1: Delayed Block & Usage Cooldown `.datedOneShot` Gregorian UTC schedules across DST fall-back & 6 calendars.
///  - B6-P3-1: Short `<15m` re-anchored Delayed Block `warningTime` with `minute` + `second` precision.
///  - B6-P1-2: `FlintGatedRule` finite one-shot, discontinuity, and DST fall-back repeated-hour tail carriers in Gregorian UTC.
///  - B6-P1-3: Web Restrictions multi-`www.` normalization & subdomain/parent-domain overlap blocking in `removesBlock`.
///  - B6-P2-2: `FlintAppLock` post-reboot failed-write recovery for valid PIN while preserving brute-force escalation.
///  - B6-P3-2: `FlintDelayedBlockController.makeStatus` ordered `blockStart < blockEnd` after backward wall jumps.
///  - B6-P3-3 & B6-P2-1 (TZ): `SleepModeController.isWindowActive` DST `.last` parity, morning-only weekdays, and clock timezone.
///  - B6-P3-4 (Part 1): `LockedRecoveryState` surfaces `.unreadable` on `FlintSessionAuthority` projection gaps.
final class FlintHardeningBatch6Part1AntiBypassTests: XCTestCase {

    // MARK: - Helpers

    private static let sixCalendarIDs: [Calendar.Identifier] = [
        .gregorian,
        .buddhist,
        .japanese,
        .islamicUmmAlQura,
        .hebrew,
        .chinese,
    ]

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private func date(_ isoString: String) -> Date {
        Self.iso.date(from: isoString)!
    }

    private func makeCalendar(_ id: Calendar.Identifier, tzID: String = "America/New_York") -> Calendar {
        var cal = Calendar(identifier: id)
        cal.timeZone = TimeZone(identifier: tzID)!
        return cal
    }

    private func makeSelection(_ label: String) throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection()
        sel.applicationTokens = [try fictionalRuleToken(label)]
        return sel
    }

    private func makeSelectionData(_ label: String) throws -> Data {
        try JSONEncoder().encode(try makeSelection(label))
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

    // MARK: - B6-P1-1: Delayed Block & Usage Cooldown `.datedOneShot` Across DST Fall-Back & 6 Calendars

    func testB6P1_1_DatedOneShotResolvesExactInstantsAcrossDSTFallBackAndSixCalendars() throws {
        // America/New_York DST fall-back on 2027-11-07:
        //   01:00 EDT = 05:00Z, 01:30 EDT = 05:30Z, 01:50 EDT = 05:50Z, 01:55 EDT = 05:55Z
        //   01:00 EST = 06:00Z, 01:05 EST = 06:05Z, 01:10 EST = 06:10Z, 01:15 EST = 06:15Z, 01:30 EST = 06:30Z
        let cases: [(label: String, start: Date, end: Date, warning: DateComponents?)] = [
            ("60m 01:30 EDT -> 01:30 EST", date("2027-11-07T05:30:00Z"), date("2027-11-07T06:30:00Z"), nil),
            ("15m 01:50 EDT -> 01:05 EST", date("2027-11-07T05:50:00Z"), date("2027-11-07T06:05:00Z"), nil),
            ("5m padded 01:55 EDT -> 01:10 EST", date("2027-11-07T05:55:00Z"), date("2027-11-07T06:10:00Z"), DateComponents(minute: 10)),
            ("45m 01:30 EDT -> 01:15 EST", date("2027-11-07T05:30:00Z"), date("2027-11-07T06:15:00Z"), nil),
            ("120m 00:30 EDT -> 01:30 EST", date("2027-11-07T04:30:00Z"), date("2027-11-07T06:30:00Z"), nil),
        ]
        let gmt = TimeZone(secondsFromGMT: 0)!

        for calID in Self.sixCalendarIDs {
            let cal = makeCalendar(calID, tzID: "America/New_York")
            for item in cases {
                let spec = FlintUsageCooldownRegistration.MonitorSpec(
                    name: "flint.db.dst.\(calID)",
                    schedule: .datedOneShot(start: item.start, end: item.end, warningMinutes: item.warning?.minute),
                    warningTime: item.warning
                )
                let schedule = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
                XCTAssertFalse(schedule.repeats, "\(item.label) / \(calID)")
                XCTAssertEqual(schedule.intervalStart.calendar?.identifier, .gregorian, "\(item.label) / \(calID)")
                XCTAssertEqual(schedule.intervalEnd.calendar?.identifier, .gregorian, "\(item.label) / \(calID)")
                XCTAssertEqual(schedule.intervalStart.timeZone, gmt, "\(item.label) / \(calID)")
                XCTAssertEqual(schedule.intervalEnd.timeZone, gmt, "\(item.label) / \(calID)")

                let next = try XCTUnwrap(schedule.nextInterval, "Expected non-nil nextInterval for \(item.label) / \(calID)")
                XCTAssertEqual(next.start.timeIntervalSince1970, item.start.timeIntervalSince1970, accuracy: 0.001, "\(item.label) / \(calID)")
                XCTAssertEqual(next.end.timeIntervalSince1970, item.end.timeIntervalSince1970, accuracy: 0.001, "\(item.label) / \(calID)")

                let def = FlintActivityDefinition(schedule: schedule, events: [:])
                for (addEra, stripCal) in [(false, false), (true, false), (true, true), (false, true)] {
                    let readback = simulateOSReadback(schedule, addEra: addEra, stripCalendar: stripCal)
                    XCTAssertTrue(FlintActivityDefinition.schedulesMatch(readback, schedule), "\(item.label) / \(calID)")
                    XCTAssertTrue(def.matchesNative(schedule: readback, events: [:]), "\(item.label) / \(calID)")
                }
            }
        }
    }

    func testB6P1_1_DelayedBlockAndCooldownSpecsStayObservedInRemovalGuardAcrossFallBack() throws {
        let triggerAt = date("2027-11-07T05:27:00Z") // 01:27 EDT
        let nowInstant = FlintLedgerInstant(wall: triggerAt, monotonic: 10_000, bootID: "boot-dst")
        let selData = try makeSelectionData("dst-db")
        let hcGen = UUID()

        for calID in Self.sixCalendarIDs {
            let cal = makeCalendar(calID, tzID: "America/New_York")
            let clock = FlintClock(
                now: { triggerAt },
                monotonic: { 10_000 },
                bootSessionID: { "boot-dst" },
                calendar: { cal }
            )
            // 3m grace + 60m block -> 01:30 EDT (05:30Z) to 01:30 EST (06:30Z)
            var db = FlintDelayedBlock(
                scopeName: "Focus",
                selectionData: selData,
                graceMinutes: 3,
                blockMinutes: 60,
                now: nowInstant,
                calendar: cal
            )
            db.removalGuard = true
            db.hardcoreGeneration = hcGen

            let spec = try XCTUnwrap(FlintUsageCooldownRegistration.delayedBlockSpec(for: db, at: nowInstant))
            let sched = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
            let next = try XCTUnwrap(sched.nextInterval, "Delayed block must not collapse on \(calID)")
            XCTAssertEqual(next.start.timeIntervalSince1970, date("2027-11-07T05:30:00Z").timeIntervalSince1970, accuracy: 0.001)
            XCTAssertEqual(next.end.timeIntervalSince1970, date("2027-11-07T06:30:00Z").timeIntervalSince1970, accuracy: 0.001)

            var state = FlintLedgerState(initializedAt: triggerAt)
            state.importLegacyPass(.absent, at: nowInstant)
            state.delayedBlock = db
            let readback = simulateOSReadback(sched, addEra: true, stripCalendar: true)
            let owners = try XCTUnwrap(FlintRemovalGuardInventory.independentOwners(
                state,
                schedules: [db.activityName: readback],
                clock: clock
            ))
            XCTAssertEqual(owners.first?.registration, .observed, "Removal guard must stay .observed on \(calID)")
            XCTAssertEqual(FlintRemovalGuard.decide(owners: owners, clock: clock), .deny)
        }
    }

    // MARK: - B6-P3-1: Short `<15m` Re-Anchored Delayed Block `warningTime` With Minute + Second Precision

    func testB6P3_1_ShortReanchoredDelayedBlockPreservesMinuteAndSecondWarningTime() throws {
        let base = date("2027-11-07T12:00:00Z")
        let nowInstant = FlintLedgerInstant(wall: base, monotonic: 5_000, bootID: "boot-warn")
        let cal = makeCalendar(.gregorian, tzID: "America/New_York")
        let selData = try makeSelectionData("warn-db")

        func makeBlock(spanSeconds: TimeInterval) -> FlintDelayedBlock {
            var db = FlintDelayedBlock(
                scopeName: "Short",
                selectionData: selData,
                graceMinutes: 0,
                blockMinutes: 10,
                now: nowInstant,
                calendar: cal
            )
            db.blockStart = base
            db.blockEnd = base.addingTimeInterval(spanSeconds)
            return db
        }

        // 14m30s (870s) -> padded to 15m (900s), lead = 30s -> DateComponents(second: 30)
        do {
            let db = makeBlock(spanSeconds: 14 * 60 + 30)
            let spec = try XCTUnwrap(FlintUsageCooldownRegistration.delayedBlockSpec(for: db, at: nowInstant))
            XCTAssertEqual(spec.warningTime, DateComponents(second: 30))
            let sched = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
            XCTAssertEqual(sched.warningTime, DateComponents(second: 30))
            let normalizedReadback = DeviceActivitySchedule(
                intervalStart: sched.intervalStart,
                intervalEnd: sched.intervalEnd,
                repeats: false,
                warningTime: DateComponents(minute: 0, second: 30)
            )
            XCTAssertTrue(FlintActivityDefinition.schedulesMatch(normalizedReadback, sched))
        }

        // 13m15s (795s) -> lead = 105s -> DateComponents(minute: 1, second: 45)
        do {
            let db = makeBlock(spanSeconds: 13 * 60 + 15)
            let spec = try XCTUnwrap(FlintUsageCooldownRegistration.delayedBlockSpec(for: db, at: nowInstant))
            XCTAssertEqual(spec.warningTime, DateComponents(minute: 1, second: 45))
            let sched = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
            XCTAssertEqual(sched.warningTime, DateComponents(minute: 1, second: 45))
            if case let .datedOneShot(start, end, warningMinutes) = spec.schedule {
                XCTAssertEqual(end.timeIntervalSince(start), 900, accuracy: 0.001)
                XCTAssertEqual(warningMinutes, 1)
            } else {
                XCTFail("Expected datedOneShot")
            }
        }

        // 10m00s (600s) -> whole minutes -> DateComponents(minute: 5)
        do {
            let db = makeBlock(spanSeconds: 10 * 60)
            let spec = try XCTUnwrap(FlintUsageCooldownRegistration.delayedBlockSpec(for: db, at: nowInstant))
            XCTAssertEqual(spec.warningTime, DateComponents(minute: 5))
            let sched = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
            XCTAssertEqual(sched.warningTime, DateComponents(minute: 5))
        }

        // 14m59.5s (899.5s) -> rawLead = 0.5s -> floor = 0 -> nil (fail-closed, never fires early)
        do {
            let db = makeBlock(spanSeconds: 14 * 60 + 59.5)
            let spec = try XCTUnwrap(FlintUsageCooldownRegistration.delayedBlockSpec(for: db, at: nowInstant))
            XCTAssertNil(spec.warningTime)
            let sched = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
            XCTAssertNil(sched.warningTime)
        }
    }

    // MARK: - B6-P1-2: `FlintGatedRule` Finite One-Shot, Discontinuity & Fall-Back Tail Carriers in UTC

    func testB6P1_2_GatedRuleOneShotAndDiscontinuityCarriersUseUTCAndPreserveRepeatingSchedules() throws {
        let gmt = TimeZone(secondsFromGMT: 0)!
        let sel = try makeSelection("gated-dst")

        // 1. Finite one-shot schedules across DST fall-back
        let oneShotCases: [(String, Date, Date)] = [
            ("00:30 EDT -> 01:30 EST", date("2027-11-07T04:30:00Z"), date("2027-11-07T06:30:00Z")),
            ("01:30 EDT -> 01:30 EST", date("2027-11-07T05:30:00Z"), date("2027-11-07T06:30:00Z")),
        ]
        for calID in Self.sixCalendarIDs {
            let cal = makeCalendar(calID, tzID: "America/New_York")
            for (label, start, end) in oneShotCases {
                let rule = FlintScheduleRule(
                    id: "oneshot-dst",
                    name: "One-Shot DST",
                    schedule: FlintSchedule(startHour: 1, startMinute: 30, endHour: 1, endMinute: 30),
                    breakLevel: .hardcore,
                    selection: sel,
                    enabled: true,
                    protection: FlintRuleProtection(timeZoneID: "America/New_York"),
                    oneShot: FlintRuleWindow(start: start, end: end)
                )
                let clock = FlintClock(
                    now: { start.addingTimeInterval(-1800) },
                    monotonic: { 2_000 },
                    bootSessionID: { "boot-dst" },
                    calendar: { cal }
                )
                let reg = rule.registration(clock: clock)
                XCTAssertFalse(reg.schedule.repeats, "\(label) / \(calID)")
                XCTAssertEqual(reg.schedule.intervalStart.calendar?.identifier, .gregorian)
                XCTAssertEqual(reg.schedule.intervalEnd.calendar?.identifier, .gregorian)
                XCTAssertEqual(reg.schedule.intervalStart.timeZone, gmt)
                XCTAssertEqual(reg.schedule.intervalEnd.timeZone, gmt)

                let next = try XCTUnwrap(reg.schedule.nextInterval, "Expected nextInterval for \(label) / \(calID)")
                XCTAssertEqual(next.start.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 0.001)
                XCTAssertEqual(next.end.timeIntervalSince1970, end.timeIntervalSince1970, accuracy: 0.001)

                let readback = simulateOSReadback(reg.schedule, addEra: true, stripCalendar: true)
                XCTAssertTrue(FlintActivityDefinition.schedulesMatch(readback, reg.schedule))
            }
        }

        // 2. Sleep Mode discontinuity carrier (`22:00 -> 01:30` after +10m wall jump on fall-back night)
        let nightStart = date("2027-11-07T02:00:00Z") // 2027-11-06 22:00 EDT
        let nightEnd = date("2027-11-07T06:30:00Z")   // 2027-11-07 01:30 EST
        var sleepRule = FlintScheduleRule(
            id: FlintSleepRulesController.nightID,
            name: "Sleep Mode",
            schedule: FlintSchedule(startHour: 22, startMinute: 0, endHour: 1, endMinute: 30),
            breakLevel: .hardcore,
            selection: sel,
            allowListMode: true,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "America/New_York")
        )
        let beforeJumpClock = FlintClock(
            now: { nightStart.addingTimeInterval(600) },
            monotonic: { 1_000 },
            bootSessionID: { "boot-sleep" },
            calendar: { self.makeCalendar(.gregorian, tzID: "America/New_York") }
        )
        FlintRuleOccurrenceClock.observe(&sleepRule, clock: beforeJumpClock)
        let sleepOccurrence = sleepRule.templateOccurrence(at: nightStart.addingTimeInterval(600))
        sleepRule.protection?.occurrence = sleepOccurrence

        // Before wall jump & before 01:30 EDT: stays repeating in local zone
        let repeatingReg = sleepRule.registration(clock: beforeJumpClock)
        XCTAssertTrue(repeatingReg.schedule.repeats)
        XCTAssertEqual(repeatingReg.schedule.intervalStart.timeZone?.identifier, "America/New_York")
        XCTAssertEqual(repeatingReg.schedule.intervalStart.hour, 22)
        XCTAssertEqual(repeatingReg.schedule.intervalEnd.hour, 1)
        XCTAssertEqual(repeatingReg.schedule.intervalEnd.minute, 30)

        // After +10m same-boot wall jump: discontinuity switches to finite Gregorian UTC carrier ending at 06:40Z (01:40 EST)
        let jumpedClock = FlintClock(
            now: { nightStart.addingTimeInterval(1_200) }, // +10m wall jump, 0 monotonic elapsed
            monotonic: { 1_000 },
            bootSessionID: { "boot-sleep" },
            calendar: { self.makeCalendar(.buddhist, tzID: "America/New_York") }
        )
        let discReg = sleepRule.registration(clock: jumpedClock)
        XCTAssertFalse(discReg.schedule.repeats)
        XCTAssertEqual(discReg.schedule.intervalStart.timeZone, gmt)
        XCTAssertEqual(discReg.schedule.intervalEnd.timeZone, gmt)
        let expectedShiftedEnd = nightEnd.addingTimeInterval(600) // 06:40:00Z
        let discNext = try XCTUnwrap(discReg.schedule.nextInterval)
        XCTAssertEqual(discNext.end.timeIntervalSince1970, expectedShiftedEnd.timeIntervalSince1970, accuracy: 0.001)

        // 3. Repeating Sleep Mode at 01:30 EDT (first repeated-hour end, no wall jump):
        // emits finite Gregorian UTC tail carrier ending at 01:30 EST (06:30Z), then restores repeating at 01:30 EST!
        let firstEndInstant = date("2027-11-07T05:30:00Z") // 01:30 EDT
        let atFirstEndClock = FlintClock(
            now: { firstEndInstant },
            monotonic: { 1_000 + firstEndInstant.timeIntervalSince(nightStart.addingTimeInterval(600)) },
            bootSessionID: { "boot-sleep" },
            calendar: { self.makeCalendar(.japanese, tzID: "America/New_York") }
        )
        let tailReg = sleepRule.registration(clock: atFirstEndClock)
        XCTAssertFalse(tailReg.schedule.repeats, "Must switch to finite UTC tail carrier at first repeated end")
        XCTAssertEqual(tailReg.schedule.intervalStart.timeZone, gmt)
        XCTAssertEqual(tailReg.schedule.intervalEnd.timeZone, gmt)
        let tailNext = try XCTUnwrap(tailReg.schedule.nextInterval)
        XCTAssertEqual(tailNext.end.timeIntervalSince1970, nightEnd.timeIntervalSince1970, accuracy: 0.001)

        let afterRealEndClock = FlintClock(
            now: { nightEnd }, // 01:30 EST (06:30Z)
            monotonic: { 1_000 + nightEnd.timeIntervalSince(nightStart.addingTimeInterval(600)) },
            bootSessionID: { "boot-sleep" },
            calendar: { self.makeCalendar(.japanese, tzID: "America/New_York") }
        )
        let restoredReg = sleepRule.registration(clock: afterRealEndClock)
        XCTAssertTrue(restoredReg.schedule.repeats, "Must restore repeating local schedule once repeated-hour tail ends")
        XCTAssertEqual(restoredReg.schedule.intervalStart.timeZone?.identifier, "America/New_York")
    }

    // MARK: - B6-P1-3: Web Restrictions Multi-`www.` Normalization & Overlap Guard

    func testB6P1_3_NormalizedDomainStripsRepeatedWWWAndPreservesTwoLabelWWWHost() {
        XCTAssertEqual(FlintWebRestrictions.normalizedDomain("https://www.www.reddit.com/r/all?x=1"), "reddit.com")
        XCTAssertEqual(FlintWebRestrictions.normalizedDomain("WWW.www.WWW.Reddit.com:443/path"), "reddit.com")
        XCTAssertEqual(FlintWebRestrictions.normalizedDomain("www.com"), "www.com")
        XCTAssertEqual(FlintWebRestrictions.normalizedDomain("www.www.com"), "www.com")
        XCTAssertNil(FlintWebRestrictions.normalizedDomain("www."))
    }

    func testB6P1_3_WebEditorBlocksSubdomainParentAndDoubleWWWExceptionsUnderHardcoreGuard() throws {
        let base = FlintWebRestrictions(
            enabled: true,
            filter: .limitAdult,
            blockedDomains: ["reddit.com"]
        )
        // Exact, subdomain, deep subdomain, double-www, and parent-domain cases
        var exactAllow = base; exactAllow.allowedDomains = ["reddit.com"]
        var subAllow = base; subAllow.allowedDomains = ["old.reddit.com"]
        var deepSubAllow = base; deepSubAllow.allowedDomains = ["m.old.reddit.com"]
        var doubleWwwAllow = base; doubleWwwAllow.allowedDomains = ["https://www.www.reddit.com/r/all"]
        var unrelatedAllow = base; unrelatedAllow.allowedDomains = ["extra.example"]
        var suffixCollisionAllow = base; suffixCollisionAllow.allowedDomains = ["notreddit.com"]

        XCTAssertTrue(FlintWebRestrictionEditor.removesBlock(from: base, to: exactAllow))
        XCTAssertTrue(FlintWebRestrictionEditor.removesBlock(from: base, to: subAllow))
        XCTAssertTrue(FlintWebRestrictionEditor.removesBlock(from: base, to: deepSubAllow))
        XCTAssertTrue(FlintWebRestrictionEditor.removesBlock(from: base, to: doubleWwwAllow))
        XCTAssertFalse(FlintWebRestrictionEditor.removesBlock(from: base, to: unrelatedAllow))
        XCTAssertFalse(FlintWebRestrictionEditor.removesBlock(from: base, to: suffixCollisionAllow))

        // Reverse direction: parent domain exception against blocked subdomain
        let subBlocked = FlintWebRestrictions(enabled: true, filter: .limitAdult, blockedDomains: ["old.reddit.com"])
        var parentAllow = subBlocked; parentAllow.allowedDomains = ["reddit.com"]
        XCTAssertTrue(FlintWebRestrictionEditor.removesBlock(from: subBlocked, to: parentAllow))

        // End-to-end save() with active Hardcore FlintLimitRule holding FlintRuleDeletionGuard
        let now = date("2027-06-01T12:00:00Z")
        let clock = FlintClock(
            now: { now },
            monotonic: { 500 },
            bootSessionID: { "boot-web" },
            calendar: { self.makeCalendar(.gregorian, tzID: "UTC") }
        )
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flint-b6-web-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var webLedgerMarker: Date? = nil
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: { webLedgerMarker },
            setInitializedMarker: { webLedgerMarker = $0 }
        )
        _ = ledger.transaction { state in
            state.importLegacyPass(.absent, at: FlintLedgerInstant(clock: clock))
        }

        let sel = try makeSelection("limit-web")
        var hardcoreLimit = FlintLimitRule(
            id: "lim-hc",
            name: "Daily Limit",
            thresholdMinutes: 15,
            selection: sel,
            breakLevel: .hardcore,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "UTC")
        )
        FlintRuleOccurrenceClock.observe(&hardcoreLimit, clock: clock)
        let limitOccurrence = hardcoreLimit.templateOccurrence(at: now)
        hardcoreLimit.protection?.occurrence = limitOccurrence

        var current = base
        var writes = 0
        let editor = FlintWebRestrictionEditor(
            load: { current },
            snapshot: { .init(session: nil, rules: [], limits: [hardcoreLimit], opens: []) },
            persist: { next in current = next; writes += 1; return true },
            ledger: { ledger },
            clock: clock
        )

        for (label, candidate) in [
            ("exact", exactAllow),
            ("subdomain", subAllow),
            ("deep-subdomain", deepSubAllow),
            ("double-www", doubleWwwAllow),
        ] {
            let outcome = editor.save(candidate, requestID: "req-\(label)")
            guard case .deletionBlocked = outcome else {
                XCTFail("Expected .deletionBlocked for \(label), got \(outcome)")
                continue
            }
        }
        XCTAssertEqual(writes, 0, "Blocked exceptions must perform 0 writes")

        // Unrelated exception is NOT a block removal and commits cleanly
        XCTAssertEqual(editor.save(unrelatedAllow, requestID: "req-unrelated"), FlintWebRestrictionEditor.Outcome.saved)
        XCTAssertEqual(writes, 1)
    }

    // MARK: - B6-P2-2: App Lock PIN Post-Reboot Failed-Write Recovery

    private final class FaultDefaults: UserDefaults {
        var blockedWriteKeys: Set<String> = []
        var blockedRemoveKeys: Set<String> = []
        var writeAttempts: [String: Int] = [:]

        override func set(_ value: Any?, forKey defaultName: String) {
            writeAttempts[defaultName, default: 0] += 1
            if blockedWriteKeys.contains(defaultName) { return }
            super.set(value, forKey: defaultName)
        }

        override func removeObject(forKey defaultName: String) {
            if blockedRemoveKeys.contains(defaultName) { return }
            super.removeObject(forKey: defaultName)
        }
    }

    @MainActor
    func testB6P2_2_PostRebootFailedLockoutWriteRecoversForValidPINAndPreservesEscalationOnWrongPIN() throws {
        let suite = "FlintHardeningBatch6Part1.AppLock.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(FaultDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FlintGroupStore(projectionDefaults: defaults)

        var wall = date("2027-05-01T10:00:00Z")
        var mono: TimeInterval = 1_000
        var boot = "boot-1"
        let clock = FlintClock(
            now: { wall },
            monotonic: { mono },
            bootSessionID: { boot },
            calendar: { Calendar(identifier: .gregorian) }
        )

        // Setup PIN "1234" and trigger 5 failed attempts -> 30s lockout persisted on boot-1
        let lock1 = FlintAppLock(store: store, clock: clock)
        lock1.transition(to: .active)
        XCTAssertTrue(lock1.savePIN("1234"))
        lock1.transition(to: .background)
        lock1.transition(to: .active)
        for _ in 0..<4 {
            XCTAssertEqual(lock1.unlockResult(with: "0000"), FlintAppLock.AuthOutcome.wrongPIN)
        }
        XCTAssertEqual(lock1.unlockResult(with: "0000"), FlintAppLock.AuthOutcome.lockedOut)
        XCTAssertEqual(lock1.remainingLockout(), 30, accuracy: 0.1)

        // Reboot to boot-2 and simulate failing writes to flint.pin.lockout
        boot = "boot-2"
        mono = 100
        wall = wall.addingTimeInterval(600)
        defaults.blockedWriteKeys.insert("flint.pin.lockout")
        defaults.blockedRemoveKeys.insert("flint.pin.lockout")

        let lock2 = FlintAppLock(store: store, clock: clock)
        lock2.transition(to: .active)
        XCTAssertEqual(lock2.remainingLockout(), 30, accuracy: 0.1)
        XCTAssertTrue(lock2.state.lockoutReanchoredAfterReboot)

        // Serving the full 30s wait on boot-2 (35s elapsed), then reconciling:
        wall = wall.addingTimeInterval(35)
        mono += 35
        lock2.reconcileLockout()
        XCTAssertEqual(lock2.remainingLockout(), 0, accuracy: 0.001)

        // Valid PIN must SUCCEED (not re-arm an infinite 30s lockout!)
        XCTAssertEqual(lock2.unlockResult(with: "1234"), FlintAppLock.AuthOutcome.succeeded)
        XCTAssertFalse(lock2.isLocked)

        // Scenario B: Wrong PIN after serving the wait MUST still escalate to tier 6 (60s)!
        let suiteB = "FlintHardeningBatch6Part1.AppLockB.\(UUID().uuidString)"
        let defaultsB = try XCTUnwrap(FaultDefaults(suiteName: suiteB))
        defer { defaultsB.removePersistentDomain(forName: suiteB) }
        let storeB = FlintGroupStore(projectionDefaults: defaultsB)

        boot = "boot-1"
        mono = 1_000
        let lockB1 = FlintAppLock(store: storeB, clock: clock)
        lockB1.transition(to: .active)
        XCTAssertTrue(lockB1.savePIN("1234"))
        lockB1.transition(to: .background)
        lockB1.transition(to: .active)
        for _ in 0..<4 { _ = lockB1.unlockResult(with: "0000") }
        XCTAssertEqual(lockB1.unlockResult(with: "0000"), FlintAppLock.AuthOutcome.lockedOut)

        boot = "boot-2"
        mono = 100
        wall = wall.addingTimeInterval(600)
        defaultsB.blockedWriteKeys.insert("flint.pin.lockout")
        let lockB2 = FlintAppLock(store: storeB, clock: clock)
        lockB2.transition(to: .active)
        wall = wall.addingTimeInterval(35)
        mono += 35
        lockB2.reconcileLockout()
        XCTAssertEqual(lockB2.unlockResult(with: "9999"), FlintAppLock.AuthOutcome.lockedOut)
        XCTAssertEqual(lockB2.state.failedAttempts, 6)
        XCTAssertEqual(lockB2.remainingLockout(), 60, accuracy: 0.1)

        // Scenario C: Storage recovery during refresh retries persisting the cleared cooldown
        defaultsB.blockedWriteKeys.remove("flint.pin.lockout")
        wall = wall.addingTimeInterval(65)
        mono += 65
        lockB2.reconcileLockout()
        XCTAssertEqual(lockB2.remainingLockout(), 0, accuracy: 0.001)
        lockB2.refresh()
        XCTAssertEqual(lockB2.remainingLockout(), 0, accuracy: 0.001)
        XCTAssertEqual(lockB2.unlockResult(with: "1234"), FlintAppLock.AuthOutcome.succeeded)
    }

    // MARK: - B6-P3-2: Delayed Block Status After Backward Wall Jump

    func testB6P3_2_DelayedBlockMakeStatusPreservesOrderedBlockStartAfterBackwardWallJump() throws {
        var wall = date("2027-07-01T12:00:00Z")
        var mono: TimeInterval = 5_000
        let cal = makeCalendar(.gregorian, tzID: "UTC")
        let clock = FlintClock(
            now: { wall },
            monotonic: { mono },
            bootSessionID: { "boot-db-jump" },
            calendar: { cal }
        )
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flint-b6-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var dbLedgerMarker: Date? = nil
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: { dbLedgerMarker },
            setInitializedMarker: { dbLedgerMarker = $0 }
        )
        _ = ledger.transaction { state in
            state.importLegacyPass(.absent, at: FlintLedgerInstant(clock: clock))
        }

        let suite = "FlintHardeningBatch6Part1.DB.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var ruleEnv = FlintRuleReloadEnvironment.live
        ruleEnv.defaults = defaults
        ruleEnv.clock = clock
        ruleEnv.ledger = { ledger }

        var registered: Set<String> = []
        let env = FlintUsageEngineEnvironment(
            ledger: { ledger },
            clock: clock,
            rulesEnvironment: ruleEnv,
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { registered },
            hasMonitorEvent: { _, _ in true },
            ensureMonitor: { spec, _ in registered.insert(spec.name); return true },
            stopMonitors: { registered.subtract($0) },
            applyShield: { _, _ in true },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        let ctrl = FlintDelayedBlockController(environment: env)
        let sel = try makeSelection("db-backward")

        let triggered = try ctrl.trigger(scopeName: "Focus", selection: sel, graceMinutes: 3, blockMinutes: 20).get()
        guard case .started = triggered else { return XCTFail("Expected .started") }

        // Advance 3m into blocking phase and confirm shield
        wall = wall.addingTimeInterval(180)
        mono += 180
        _ = ctrl.reconcile(edge: .start)

        // Jump wall clock BACKWARD by 1 hour with 0 monotonic elapsed
        wall = wall.addingTimeInterval(-3_600)
        let status = try XCTUnwrap(ctrl.status())
        XCTAssertTrue(status.phase.isBlocking)
        XCTAssertGreaterThan(status.blockEnd, status.blockStart, "blockEnd must stay strictly after blockStart after backward wall jump")
        XCTAssertEqual(status.blockEnd.timeIntervalSince(status.blockStart), 20 * 60, accuracy: 1.0)

        let dialog = FlintDelayedBlockRunner.dialog(.alreadyActive(status), at: wall)
        XCTAssertTrue(dialog.contains("Blocking is active until"), "Shortcut dialog must preserve end time: \(dialog)")
    }

    // MARK: - B6-P3-3 & B6-P2-1 (Timezone): Sleep Mode DST Parity, Morning-Only Days, Clock TZ

    func testB6P3_3_SleepModeControllerIsWindowActiveMatchesFlintScheduleWindowAcrossFallBack() {
        let ny = makeCalendar(.gregorian, tzID: "America/New_York")
        // 00:00 -> 01:30 on DST fall-back Sunday 2027-11-07:
        //   01:45 EDT = 05:45Z (still active under `.last` policy until 01:30 EST = 06:30Z!)
        //   01:30 EST = 06:30Z (inactive)
        let schedule = FlintSchedule(daysOfWeek: [1], startHour: 0, startMinute: 0, endHour: 1, endMinute: 30)
        let at0145EDT = date("2027-11-07T05:45:00Z")
        let at0130EST = date("2027-11-07T06:30:00Z")

        XCTAssertTrue(FlintScheduleWindow.resolve(schedule, at: at0145EDT, calendar: ny)?.current != nil)
        XCTAssertTrue(SleepModeController.isWindowActive(schedule, at: at0145EDT, calendar: ny))
        XCTAssertFalse(SleepModeController.isWindowActive(schedule, at: at0130EST, calendar: ny))
    }

    func testB6P3_3_And_B6P2_1_SleepMorningOnlyDaysNotShiftedAndNewRulesUseClockTimeZone() throws {
        // 1. SleepModeController.morningWindow: sleepAssist == .off keeps daysOfWeek unshifted
        let morningOnlyConfig = FlintSleepConfig(
            enabled: true,
            schedule: FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
            sleepAssist: .off,
            morningAssist: .fullAssist,
            morningAssistMinutes: 60
        )
        let morningOnlyWindow = try XCTUnwrap(SleepModeController.morningWindow(for: morningOnlyConfig))
        XCTAssertEqual(morningOnlyWindow.daysOfWeek, [2, 3, 4, 5, 6], "Morning-only must not shift weekdays by +1")

        // When sleepAssist != .off and bedtime crosses midnight, morning days still shift by +1
        var nightAndMorning = morningOnlyConfig
        nightAndMorning.sleepAssist = .windDown
        let shiftedMorningWindow = try XCTUnwrap(SleepModeController.morningWindow(for: nightAndMorning))
        XCTAssertEqual(shiftedMorningWindow.daysOfWeek, [3, 4, 5, 6, 7])

        // 2. FlintSleepRulesController persists morning-only days unshifted AND pins env.clock timezone
        let h = try RuleHarness(); defer { h.clean() }
        h.now = date("2027-04-05T12:00:00Z")
        let tokyoCal = makeCalendar(.gregorian, tzID: "Asia/Tokyo")
        var env = h.environment
        env.clock = FlintClock(
            now: { h.now },
            monotonic: { h.monotonic },
            bootSessionID: { h.boot },
            calendar: { tokyoCal }
        )
        env.validateSelection = { _, _ in nil }

        let groupID = "grp-allow"
        let group = FlintAppGroup(id: groupID, name: "Essentials", selection: try makeSelection("sleep-allow"))
        FlintGroupStore(projectionDefaults: h.defaults).saveAppGroups([group])

        let sleepCtrl = FlintSleepRulesController(environment: env)
        var draft = try XCTUnwrap(sleepCtrl.editorSnapshot()).config
        draft.enabled = true
        draft.schedule = morningOnlyConfig.schedule
        draft.sleepAssist = .off
        draft.morningAssist = .fullAssist
        draft.morningAssistMinutes = 60
        draft.allowGroupID = groupID
        let receipt = sleepCtrl.saveWithReceipt(draft, confirmation: nil, origin: .interactive)
        XCTAssertEqual(receipt.result, .applied)

        let savedSchedules = try XCTUnwrap(FlintDesiredRules.load(
            FlintScheduleRule.self,
            key: .schedules,
            from: h.defaults,
            at: h.now,
            migrating: false,
            recoveryDirectory: h.recoveryDirectory
        ))
        let morningRule = try XCTUnwrap(savedSchedules.first { $0.id == FlintSleepRulesController.morningID })
        XCTAssertEqual(morningRule.schedule.daysOfWeek, [2, 3, 4, 5, 6], "FlintSleepRulesController must keep morning-only weekdays unshifted")
        XCTAssertEqual(morningRule.protection?.timeZoneID, "Asia/Tokyo", "New Sleep rule must use env.clock timezone, not TimeZone.current")
    }

    // MARK: - B6-P3-4 Part 1: `LockedRecoveryState` Consults `FlintSessionAuthority.recordIsUnavailable`

    func testB6P3_4_LockedRecoveryStateSurfacesUnreadableOnSessionAuthorityProjectionGap() {
        let now = date("2027-08-01T14:00:00Z")
        let clock = FlintClock(
            now: { now },
            monotonic: { 2_000 },
            bootSessionID: { "boot-lock-rec" },
            calendar: { Calendar(identifier: .gregorian) }
        )
        let activeSession = FlintActiveSession(
            name: "Private Deep Work",
            startedAt: now.addingTimeInterval(-300),
            endsAt: now.addingTimeInterval(3_300),
            breakLevel: .hardcore,
            monitorName: "flint.session.0000000000000001",
            monotonicStart: 1_700,
            bootSessionID: "boot-lock-rec",
            plannedDuration: 3_600
        )

        var passRecord = FlintLedgerState.Pass()
        passRecord.usage = .neverUsed
        let passInstant = FlintLedgerInstant(clock: clock)
        passRecord.checkpoint = passInstant
        let passStatus = passRecord.status(at: passInstant, hasActiveCommitment: true)

        // 1. Live non-idle authority with missing UserDefaults projection (projection gap!) -> .unreadable
        var liveAuthority = FlintSessionAuthority(initializedAt: now)
        liveAuthority.revision = 1
        liveAuthority.tombstone = nil
        liveAuthority.latest = FlintSessionAuthority.Generation(
            revision: 1,
            session: activeSession,
            acceptedEnd: activeSession.endsAt,
            phase: .applied,
            selection: nil,
            source: .manual
        )
        let gapState = LockedRecoveryState.make(
            active: nil,
            hasRecord: false,
            pass: passStatus,
            authority: liveAuthority,
            authorityVersion: 1,
            now: now,
            clock: clock
        )
        XCTAssertEqual(gapState.running, LockedRecoveryState.Running.unreadable, "Projection gap must surface .unreadable, not .none")
        XCTAssertFalse(gapState.headline.contains("No active focus session"))
        XCTAssertFalse(gapState.headline.contains("Private Deep Work"))

        // 2. Installing generation -> .unreadable
        var installingAuthority = FlintSessionAuthority(initializedAt: now)
        installingAuthority.revision = 1
        installingAuthority.tombstone = nil
        installingAuthority.latest = FlintSessionAuthority.Generation(
            revision: 1,
            session: activeSession,
            acceptedEnd: activeSession.endsAt,
            phase: .installing,
            selection: nil,
            source: .manual
        )
        let installingState = LockedRecoveryState.make(
            active: activeSession,
            hasRecord: true,
            pass: passStatus,
            authority: installingAuthority,
            authorityVersion: 1,
            now: now,
            clock: clock
        )
        XCTAssertEqual(installingState.running, LockedRecoveryState.Running.unreadable)

        // 3. Unsupported authority version -> .unreadable
        let badVersionState = LockedRecoveryState.make(
            active: nil,
            hasRecord: false,
            pass: passStatus,
            authority: liveAuthority,
            authorityVersion: 99,
            now: now,
            clock: clock
        )
        XCTAssertEqual(badVersionState.running, LockedRecoveryState.Running.unreadable)

        // 4. Healthy idle authority with natural-end session record -> .none (no false unreadable)
        let endedSession = FlintActiveSession(
            id: activeSession.id,
            name: activeSession.name,
            startedAt: activeSession.startedAt,
            endsAt: activeSession.endsAt,
            breakLevel: activeSession.breakLevel,
            monitorName: activeSession.monitorName,
            monotonicStart: activeSession.monotonicStart,
            bootSessionID: activeSession.bootSessionID,
            plannedDuration: activeSession.plannedDuration,
            naturalEndObservedAt: now
        )
        var idleAuthority = FlintSessionAuthority(initializedAt: now)
        idleAuthority.revision = 2
        idleAuthority.latest = FlintSessionAuthority.Generation(
            revision: 1,
            session: endedSession,
            acceptedEnd: endedSession.endsAt,
            phase: .applied,
            selection: nil,
            source: .manual
        )
        idleAuthority.tombstone = FlintSessionAuthority.Tombstone(
            sessionID: endedSession.id,
            monitorName: endedSession.monitorName,
            generationRevision: 1,
            route: "completed",
            at: now
        )
        let idleState = LockedRecoveryState.make(
            active: endedSession,
            hasRecord: true,
            pass: passRecord.status(at: passInstant, hasActiveCommitment: false),
            authority: idleAuthority,
            authorityVersion: 1,
            now: now,
            clock: clock
        )
        XCTAssertEqual(idleState.running, LockedRecoveryState.Running.none)

        // 5. B6P1-P2-1: Corrupt/unreadable ledger (`authorityUnavailable == true`) with a non-nil
        // expired or live UserDefaults session MUST ALWAYS return `.unreadable` with zero leakage.
        let unavailableExpired = LockedRecoveryState.make(
            active: endedSession,
            hasRecord: true,
            pass: nil,
            authority: nil,
            authorityVersion: nil,
            authorityUnavailable: true,
            now: now,
            clock: clock
        )
        XCTAssertEqual(unavailableExpired.running, LockedRecoveryState.Running.unreadable)
        XCTAssertFalse(unavailableExpired.headline.contains("No active focus session"))
        XCTAssertFalse(unavailableExpired.headline.contains("Private Deep Work"))

        let unavailableLive = LockedRecoveryState.make(
            active: activeSession,
            hasRecord: true,
            pass: nil,
            authority: nil,
            authorityVersion: nil,
            authorityUnavailable: true,
            now: now,
            clock: clock
        )
        XCTAssertEqual(unavailableLive.running, LockedRecoveryState.Running.unreadable)
        XCTAssertFalse(unavailableLive.headline.contains("Hardcore"))
        XCTAssertFalse(unavailableLive.headline.contains("Private Deep Work"))

        let unavailableAbsent = LockedRecoveryState.make(
            active: nil,
            hasRecord: false,
            pass: nil,
            authority: nil,
            authorityVersion: nil,
            authorityUnavailable: true,
            now: now,
            clock: clock
        )
        XCTAssertEqual(unavailableAbsent.running, LockedRecoveryState.Running.unreadable)
    }

    // MARK: - B6P1-P1-1: Removal Guard Preserves `.keep` Across DST Fall-Back Tail Swap

    func testB6P1_P1_1_DSTFallBackTailKeepsAllFiniteGuardBeforeSwapDeniesAfterSwapAndRejectsForgedSchedule() throws {
        let nightStart = date("2027-11-07T02:00:00Z") // 2027-11-06 22:00 EDT
        let at0125EDT = date("2027-11-07T05:25:00Z")  // 65m remaining (before firstEnd 01:30 EDT)
        let at0135EDT = date("2027-11-07T05:35:00Z")  // 55m remaining (inside repeated-hour tail)
        let sel = try makeSelection("b6p1-p1-1-dst-tail")

        for calID in Self.sixCalendarIDs {
            let h = try RuleHarness(); defer { h.clean() }
            let cal = makeCalendar(calID, tzID: "America/New_York")
            h.now = nightStart.addingTimeInterval(600) // 22:10 EDT
            h.monotonic = 1_000
            h.boot = "boot-dst-rg"

            let makeClock: () -> FlintClock = {
                FlintClock(
                    now: { h.now },
                    monotonic: { h.monotonic },
                    bootSessionID: { h.boot },
                    calendar: { cal }
                )
            }

            let ledger = FlintProtectionLedger(
                directory: h.directory.appendingPathComponent("ledger-\(calID)"),
                clock: makeClock(),
                initializedMarker: { h.defaults.object(forKey: FlintProtectionLedger.initializedMarkerKey) as? Date },
                setInitializedMarker: { h.defaults.set($0, forKey: FlintProtectionLedger.initializedMarkerKey) },
                migrate: { state, now in state.importLegacyPass(.absent, at: now) }
            )
            _ = try ledger.read().get()
            let sessionStore = FlintGroupStore(projectionDefaults: h.defaults)

            let finiteConsent = UUID()
            var rule = FlintScheduleRule(
                id: "sched-dst-tail-\(calID)",
                name: "Night Focus",
                schedule: FlintSchedule(startHour: 22, startMinute: 0, endHour: 1, endMinute: 30),
                breakLevel: .harder,
                selection: sel,
                enabled: true,
                protection: FlintRuleProtection(timeZoneID: "America/New_York")
            )
            rule.protection?.allFiniteGuard = finiteConsent
            var installed = h.install(rule)
            FlintRuleOccurrenceClock.observe(&installed, clock: makeClock())
            XCTAssertTrue(FlintDesiredRules.save([installed], key: .schedules, to: h.defaults), "\(calID)")
            XCTAssertEqual(installed.protection?.timeAnchor?.deviceZoneID, "America/New_York", "\(calID)")
            let repeatingReg = installed.registration(clock: makeClock())
            XCTAssertTrue(repeatingReg.schedule.repeats, "Initial registration must be repeating on \(calID)")
            h.center.held[.init(installed.activityName)] = repeatingReg

            var env = h.environment
            env.clock = makeClock()
            env.ledger = { ledger }

            // 1. Baseline 01:25 EDT with live repeating schedule -> .observed, finiteWakeVerified == true -> .deny
            let dtTo0125 = at0125EDT.timeIntervalSince(h.now)
            h.advance(dtTo0125)
            env.clock = makeClock()
            let baselineOwners = try XCTUnwrap(FlintRemovalGuardInventory.load(
                environment: env,
                store: sessionStore,
                clock: env.clock
            ))
            XCTAssertEqual(baselineOwners.count, 1, "\(calID)")
            XCTAssertEqual(baselineOwners.first?.registration, .observed, "\(calID)")
            XCTAssertEqual(baselineOwners.first?.finiteWakeVerified, true, "\(calID)")
            XCTAssertEqual(FlintRemovalGuard.decide(owners: baselineOwners, clock: env.clock), .deny, "\(calID)")

            // 2. Pre-swap at 01:35 EDT with live repeating schedule -> .pendingRepair -> .keep (NEVER .release!)
            h.advance(at0135EDT.timeIntervalSince(h.now))
            env.clock = makeClock()
            XCTAssertTrue(installed.isInDSTFallBackTail(clock: env.clock), "\(calID)")
            let preSwapOwners = try XCTUnwrap(FlintRemovalGuardInventory.load(
                environment: env,
                store: sessionStore,
                clock: env.clock
            ))
            XCTAssertEqual(preSwapOwners.count, 1, "\(calID)")
            XCTAssertEqual(preSwapOwners.first?.registration, .pendingRepair, "Pre-swap repeating schedule must be .pendingRepair on \(calID)")
            XCTAssertEqual(FlintRemovalGuard.decide(owners: preSwapOwners, clock: env.clock), .keep, "Pre-swap tail must .keep (never .release) on \(calID)")

            // 3. Forged/unmatched repeating schedule at 01:35 EDT (wrong end hour 00:30) -> failedWakes -> .release
            let forgedSchedule = DeviceActivitySchedule(
                intervalStart: DateComponents(timeZone: TimeZone(identifier: "America/New_York"), hour: 22, minute: 0),
                intervalEnd: DateComponents(timeZone: TimeZone(identifier: "America/New_York"), hour: 0, minute: 30),
                repeats: true
            )
            h.center.held[.init(installed.activityName)] = FlintActivityRegistration(
                name: installed.activityName,
                schedule: forgedSchedule
            )
            let forgedOwners = try XCTUnwrap(FlintRemovalGuardInventory.load(
                environment: env,
                store: sessionStore,
                clock: env.clock
            ))
            XCTAssertEqual(forgedOwners.first?.registration, .observed, "\(calID)")
            XCTAssertEqual(forgedOwners.first?.finiteWakeVerified, false, "Forged schedule must fail wake verification on \(calID)")
            XCTAssertEqual(FlintRemovalGuard.decide(owners: forgedOwners, clock: env.clock), .release, "Forged schedule must not retain guard on \(calID)")

            // 4. Post-swap UTC tail carrier installed (with simulated OS readback) -> .observed, finiteWakeVerified == true -> .deny
            let utcTailReg = installed.registration(clock: env.clock)
            XCTAssertFalse(utcTailReg.schedule.repeats, "Expected finite UTC tail carrier at 01:35 EDT on \(calID)")
            h.center.held[.init(installed.activityName)] = FlintActivityRegistration(
                name: installed.activityName,
                schedule: simulateOSReadback(utcTailReg.schedule, addEra: true, stripCalendar: true)
            )
            let postSwapOwners = try XCTUnwrap(FlintRemovalGuardInventory.load(
                environment: env,
                store: sessionStore,
                clock: env.clock
            ))
            XCTAssertEqual(postSwapOwners.first?.registration, .observed, "\(calID)")
            XCTAssertEqual(postSwapOwners.first?.finiteWakeVerified, true, "\(calID)")
            XCTAssertEqual(FlintRemovalGuard.decide(owners: postSwapOwners, clock: env.clock), .deny, "Post-swap UTC tail carrier must .deny on \(calID)")
        }
    }

    // MARK: - B6P1-P3-1: Benign `<= 5s` Positive Wall Drift at `firstEnd` Switches to UTC Tail Carrier

    func testB6P1_P3_1_BenignPositiveWallDriftAtFirstEndSwitchesToUTCTailCarrierAcrossSixCalendars() throws {
        let nightStart = date("2027-11-07T02:00:00Z") // 2027-11-06 22:00 EDT
        let observeAt = nightStart.addingTimeInterval(600) // 22:10 EDT (02:10Z)
        let firstEnd = date("2027-11-07T05:30:00Z")   // 01:30:00 EDT
        let nightEnd = date("2027-11-07T06:30:00Z")   // 01:30:00 EST
        let gmt = TimeZone(secondsFromGMT: 0)!
        let sel = try makeSelection("b6p1-p3-1-drift")

        for calID in Self.sixCalendarIDs {
            let cal = makeCalendar(calID, tzID: "America/New_York")
            var rule = FlintScheduleRule(
                id: "sched-drift-\(calID)",
                name: "Night Drift",
                schedule: FlintSchedule(startHour: 22, startMinute: 0, endHour: 1, endMinute: 30),
                breakLevel: .hardcore,
                selection: sel,
                enabled: true,
                protection: FlintRuleProtection(timeZoneID: "America/New_York")
            )
            let initClock = FlintClock(
                now: { observeAt },
                monotonic: { 1_000 },
                bootSessionID: { "boot-drift" },
                calendar: { cal }
            )
            FlintRuleOccurrenceClock.observe(&rule, clock: initClock)
            let observedOcc = rule.templateOccurrence(at: observeAt)
            rule.protection?.occurrence = observedOcc

            // Wall is 01:30:00 EDT (05:30:00Z), monotonic elapsed puts timeline at 05:29:57Z (+3s benign wall drift <= 5s).
            let monotonicElapsed = firstEnd.timeIntervalSince(observeAt) - 3
            let driftedClock = FlintClock(
                now: { firstEnd },
                monotonic: { 1_000 + monotonicElapsed },
                bootSessionID: { "boot-drift" },
                calendar: { cal }
            )
            XCTAssertFalse(FlintRuleOccurrenceClock.hasDiscontinuity(for: rule, clock: driftedClock), "+3s drift must remain below discontinuity threshold on \(calID)")
            XCTAssertTrue(rule.isInDSTFallBackTail(clock: driftedClock), "+3s drift at 01:30:00 EDT must enter DST fall-back tail on \(calID)")

            let reg = rule.registration(clock: driftedClock)
            XCTAssertFalse(reg.schedule.repeats, "+3s drift at firstEnd must emit finite UTC tail carrier on \(calID)")
            XCTAssertEqual(reg.schedule.intervalStart.timeZone, gmt, "\(calID)")
            XCTAssertEqual(reg.schedule.intervalEnd.timeZone, gmt, "\(calID)")
            let next = try XCTUnwrap(reg.schedule.nextInterval, "\(calID)")
            XCTAssertEqual(next.end.timeIntervalSince1970, nightEnd.timeIntervalSince1970, accuracy: 0.001, "\(calID)")
        }
    }
}
