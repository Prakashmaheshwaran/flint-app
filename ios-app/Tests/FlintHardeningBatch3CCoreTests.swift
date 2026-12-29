import XCTest
@testable import FlintCore
#if canImport(DeviceActivity)
import DeviceActivity
#endif

/// Regression tests for Hardening Batch 3C Part 1 (Disjoint Core Protection):
/// - D1: `FlintOpenCreditCarrierPlan` explicit Gregorian calendar + GMT timezone across non-Gregorian locales.
/// - D1 Sibling: `FlintGatedRule.registration(clock:)` `absoluteWindow` and
///   `FlintUsageCooldownRegistration.deviceActivitySchedule` `.datedOneShot` explicit `.calendar`.
/// - D2: `FlintOrdinaryBreakService.reconcile(activity:callback:)` pre-lock `endSlack` wait
///   outside `transition` + under-lock `remaining == 0` re-verification + no 2nd 15m carrier.
final class FlintHardeningBatch3CCoreTests: XCTestCase {
    private typealias Target = FlintBreakScope.Target
    private let appA = Target(kind: .application, token: Data("AppA".utf8))
    private let appB = Target(kind: .application, token: Data("AppB".utf8))

    private var directory: URL!
    private var marker: Date?
    private var wall = Date(timeIntervalSince1970: 1_800_000_000)
    private var mono: Double = 1000
    private var boot: String? = "boot-3c-1"
    private var carriers: Set<String> = []
    private var registerCount = 0
    private var stopped: [String] = []
    private var applied: Set<Target> = []
    private var transitionHeld = false
    private var waitCalls: [(duration: TimeInterval, heldLock: Bool)] = []
    private var advanceClockInWait = true

    private func resetFixture() {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-batch-3c-core-\(UUID().uuidString)")
        marker = nil
        wall = Date(timeIntervalSince1970: 1_800_000_000)
        mono = 1000
        boot = "boot-3c-1"
        carriers = []
        registerCount = 0
        stopped = []
        applied = []
        transitionHeld = false
        waitCalls = []
        advanceClockInWait = true
    }

    override func setUp() {
        super.setUp()
        resetFixture()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private var clock: FlintClock {
        .init(
            now: { self.wall },
            monotonic: { self.mono },
            bootSessionID: { self.boot },
            calendar: { Calendar(identifier: .gregorian) }
        )
    }

    private var ledger: FlintProtectionLedger {
        .init(
            directory: directory,
            clock: clock,
            initializedMarker: { self.marker },
            setInitializedMarker: { self.marker = $0 }
        )
    }

    private func makeService() -> FlintOrdinaryBreakService {
        FlintOrdinaryBreakService(
            ledger: ledger,
            clock: clock,
            transition: { body in
                XCTAssertFalse(self.transitionHeld, "transition lock must not be re-entered")
                self.transitionHeld = true
                defer { self.transitionHeld = false }
                body()
                return true
            },
            context: { state, _ in
                let contributor = FlintBreakContributor(
                    cause: .init(
                        causeID: "session",
                        occurrenceID: "occ-session",
                        revision: 0,
                        kind: .session,
                        tier: .easy,
                        isActive: true
                    ),
                    selection: .blockList(.init(targets: [self.appA, self.appB])),
                    logicalEnd: .init(
                        wall: self.wall.addingTimeInterval(10_000 - self.mono),
                        monotonic: 10_000,
                        bootID: self.boot
                    ),
                    timeKnown: true,
                    harder: state.harder["session"] ?? .init()
                )
                return .init(owners: [.init(contributor, storeName: "store-session")])
            },
            register: { record, _ in
                XCTAssertTrue(self.transitionHeld, "carrier registration must happen inside transition lock")
                self.registerCount += 1
                self.carriers.insert(record.activityName)
            },
            registered: { self.carriers.contains($0) },
            stop: {
                self.carriers.remove($0)
                self.stopped.append($0)
            },
            apply: { records, context, now in
                XCTAssertTrue(self.transitionHeld, "shield application must happen inside transition lock")
                self.applied = records.reduce(into: []) {
                    $0.formUnion(context?.authorizedTargets(for: $1, at: now) ?? [])
                }
            },
            wait: { duration in
                self.waitCalls.append((duration: duration, heldLock: self.transitionHeld))
                XCTAssertFalse(self.transitionHeld, "endSlack wait must happen outside transition lock")
                if self.advanceClockInWait {
                    self.advance(duration)
                }
            }
        )
    }

    private func advance(_ seconds: Double) {
        mono += seconds
        wall.addTimeInterval(seconds)
    }

    private func startEasyBreak(service: FlintOrdinaryBreakService) throws -> FlintOrdinaryGrantState.Record {
        let scope = FlintBreakScope(targets: [appA])
        guard case let .confirmation(request) = service.request(scope: scope) else {
            XCTFail("Expected immediate easy break confirmation")
            throw FlintOrdinaryBreakError.unavailable
        }
        guard case let .active(record, _) = service.confirm(request) else {
            XCTFail("Expected active ordinary break record")
            throw FlintOrdinaryBreakError.unavailable
        }
        return record
    }

    private func lastReceipt() throws -> FlintOrdinaryGrantState.Receipt {
        let state = try ledger.peek().get()
        let raw = try XCTUnwrap(state.ordinaryGrants?.receipts.last)
        return try FlintProtectionLedger.makeDecoder().decode(FlintOrdinaryGrantState.Receipt.self, from: raw)
    }

    // MARK: - D1: FlintOpenCreditCarrierPlan explicit Gregorian calendar + GMT timezone

    func testD1CarrierPlanSetsGregorianCalendarAndGMTTimeZoneAcrossMidnight() throws {
        let utcMidnightCrossing = Date(timeIntervalSince1970: 1_767_225_300.25) // 2025-12-31T23:55:00.25Z
        let gmt = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        for remaining in [1.0, 120.0, 300.0] {
            let plan = FlintOpenCreditCarrierPlan(start: utcMidnightCrossing, remaining: remaining)
            XCTAssertEqual(plan.intervalStart.calendar?.identifier, .gregorian)
            XCTAssertEqual(plan.intervalEnd.calendar?.identifier, .gregorian)
            XCTAssertEqual(plan.intervalStart.timeZone, gmt)
            XCTAssertEqual(plan.intervalEnd.timeZone, gmt)
            XCTAssertEqual(plan.warningTime.second, 900 - Int(remaining.rounded(.up)))

            let startDate = try XCTUnwrap(plan.intervalStart.date)
            let endDate = try XCTUnwrap(plan.intervalEnd.date)
            XCTAssertEqual(startDate.timeIntervalSince1970, utcMidnightCrossing.timeIntervalSince1970.rounded(.up), accuracy: 0.001)
            XCTAssertEqual(endDate.timeIntervalSince(startDate), 900, accuracy: 0.001)
        }
    }

    #if canImport(DeviceActivity)
    func testD1CarrierPlanDeviceActivityScheduleNextIntervalResolves900sAcrossCalendars() throws {
        // Use a future UTC timestamp so DeviceActivitySchedule.nextInterval resolves deterministically.
        let futureStart = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded(.up))
        let plan = FlintOpenCreditCarrierPlan(start: futureStart, remaining: 300)
        let schedule = DeviceActivitySchedule(
            intervalStart: plan.intervalStart,
            intervalEnd: plan.intervalEnd,
            repeats: false,
            warningTime: plan.warningTime
        )

        let next = try XCTUnwrap(schedule.nextInterval)
        XCTAssertEqual(next.start.timeIntervalSince1970, futureStart.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(next.duration, 900, accuracy: 0.001)

        // Verify explicit calendar embedding survives round-tripping across all 4 calendar identifiers
        // (Gregorian, Buddhist, Japanese, Islamic) without shifting eras/centuries.
        let identifiers: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .islamicUmmAlQura]
        for identifier in identifiers {
            var localizedCal = Calendar(identifier: identifier)
            localizedCal.timeZone = TimeZone(secondsFromGMT: 0)!
            var startCopy = plan.intervalStart
            var endCopy = plan.intervalEnd
            XCTAssertEqual(startCopy.calendar?.identifier, .gregorian)
            XCTAssertEqual(endCopy.calendar?.identifier, .gregorian)
            // Even when resolved independently alongside a non-Gregorian calendar instance,
            // DateComponents.date honors its embedded Gregorian calendar.
            let startInstant = try XCTUnwrap(startCopy.date)
            let endInstant = try XCTUnwrap(endCopy.date)
            XCTAssertEqual(endInstant.timeIntervalSince(startInstant), 900, accuracy: 0.001)
            XCTAssertEqual(startInstant.timeIntervalSince1970, futureStart.timeIntervalSince1970, accuracy: 0.001)

            // Contrast with a schedule whose components are generated in the non-Gregorian calendar
            // and also tag `.calendar` explicitly: nextInterval must still resolve to exact 900s.
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            startCopy = localizedCal.dateComponents(fields, from: futureStart)
            endCopy = localizedCal.dateComponents(fields, from: futureStart.addingTimeInterval(900))
            startCopy.calendar = localizedCal
            endCopy.calendar = localizedCal
            startCopy.timeZone = localizedCal.timeZone
            endCopy.timeZone = localizedCal.timeZone
            let localizedSchedule = DeviceActivitySchedule(
                intervalStart: startCopy,
                intervalEnd: endCopy,
                repeats: false,
                warningTime: plan.warningTime
            )
            let localizedNext = try XCTUnwrap(localizedSchedule.nextInterval, "Expected nextInterval for \(identifier)")
            XCTAssertEqual(localizedNext.duration, 900, accuracy: 0.001)
            XCTAssertEqual(localizedNext.start.timeIntervalSince1970, futureStart.timeIntervalSince1970, accuracy: 0.001)
        }
    }

    #if canImport(DeviceActivity) && canImport(FamilyControls) && canImport(ManagedSettings)
    // MARK: - D1 Sibling: FlintGatedRule absoluteWindow & FlintUsageCooldownRegistration datedOneShot

    func testD1SiblingGatedRuleAbsoluteWindowSetsRuleCalendarAndResolvesSafely() throws {
        let futureStart = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 7200).rounded(.up))
        let futureEnd = futureStart.addingTimeInterval(1800)
        let rule = FlintScheduleRule(
            id: "oneshot-cal",
            name: "One-Shot",
            schedule: FlintSchedule(startHour: 9, startMinute: 0, endHour: 9, endMinute: 30),
            breakLevel: .harder,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "America/New_York"),
            oneShot: FlintRuleWindow(start: futureStart, end: futureEnd)
        )

        let calendars: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .islamicUmmAlQura]
        for identifier in calendars {
            var deviceCalendar = Calendar(identifier: identifier)
            deviceCalendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
            let testClock = FlintClock(
                now: { futureStart.addingTimeInterval(-3600) },
                monotonic: { 1000 },
                bootSessionID: { "boot-1" },
                calendar: { deviceCalendar }
            )
            let reg = rule.registration(clock: testClock)
            XCTAssertFalse(reg.schedule.repeats)
            XCTAssertEqual(reg.schedule.intervalStart.calendar, rule.ruleCalendar)
            XCTAssertEqual(reg.schedule.intervalEnd.calendar, rule.ruleCalendar)
            XCTAssertEqual(reg.schedule.intervalStart.calendar?.identifier, .gregorian)
            XCTAssertEqual(reg.schedule.intervalEnd.calendar?.identifier, .gregorian)
            XCTAssertEqual(reg.schedule.intervalStart.timeZone, rule.zone)
            XCTAssertEqual(reg.schedule.intervalEnd.timeZone, rule.zone)

            let startDate = try XCTUnwrap(reg.schedule.intervalStart.date)
            let endDate = try XCTUnwrap(reg.schedule.intervalEnd.date)
            XCTAssertEqual(startDate.timeIntervalSince1970, futureStart.timeIntervalSince1970, accuracy: 0.001)
            XCTAssertEqual(endDate.timeIntervalSince1970, futureEnd.timeIntervalSince1970, accuracy: 0.001)

            let next = try XCTUnwrap(reg.schedule.nextInterval, "Expected nextInterval for \(identifier)")
            XCTAssertEqual(next.start.timeIntervalSince1970, futureStart.timeIntervalSince1970, accuracy: 0.001)
            XCTAssertEqual(next.end.timeIntervalSince1970, futureEnd.timeIntervalSince1970, accuracy: 0.001)
        }
    }

    func testD1SiblingUsageCooldownDatedOneShotSetsExplicitCalendar() throws {
        let futureStart = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 7200).rounded(.up))
        let futureEnd = futureStart.addingTimeInterval(1800)
        let spec = FlintUsageCooldownRegistration.MonitorSpec(
            name: "flint.cooldown.test.cal",
            schedule: .datedOneShot(start: futureStart, end: futureEnd, warningMinutes: nil)
        )

        let calendars: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .islamicUmmAlQura]
        for identifier in calendars {
            var cal = Calendar(identifier: identifier)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            let schedule = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: cal)
            XCTAssertFalse(schedule.repeats)
            XCTAssertEqual(schedule.intervalStart.calendar?.identifier, .gregorian)
            XCTAssertEqual(schedule.intervalEnd.calendar?.identifier, .gregorian)
            XCTAssertEqual(schedule.intervalStart.timeZone, cal.timeZone)
            XCTAssertEqual(schedule.intervalEnd.timeZone, cal.timeZone)

            let next = try XCTUnwrap(schedule.nextInterval, "Expected nextInterval for \(identifier)")
            XCTAssertEqual(next.start.timeIntervalSince1970, futureStart.timeIntervalSince1970, accuracy: 0.001)
            XCTAssertEqual(next.end.timeIntervalSince1970, futureEnd.timeIntervalSince1970, accuracy: 0.001)
        }
    }
    #endif
    #endif

    // MARK: - D2: FlintOrdinaryBreakService pre-lock endSlack wait

    func testD2EarlyWarningWithinEndSlackWaitsOutsideLockAndFinishesWithoutRearming() throws {
        for earlyRemaining in [0.5, 1.0] {
            resetFixture()
            let service = makeService()
            let record = try startEasyBreak(service: service)
            XCTAssertEqual(registerCount, 1)
            XCTAssertEqual(applied, [appA])

            advance(300.0 - earlyRemaining)
            XCTAssertTrue(service.reconcile(activity: record.activityName, callback: .warning))

            XCTAssertEqual(waitCalls.count, 1, "Expected one pre-lock wait for remaining=\(earlyRemaining)")
            XCTAssertEqual(waitCalls[0].duration, earlyRemaining, accuracy: 0.0001)
            XCTAssertFalse(waitCalls[0].heldLock, "wait must run outside transition lock")
            XCTAssertEqual(registerCount, 1, "Must NOT re-arm a 2nd 15-minute carrier")
            XCTAssertTrue(applied.isEmpty, "Break must finish and re-shield cleanly")
            XCTAssertEqual(try lastReceipt().reason, .deadline)
            XCTAssertEqual(try ledger.peek().get().ordinaryGrants?.records.isEmpty, true)
            XCTAssertTrue(stopped.contains(record.activityName))
        }
    }

    func testD2EarlyEndWithinEndSlackWaitsOutsideLockAndFinishesWithoutRearming() throws {
        for earlyRemaining in [0.5, 1.0] {
            resetFixture()
            let service = makeService()
            let record = try startEasyBreak(service: service)
            XCTAssertEqual(registerCount, 1)

            advance(300.0 - earlyRemaining)
            XCTAssertTrue(service.reconcile(activity: record.activityName, callback: .end))

            XCTAssertEqual(waitCalls.count, 1, "Expected one pre-lock wait for remaining=\(earlyRemaining)")
            XCTAssertEqual(waitCalls[0].duration, earlyRemaining, accuracy: 0.0001)
            XCTAssertFalse(waitCalls[0].heldLock, "wait must run outside transition lock")
            XCTAssertEqual(registerCount, 1, "Must NOT re-arm a 2nd 15-minute carrier")
            XCTAssertTrue(applied.isEmpty, "Break must finish and re-shield cleanly")
            XCTAssertEqual(try lastReceipt().reason, .deadline)
            XCTAssertEqual(try ledger.peek().get().ordinaryGrants?.records.isEmpty, true)
            XCTAssertTrue(stopped.contains(record.activityName))
        }
    }

    func testD2EarlyCallbackBeyondEndSlackDoesNotWaitAndKeepsRepairBehavior() throws {
        for callback in [FlintOrdinaryBreakService.Callback.warning, .end] {
            resetFixture()
            let service = makeService()
            let record = try startEasyBreak(service: service)
            XCTAssertEqual(registerCount, 1)

            // 1.5s remaining (> FlintTimeIntegrity.endSlack == 1.0)
            advance(298.5)
            XCTAssertTrue(service.reconcile(activity: record.activityName, callback: callback))

            XCTAssertTrue(waitCalls.isEmpty, "remaining=1.5s (> endSlack) must NOT invoke wait")
            XCTAssertEqual(registerCount, 2, "Must keep repair re-registration behavior when > endSlack")
            XCTAssertEqual(applied, [appA], "Break must remain active when > endSlack")
            XCTAssertNil(try ledger.peek().get().ordinaryGrants?.records.first?.endReason)
        }
    }

    func testD2NonAdvancingClockDuringWaitRefusesEarlyEndUnderLock() throws {
        for earlyRemaining in [0.5, 1.0] {
            resetFixture()
            advanceClockInWait = false
            let service = makeService()
            let record = try startEasyBreak(service: service)
            XCTAssertEqual(registerCount, 1)

            advance(300.0 - earlyRemaining)
            XCTAssertTrue(service.reconcile(activity: record.activityName, callback: .warning))

            XCTAssertEqual(waitCalls.count, 1)
            XCTAssertEqual(waitCalls[0].duration, earlyRemaining, accuracy: 0.0001)
            XCTAssertFalse(waitCalls[0].heldLock)
            // Clock did not advance, so under-lock re-check sees remaining > 0 and refuses early end.
            XCTAssertEqual(applied, [appA], "Must never end break or re-shield before monotonic deadline")
            XCTAssertNil(try ledger.peek().get().ordinaryGrants?.records.first?.endReason)
            XCTAssertEqual(registerCount, 2, "When deadline is still unmet under lock, repair carrier re-arms")
        }
    }

    func testD2StartCallbackAndNilActivityDoNotWait() throws {
        let service = makeService()
        let record = try startEasyBreak(service: service)
        advance(299.5)

        XCTAssertTrue(service.reconcile(activity: record.activityName, callback: .start))
        XCTAssertTrue(service.reconcile(activity: nil, callback: .warning))
        XCTAssertTrue(service.reconcile())
        XCTAssertTrue(waitCalls.isEmpty)
        XCTAssertEqual(applied, [appA])
        XCTAssertNil(try ledger.peek().get().ordinaryGrants?.records.first?.endReason)
    }
}
