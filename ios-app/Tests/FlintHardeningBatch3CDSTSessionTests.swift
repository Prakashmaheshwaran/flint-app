import CryptoKit
import FamilyControls
import ManagedSettings
import XCTest
@testable import FlintCore
#if canImport(DeviceActivity)
import DeviceActivity
#endif

/// Regression tests for Hardening Batch 3C Part 2A:
/// - D3(a): Fall-back repeated-hour sessions, Pomodoro rests, short padded sessions, and
///   repeated-hour ends never emit `intervalStart == intervalEnd` or wrap 23h late/early.
/// - D3(b): Spring-forward `> 23h 59m` wall-clock spans are rejected in `startBlockNow`
///   (regular + Pomodoro) via shared calendar/DST cap math, and handled safely via explicit
///   Gregorian UTC dates in `rearm` (timezone switch into spring-forward) without weakening
///   Hardcore or breaking `FlintActivityDefinition` wake matching.
/// - Non-Gregorian calendar safety (Buddhist, Japanese, Islamic) for explicit UTC DST carriers.
/// - Open Credit D2 siblings: `FlintOpenCreditService.reconcile` pre-lock `endSlack` wait
///   strictly outside `transition` (`heldLock == false`), under-lock `remaining <= 0`
///   re-evaluation, and `FlintOpenCredit.makeCarrierPlan` using injected `clock.now()`.
final class FlintHardeningBatch3CDSTSessionTests: XCTestCase {
    private var directory: URL!
    private var defaultsSuite: String!
    private var defaults: UserDefaults!
    private var marker: Date?
    private var clock: DSTFakeClock!
    private var store: DSTFakeStore!
    private var shield: DSTFakeShield!
    private var registrar: DSTFakeRegistrar!

    // Open Credit D2 fixture state
    private let creditAppPayload = Data(#"["open-credit-d2-app"]"#.utf8)
    private var creditAppKey: String {
        SHA256.hash(data: creditAppPayload).map { String(format: "%02x", $0) }.joined()
    }
    private var creditRegistrations: [String: TimeInterval] = [:]
    private var creditRegisterCalls = 0
    private var creditReleased: [String] = []
    private var creditShielded: [String] = []
    private var creditStopped: [String] = []
    private var creditTransitionHeld = false
    private var creditWaitCalls: [(duration: TimeInterval, heldLock: Bool)] = []
    private var advanceClockInCreditWait = true

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-batch-3c-d3-\(UUID().uuidString)", isDirectory: true)
        defaultsSuite = "flint.tests.batch3c.d3.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuite)!
        defaults.removePersistentDomain(forName: defaultsSuite)
        marker = nil
        clock = DSTFakeClock()
        store = DSTFakeStore()
        shield = DSTFakeShield()
        registrar = DSTFakeRegistrar()
        creditRegistrations = [:]
        creditRegisterCalls = 0
        creditReleased = []
        creditShielded = []
        creditStopped = []
        creditTransitionHeld = false
        creditWaitCalls = []
        advanceClockInCreditWait = true
    }

    override func tearDown() {
        if let defaultsSuite {
            defaults?.removePersistentDomain(forName: defaultsSuite)
        }
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        super.tearDown()
    }

    // MARK: - Helpers

    private func nyCalendar(identifier: Calendar.Identifier = .gregorian) throws -> Calendar {
        var cal = Calendar(identifier: identifier)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        return cal
    }

    private func makeController() -> FlintSessionController {
        let dir = self.directory!
        let defaultsRef = self.defaults!
        let storeRef = self.store!
        let flintClock = clock.flintClock
        var env = FlintSessionEnvironment(
            store: { storeRef },
            shield: shield,
            webRestrictions: DSTNoWebRestrictions(),
            registrar: registrar,
            isAuthorized: { true },
            clock: flintClock,
            healthDefaults: { defaultsRef },
            ledger: { [unowned self] in
                FlintProtectionLedger(
                    directory: dir,
                    clock: flintClock,
                    initializedMarker: { self.marker },
                    setInitializedMarker: { self.marker = $0 },
                    migrate: { $0.importLegacyPass(.absent, at: $1) }
                )
            },
            publishStatus: {},
            transitionLock: { FlintSessionTransitionLock(directory: dir, timeout: 0.15) },
            monitorLockTimeout: 1,
            wait: { [unowned self] in self.clock.advance($0) },
            reconcileEmergencyPass: { true },
            prepareNewSession: { _ in .success(()) },
            recoveryGate: { .enforcing },
            captureRemovalGuard: { false },
            removalGuardOffPending: { false },
            reconcileRemovalGuard: {}
        )
        env.requiresTransitionLock = false
        return FlintSessionController(environment: env)
    }

    private func selection(apps: [String]) throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection(includeEntireCategory: false)
        sel.applicationTokens = try Set(apps.map { name in
            let data = try JSONSerialization.data(
                withJSONObject: ["data": Data(name.utf8).base64EncodedString()]
            )
            return try JSONDecoder().decode(ApplicationToken.self, from: data)
        })
        return sel
    }

    private func makeOpenCreditService() -> FlintOpenCreditService {
        let dir = self.directory!
        let flintClock = clock.flintClock
        let targetKey = creditAppKey
        let caps = ["open-a": 3]
        let fingerprints = ["open-a": "fp-open-a"]
        let scopes = ["open-a": "scope-open-a"]
        let activities = ["open-a": "flint.openLimit.open-a.r1"]
        let restoration = FlintOpenCreditRestoration(
            kind: .application,
            encodedToken: creditAppPayload,
            storeNames: ["flintO.open-a"]
        )
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: flintClock,
            lockTimeout: 5,
            initializedMarker: { self.marker },
            setInitializedMarker: { self.marker = $0 },
            migrate: { state, at in
                state.importLegacyOpenCredits(
                    .absent,
                    targetKeys: [targetKey],
                    established: false,
                    at: at,
                    calendar: self.clock.calendar
                )
            }
        )
        return FlintOpenCreditService(
            ledger: ledger,
            clock: flintClock,
            context: {
                FlintOpenCreditContext(
                    coveringCaps: caps,
                    targetKeys: [targetKey],
                    blockedBy: nil,
                    restoration: restoration,
                    fingerprints: fingerprints,
                    scopes: scopes,
                    activities: activities
                )
            },
            register: { grant, remaining in
                XCTAssertTrue(self.creditTransitionHeld, "open credit register must run inside transition lock")
                self.creditRegisterCalls += 1
                self.creditRegistrations[grant.activityName] = remaining
            },
            registered: { self.creditRegistrations[$0] != nil },
            release: { grant in
                XCTAssertTrue(self.creditTransitionHeld, "open credit release must run inside transition lock")
                self.creditReleased.append(grant.targetKey)
            },
            reshield: { grant in
                XCTAssertTrue(self.creditTransitionHeld, "open credit reshield must run inside transition lock")
                self.creditShielded.append(grant.targetKey)
            },
            stop: { name in
                self.creditRegistrations[name] = nil
                self.creditStopped.append(name)
            },
            transition: { body in
                XCTAssertFalse(self.creditTransitionHeld, "transition lock must not be re-entered")
                self.creditTransitionHeld = true
                defer { self.creditTransitionHeld = false }
                body()
                return true
            },
            authorized: { grant in
                grant.authorizes(
                    caps: caps,
                    fingerprints: fingerprints,
                    scopes: scopes,
                    activities: activities
                )
            },
            recoveryGate: { .enforcing },
            wait: { duration in
                self.creditWaitCalls.append((duration: duration, heldLock: self.creditTransitionHeld))
                XCTAssertFalse(self.creditTransitionHeld, "open credit endSlack wait must happen outside transition lock")
                if self.advanceClockInCreditWait {
                    self.clock.advance(duration)
                }
            }
        )
    }

    // MARK: - D3(a): Fall-Back Repeated-Hour Session & Pomodoro Rest

    func testD3aFallBackEqualHMSessionUsesExplicitGregorianUTCCarrier() throws {
        let nyCal = try nyCalendar()
        // 2026-11-01 01:30:00 EDT (UTC-4) == 2026-11-01 05:30:00 UTC.
        // 60 minutes later is 2026-11-01 01:30:00 EST (UTC-5) == 2026-11-01 06:30:00 UTC.
        let fallBackStart = Date(timeIntervalSince1970: 1_793_511_000)
        XCTAssertEqual(nyCal.timeZone.secondsFromGMT(for: fallBackStart), -4 * 3600)
        XCTAssertEqual(nyCal.timeZone.secondsFromGMT(for: fallBackStart.addingTimeInterval(3600)), -5 * 3600)
        XCTAssertEqual(nyCal.component(.hour, from: fallBackStart), 1)
        XCTAssertEqual(nyCal.component(.minute, from: fallBackStart), 30)

        clock.calendar = nyCal
        clock.now = fallBackStart
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])

        let session = try c.startBlockNow(
            selection: frozen,
            duration: 60 * 60,
            breakLevel: .easy,
            name: "Fall-back 60m",
            origin: .appUI,
            confirmed: true
        )

        let plan = try XCTUnwrap(registrar.plans[session.monitorName])
        XCTAssertTrue(plan.usesExplicitUTCDates, "Fall-back equal-HM session must upgrade to explicit Gregorian UTC dates")
        XCTAssertNotEqual(plan.intervalStart, plan.intervalEnd, "Must never emit intervalStart == intervalEnd")
        XCTAssertEqual(plan.intervalStart.calendar?.identifier, .gregorian)
        XCTAssertEqual(plan.intervalEnd.calendar?.identifier, .gregorian)
        XCTAssertEqual(plan.intervalStart.timeZone, TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(plan.intervalEnd.timeZone, TimeZone(secondsFromGMT: 0))
        XCTAssertNil(plan.warningTime)
        XCTAssertEqual(plan.timeZoneIdentifier, "America/New_York")
        XCTAssertEqual(plan.utcOffsetAtEnd, -5 * 3600)
        XCTAssertTrue(FlintSessionAutoClearPlan.isCurrent(for: session, in: nyCal))

        let startDate = try XCTUnwrap(plan.intervalStart.date)
        let endDate = try XCTUnwrap(plan.intervalEnd.date)
        XCTAssertEqual(startDate.timeIntervalSince1970, fallBackStart.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(endDate.timeIntervalSince(startDate), 3600, accuracy: 0.001)

        #if canImport(DeviceActivity)
        // Verify FlintActivityDefinition compatibility including OS XPC read-back that strips
        // `.calendar` and `.timeZone`.
        let expectedSchedule = DeviceActivitySchedule(
            intervalStart: plan.intervalStart,
            intervalEnd: plan.intervalEnd,
            repeats: false,
            warningTime: plan.warningTime
        )
        var strippedStart = plan.intervalStart
        var strippedEnd = plan.intervalEnd
        strippedStart.calendar = nil
        strippedStart.timeZone = nil
        strippedEnd.calendar = nil
        strippedEnd.timeZone = nil
        let osReadback = DeviceActivitySchedule(
            intervalStart: strippedStart,
            intervalEnd: strippedEnd,
            repeats: false,
            warningTime: plan.warningTime
        )
        XCTAssertTrue(FlintActivityDefinition.schedulesMatch(osReadback, expectedSchedule))
        XCTAssertTrue(FlintActivityDefinition(schedule: expectedSchedule, events: [:]).matchesNative(
            schedule: osReadback,
            events: [:]
        ))
        #endif
    }

    func testD3aFallBackEqualHMPomodoroRestAndRepeatedHourEdges() throws {
        let nyCal = try nyCalendar()
        // Start Pomodoro at 2026-11-01 01:05:00 EDT: 25m focus -> 60m rest (01:30 EDT -> 01:30 EST) -> 25m focus.
        let pomoStart = Date(timeIntervalSince1970: 1_793_511_000 - 25 * 60)
        let pomoPlan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 60, rounds: 2))

        clock.calendar = nyCal
        clock.now = pomoStart
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])

        let session = try c.startBlockNow(
            selection: frozen,
            duration: Double(pomoPlan.totalMinutes) * 60,
            breakLevel: .hardcore,
            name: "Fall-back Pomodoro",
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: pomoPlan
        )

        let carrierNames = FlintSessionController.pomodoroCarrierNames(for: session)
        XCTAssertEqual(carrierNames.count, 1)
        let restPlan = try XCTUnwrap(registrar.plans[carrierNames[0]])
        XCTAssertTrue(restPlan.usesExplicitUTCDates, "60m fall-back Pomodoro rest must emit explicit Gregorian UTC dates")
        XCTAssertNotEqual(restPlan.intervalStart, restPlan.intervalEnd)
        XCTAssertEqual(restPlan.intervalStart.calendar?.identifier, .gregorian)
        XCTAssertEqual(restPlan.intervalEnd.calendar?.identifier, .gregorian)
        let restStartDate = try XCTUnwrap(restPlan.intervalStart.date)
        let restEndDate = try XCTUnwrap(restPlan.intervalEnd.date)
        XCTAssertEqual(restEndDate.timeIntervalSince(restStartDate), 3600, accuracy: 0.001)

        // Additional fall-back hazards: 50m negative wall wrap, 75m repeated-hour end,
        // and 5m short session padded across fall-back (01:55 EDT -> 01:00 EST, padded to 01:10 EST).
        let fallBack0130 = Date(timeIntervalSince1970: 1_793_511_000)
        let plan50 = FlintSessionAutoClearPlan.make(
            start: fallBack0130,
            end: fallBack0130.addingTimeInterval(50 * 60),
            calendar: nyCal
        )
        XCTAssertTrue(plan50.usesExplicitUTCDates)
        XCTAssertEqual(
            try XCTUnwrap(plan50.intervalEnd.date).timeIntervalSince(try XCTUnwrap(plan50.intervalStart.date)),
            3000,
            accuracy: 0.001
        )

        let plan75 = FlintSessionAutoClearPlan.make(
            start: fallBack0130,
            end: fallBack0130.addingTimeInterval(75 * 60),
            calendar: nyCal
        )
        XCTAssertTrue(plan75.usesExplicitUTCDates, "01:30 EDT -> 01:45 EST must not fire 60m early at 01:45 EDT")
        XCTAssertEqual(
            try XCTUnwrap(plan75.intervalEnd.date).timeIntervalSince(try XCTUnwrap(plan75.intervalStart.date)),
            4500,
            accuracy: 0.001
        )

        let fallBack0155 = fallBack0130.addingTimeInterval(25 * 60) // 01:55 EDT
        let planShort5 = FlintSessionAutoClearPlan.make(
            start: fallBack0155,
            end: fallBack0155.addingTimeInterval(5 * 60),
            calendar: nyCal,
            strategy: .endWarning
        )
        XCTAssertTrue(planShort5.usesExplicitUTCDates)
        XCTAssertEqual(planShort5.warningTime, DateComponents(minute: 10))
        XCTAssertEqual(
            try XCTUnwrap(planShort5.intervalEnd.date).timeIntervalSince(try XCTUnwrap(planShort5.intervalStart.date)),
            900,
            accuracy: 0.001
        )
    }

    // MARK: - D3(b): Spring-Forward > 23h 59m Wall-Clock Span (startBlockNow, Pomodoro, rearm)

    func testD3bSpringForwardWallClockCapBlocksStartAndPomodoroAllows22h59m() throws {
        let nyCal = try nyCalendar()
        // 2026-03-08 00:30:00 EST (UTC-5). 02:00 jumps to 03:00 EDT (UTC-4).
        let springStart = try XCTUnwrap(nyCal.date(from: DateComponents(
            timeZone: nyCal.timeZone, year: 2026, month: 3, day: 8, hour: 0, minute: 30, second: 0
        )))
        XCTAssertEqual(FlintSessionAutoClearPlan.maximumDurationMinutes(startingAt: springStart, in: nyCal), 22 * 60 + 59)

        // Half-hour DST zone check (Australia/Lord_Howe: +30m spring-forward in Oct 2026).
        if let lhZone = TimeZone(identifier: "Australia/Lord_Howe") {
            var lhCal = Calendar(identifier: .gregorian)
            lhCal.timeZone = lhZone
            let lhStart = try XCTUnwrap(lhCal.date(from: DateComponents(
                timeZone: lhZone, year: 2026, month: 10, day: 4, hour: 0, minute: 30, second: 0
            )))
            if lhZone.secondsFromGMT(for: lhStart.addingTimeInterval(23 * 3600)) - lhZone.secondsFromGMT(for: lhStart) == 1800 {
                XCTAssertEqual(FlintSessionAutoClearPlan.maximumDurationMinutes(startingAt: lhStart, in: lhCal), 23 * 60 + 29)
            }
        }

        // Direct issue(from:to:calendar:) assertions
        XCTAssertEqual(
            FlintSessionAutoClearPlan.issue(
                from: springStart,
                to: springStart.addingTimeInterval(23 * 3600 + 30 * 60),
                calendar: nyCal
            ),
            .tooLong
        )
        XCTAssertEqual(
            FlintSessionAutoClearPlan.issue(
                from: springStart,
                to: springStart.addingTimeInterval(23 * 3600),
                calendar: nyCal
            ),
            .tooLong
        )
        XCTAssertNil(
            FlintSessionAutoClearPlan.issue(
                from: springStart,
                to: springStart.addingTimeInterval(22 * 3600 + 59 * 60),
                calendar: nyCal
            )
        )

        clock.calendar = nyCal
        clock.now = springStart
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])

        // 23h 30m Easy start on spring-forward (24h 30m wall span) must fail closed before arming.
        XCTAssertThrowsError(
            try c.startBlockNow(
                selection: frozen,
                duration: 23 * 3600 + 30 * 60,
                breakLevel: .easy,
                name: "Spring 23h30m",
                origin: .appUI,
                confirmed: true
            )
        ) { error in
            XCTAssertEqual(error as? FlintSessionError, .durationTooLong(maximumMinutes: 22 * 60 + 59))
        }
        XCTAssertEqual(registrar.startCallCount, 0)
        XCTAssertTrue(shield.appliedBlockLists.isEmpty)
        XCTAssertNil(store.loadActiveSession())

        // Max-length Pomodoro chain (8 × 120m + 7 × 60m = 1380m = 23h 00m real -> 24h 00m wall)
        // must also fail closed on spring-forward without registering parent or rest carriers.
        let maxPomo = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 120, restMinutes: 60, rounds: 8))
        XCTAssertEqual(maxPomo.totalMinutes, 23 * 60)
        XCTAssertThrowsError(
            try c.startBlockNow(
                selection: frozen,
                duration: Double(maxPomo.totalMinutes) * 60,
                breakLevel: .hardcore,
                name: "Spring Max Pomodoro",
                source: .pomodoro,
                origin: .appUI,
                confirmed: true,
                pomodoro: maxPomo
            )
        ) { error in
            XCTAssertEqual(error as? FlintSessionError, .durationTooLong(maximumMinutes: 22 * 60 + 59))
        }
        XCTAssertEqual(registrar.startCallCount, 0)
        XCTAssertNil(store.loadActiveSession())

        // 22h 59m (wall-clock span == 23h 59m) starts cleanly with non-wrapping local wall time (00:30 -> 00:29).
        let okSession = try c.startBlockNow(
            selection: frozen,
            duration: 22 * 3600 + 59 * 60,
            breakLevel: .hardcore,
            name: "Spring 22h59m",
            origin: .appUI,
            confirmed: true
        )
        let okPlan = try XCTUnwrap(registrar.plans[okSession.monitorName])
        XCTAssertFalse(okPlan.usesExplicitUTCDates)
        XCTAssertEqual(okPlan.intervalStart, DateComponents(hour: 0, minute: 30, second: 0))
        XCTAssertEqual(okPlan.intervalEnd, DateComponents(hour: 0, minute: 29, second: 0))
    }

    func testD3bSpringForwardTimezoneSwitchRearmPreservesHardcoreWithout30MinWrap() throws {
        let nyCal = try nyCalendar()
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        // Start a valid 23h 30m Hardcore session in UTC at 2026-03-08 05:30:00Z (= 00:30:00 EST).
        let springStart = try XCTUnwrap(nyCal.date(from: DateComponents(
            timeZone: nyCal.timeZone, year: 2026, month: 3, day: 8, hour: 0, minute: 30, second: 0
        )))
        clock.calendar = utcCal
        clock.now = springStart
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])

        let started = try c.startBlockNow(
            selection: frozen,
            duration: 23 * 3600 + 30 * 60,
            breakLevel: .hardcore,
            name: "UTC to NY Spring Rearm",
            origin: .appUI,
            confirmed: true
        )
        let originalEnd = try XCTUnwrap(started.endsAt)
        let originalMonitor = started.monitorName

        // User travels / switches device timezone to America/New_York right after start:
        // remaining span is 23h 30m real (24h 30m NY wall span). Reconcile must rearm safely
        // with explicit Gregorian UTC dates instead of wrapping 00:30 -> 01:00 into 30 minutes!
        clock.calendar = nyCal
        XCTAssertFalse(FlintSessionAutoClearPlan.isCurrent(for: started, in: nyCal))
        let reconciled = c.reconcile()
        XCTAssertEqual(reconciled.outcome, .running)
        XCTAssertTrue(reconciled.rearmed)

        let updated = try XCTUnwrap(store.loadActiveSession())
        XCTAssertEqual(updated.id, started.id)
        XCTAssertEqual(updated.breakLevel, .hardcore)
        XCTAssertEqual(updated.endsAt, originalEnd)
        XCTAssertNotEqual(updated.monitorName, originalMonitor)
        XCTAssertTrue(FlintSessionAutoClearPlan.isCurrent(for: updated, in: nyCal))

        let rearmPlan = try XCTUnwrap(registrar.plans[updated.monitorName])
        XCTAssertTrue(rearmPlan.usesExplicitUTCDates, "Spring-forward >23h59m rearm must emit explicit Gregorian UTC dates")
        XCTAssertEqual(rearmPlan.intervalStart.calendar?.identifier, .gregorian)
        XCTAssertEqual(rearmPlan.intervalEnd.calendar?.identifier, .gregorian)
        XCTAssertEqual(rearmPlan.intervalStart.timeZone, TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(rearmPlan.intervalEnd.timeZone, TimeZone(secondsFromGMT: 0))
        let rearmStartDate = try XCTUnwrap(rearmPlan.intervalStart.date)
        let rearmEndDate = try XCTUnwrap(rearmPlan.intervalEnd.date)
        XCTAssertEqual(rearmEndDate.timeIntervalSince(rearmStartDate), 23 * 3600 + 30 * 60, accuracy: 0.001)
    }

    // MARK: - Non-Gregorian Calendar Safety for Explicit UTC DST Plans

    func testD3NonGregorianCalendarsProduceValidGregorianUTCDSTCarriers() throws {
        let fallBackStart = Date(timeIntervalSince1970: 1_793_511_000) // 2026-11-01 01:30 EDT -> 01:30 EST
        let nyZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var gregNY = Calendar(identifier: .gregorian)
        gregNY.timeZone = nyZone
        let springStart = try XCTUnwrap(gregNY.date(from: DateComponents(
            timeZone: nyZone, year: 2026, month: 3, day: 8, hour: 0, minute: 30, second: 0
        )))

        let identifiers: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .islamicUmmAlQura]
        for id in identifiers {
            let cal = try nyCalendar(identifier: id)

            // Fall-back 60m
            let fbPlan = FlintSessionAutoClearPlan.make(
                start: fallBackStart,
                end: fallBackStart.addingTimeInterval(3600),
                calendar: cal
            )
            XCTAssertTrue(fbPlan.usesExplicitUTCDates, "Expected UTC dated plan on \(id)")
            XCTAssertEqual(fbPlan.intervalStart.calendar?.identifier, .gregorian, "Calendar must be Gregorian on \(id)")
            XCTAssertEqual(fbPlan.intervalEnd.calendar?.identifier, .gregorian, "Calendar must be Gregorian on \(id)")
            XCTAssertEqual(fbPlan.intervalStart.year, 2026, "Year must be Gregorian 2026, not shifted on \(id)")
            XCTAssertEqual(
                try XCTUnwrap(fbPlan.intervalEnd.date).timeIntervalSince(try XCTUnwrap(fbPlan.intervalStart.date)),
                3600,
                accuracy: 0.001
            )

            // Spring-forward 23h 30m (rearm / direct make safety)
            let sfPlan = FlintSessionAutoClearPlan.make(
                start: springStart,
                end: springStart.addingTimeInterval(23 * 3600 + 30 * 60),
                calendar: cal
            )
            XCTAssertTrue(sfPlan.usesExplicitUTCDates, "Expected UTC dated spring plan on \(id)")
            XCTAssertEqual(sfPlan.intervalStart.calendar?.identifier, .gregorian)
            XCTAssertEqual(sfPlan.intervalEnd.calendar?.identifier, .gregorian)
            XCTAssertEqual(sfPlan.intervalStart.year, 2026)
            XCTAssertEqual(
                try XCTUnwrap(sfPlan.intervalEnd.date).timeIntervalSince(try XCTUnwrap(sfPlan.intervalStart.date)),
                23 * 3600 + 30 * 60,
                accuracy: 0.001
            )
            XCTAssertEqual(
                FlintSessionAutoClearPlan.issue(
                    from: springStart,
                    to: springStart.addingTimeInterval(23 * 3600 + 30 * 60),
                    calendar: cal
                ),
                .tooLong
            )
            XCTAssertEqual(FlintSessionAutoClearPlan.maximumDurationMinutes(startingAt: springStart, in: cal), 22 * 60 + 59)
        }
    }

    // MARK: - Open Credit D2 Siblings: Pre-Lock endSlack Wait + Injected Clock Carrier Plan

    func testOpenCreditD2EarlyWarningWithinEndSlackWaitsOutsideLockAndFinishesCleanly() throws {
        let service = makeOpenCreditService()
        let receipt = try service.accept(target: creditAppKey, operationID: "oc-d2-warn").get()
        XCTAssertEqual(creditRegisterCalls, 1)
        XCTAssertEqual(creditReleased, [creditAppKey])

        // Advance to 0.5s before deadline (<= endSlack 1.0s)
        clock.advance(299.5)
        XCTAssertTrue(service.reconcile(activity: receipt.grant.activityName, callback: .warning))

        XCTAssertEqual(creditWaitCalls.count, 1)
        XCTAssertEqual(creditWaitCalls[0].duration, 0.5, accuracy: 0.001)
        XCTAssertFalse(creditWaitCalls[0].heldLock, "endSlack wait MUST run strictly outside transition lock")
        XCTAssertEqual(creditShielded, [creditAppKey], "Open credit must re-shield cleanly after waiting out endSlack")
        XCTAssertEqual(creditRegisterCalls, 1, "Must NOT re-arm a second 15-minute carrier on <= 1s early warning")
        XCTAssertEqual(creditStopped, [receipt.grant.activityName])
    }

    func testOpenCreditD2EarlyEndAtExactEndSlackWaitsOutsideLockAndFinishesCleanly() throws {
        let service = makeOpenCreditService()
        let receipt = try service.accept(target: creditAppKey, operationID: "oc-d2-end").get()
        XCTAssertEqual(creditRegisterCalls, 1)

        // Advance to exactly 1.0s before deadline (== endSlack)
        clock.advance(299.0)
        XCTAssertTrue(service.reconcile(activity: receipt.grant.activityName, callback: .end))

        XCTAssertEqual(creditWaitCalls.count, 1)
        XCTAssertEqual(creditWaitCalls[0].duration, 1.0, accuracy: 0.001)
        XCTAssertFalse(creditWaitCalls[0].heldLock)
        XCTAssertEqual(creditShielded, [creditAppKey])
        XCTAssertEqual(creditRegisterCalls, 1)
    }

    func testOpenCreditD2BeyondEndSlackNonAdvancingWaitAndNoWaitPathsFailClosed() throws {
        // 1. Remaining 1.5s (> endSlack): no wait, keeps grant live and repairs carrier.
        let service = makeOpenCreditService()
        let receipt = try service.accept(target: creditAppKey, operationID: "oc-d2-gt-slack").get()
        clock.advance(298.5)
        XCTAssertTrue(service.reconcile(activity: receipt.grant.activityName, callback: .warning))
        XCTAssertTrue(creditWaitCalls.isEmpty, "Must not wait when remaining > endSlack")
        XCTAssertTrue(creditShielded.isEmpty, "Must not re-shield early")
        XCTAssertEqual(creditRegisterCalls, 2, "Carrier repair should still re-arm when > endSlack early")

        // 2. `.start`, `nil` callback, and `nil` activity within endSlack never wait.
        clock.advance(1.0) // remaining == 0.5s
        XCTAssertTrue(service.reconcile(activity: receipt.grant.activityName, callback: .start))
        XCTAssertTrue(service.reconcile(activity: receipt.grant.activityName, callback: nil))
        XCTAssertTrue(service.reconcile(activity: nil, callback: .warning))
        XCTAssertTrue(creditWaitCalls.isEmpty)
        XCTAssertTrue(creditShielded.isEmpty)

        // 3. Non-advancing clock during wait: under-lock remaining > 0 refuses premature re-shield.
        advanceClockInCreditWait = false
        let regBefore = creditRegisterCalls
        XCTAssertTrue(service.reconcile(activity: receipt.grant.activityName, callback: .warning))
        XCTAssertEqual(creditWaitCalls.count, 1)
        XCTAssertFalse(creditWaitCalls[0].heldLock)
        XCTAssertTrue(creditShielded.isEmpty, "Under-lock check must never re-shield while remaining > 0")
        XCTAssertEqual(creditRegisterCalls, regBefore + 1, "Still re-arms carrier when still live under lock")

        // 4. Reboot (different bootID): skips wait and immediately re-shields under lock.
        creditWaitCalls.removeAll()
        clock.bootID = "boot-after-reboot"
        clock.monotonic = 10
        XCTAssertTrue(service.reconcile(activity: receipt.grant.activityName, callback: .warning))
        XCTAssertTrue(creditWaitCalls.isEmpty, "Rebooted observation must not wait out endSlack")
        XCTAssertEqual(creditShielded, [creditAppKey])
    }

    #if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
    func testOpenCreditCarrierPlanUsesInjectedClockNow() throws {
        let fixedNow = Date(timeIntervalSince1970: 1_767_225_300.25) // 2025-12-31T23:55:00.25Z (far from wall Date())
        clock.now = fixedNow
        let plan = FlintOpenCredit.makeCarrierPlan(clock: clock.flintClock, remaining: 180)
        XCTAssertEqual(plan.intervalStart.calendar?.identifier, .gregorian)
        XCTAssertEqual(plan.intervalEnd.calendar?.identifier, .gregorian)
        XCTAssertEqual(plan.intervalStart.timeZone, TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(plan.intervalEnd.timeZone, TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(plan.warningTime, DateComponents(second: 720))

        let startDate = try XCTUnwrap(plan.intervalStart.date)
        let endDate = try XCTUnwrap(plan.intervalEnd.date)
        XCTAssertEqual(startDate.timeIntervalSince1970, fixedNow.timeIntervalSince1970.rounded(.up), accuracy: 0.001)
        XCTAssertEqual(endDate.timeIntervalSince(startDate), 900, accuracy: 0.001)
    }
    #endif
}

// MARK: - Local Deterministic Test Doubles

private final class DSTFakeClock {
    var now: Date = Date(timeIntervalSince1970: 1_793_206_800)
    var monotonic: TimeInterval = 50_000
    var bootID: String? = "dst-boot-1"
    var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    var flintClock: FlintClock {
        FlintClock(
            now: { self.now },
            monotonic: { self.monotonic },
            bootSessionID: { self.bootID },
            calendar: { self.calendar }
        )
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        monotonic += seconds
    }
}

private final class DSTFakeShield: FlintSessionShielding {
    var appliedBlockLists: [FamilyActivitySelection] = []
    var appliedAllowLists: [FamilyActivitySelection] = []
    var clearCount = 0

    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        FlintSelectionCounts(
            applications: selection.applicationTokens.count,
            categories: selection.categoryTokens.count,
            webDomains: selection.webDomainTokens.count
        )
    }

    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        FlintSessionTargets(
            applications: Set(selection.applicationTokens.map(AnyHashable.init)),
            categories: Set(selection.categoryTokens.map(AnyHashable.init)),
            webDomains: Set(selection.webDomainTokens.map(AnyHashable.init))
        )
    }

    func fingerprint(of selection: FamilyActivitySelection) -> String {
        let data = (try? JSONEncoder().encode(selection)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func applyBlockList(_ selection: FamilyActivitySelection) throws { appliedBlockLists.append(selection) }
    func applyAllowList(_ selection: FamilyActivitySelection) throws { appliedAllowLists.append(selection) }
    func clear() { clearCount += 1 }
    func retainsAppliedSettings() -> Bool { !appliedBlockLists.isEmpty || !appliedAllowLists.isEmpty }
}

private final class DSTFakeRegistrar: FlintSessionActivityRegistering {
    var registered: Set<String> = []
    var plans: [String: FlintSessionAutoClearPlan] = [:]
    var startCallCount = 0

    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        startCallCount += 1
        registered.insert(name)
        plans[name] = plan
    }

    func stopMonitoring(_ names: [String]) {
        for name in names { registered.remove(name) }
    }

    func registeredActivityNames() -> Set<String> { registered }
}

private final class DSTFakeStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var pickerSelection: FamilyActivitySelection?
    var frozenSelection: (id: String, selection: FamilyActivitySelection)?

    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) { active = session }
    func clearActiveSession() { active = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { pickerSelection = selection }
    func loadSelection() -> FamilyActivitySelection? { pickerSelection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        frozenSelection = (sessionID, selection)
    }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? {
        guard let frozenSelection, frozenSelection.id == sessionID else { return nil }
        return frozenSelection.selection
    }
    func clearSessionSelection() { frozenSelection = nil }
    func sessionSelectionOwner() -> String? { frozenSelection?.id }
    func isProtectionStateReadable() -> Bool { true }
}

private final class DSTNoWebRestrictions: FlintSessionWebRestricting {
    func prepareReplacement(_ next: FlintActiveSession, replacing previous: FlintActiveSession?, clock: FlintClock) -> Bool { true }
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}
