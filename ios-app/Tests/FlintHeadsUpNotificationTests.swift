import XCTest
import FamilyControls
import UserNotifications
@testable import FlintCore
@testable import Flint

final class FlintHeadsUpNotificationTests: XCTestCase {
    private let baseNow = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15T08:00:00Z
    private let bootID = "11111111-1111-1111-1111-111111111111"
    private var suite: String!
    private var defaults: UserDefaults!
    private var historyDirectory: URL!
    private var history: FlintHistoryStore!

    override func setUp() {
        suite = "FlintHeadsUpNotificationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        historyDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        history = FlintHistoryStore(directory: historyDirectory, clock: { self.baseNow })
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        if FileManager.default.fileExists(atPath: historyDirectory.path) {
            try FileManager.default.removeItem(at: historyDirectory)
        }
    }

    // MARK: - Helpers

    private func iso(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    private func instant(wall: Date? = nil, monotonic: TimeInterval = 10_000, bootID: String? = nil) -> FlintLedgerInstant {
        FlintLedgerInstant(wall: wall ?? baseNow, monotonic: monotonic, bootID: bootID ?? self.bootID)
    }

    private func makeClock(wall: Date, monotonic: TimeInterval = 10_000, timeZone: TimeZone? = nil) -> FlintClock {
        FlintClock(
            now: { wall },
            monotonic: { monotonic },
            bootSessionID: { self.bootID },
            calendar: {
                var cal = Calendar(identifier: .gregorian)
                if let timeZone { cal.timeZone = timeZone }
                return cal
            }
        )
    }

    private func makeBreakRecord(
        id: String,
        acceptedAt: FlintLedgerInstant,
        duration: TimeInterval = 300,
        applicationPending: Bool = false,
        endReason: FlintBreakEndReason? = nil,
        operationID: String? = nil,
        generation: String = "22222222-2222-2222-2222-222222222222"
    ) throws -> (FlintOrdinaryGrantState.Record, String) {
        let opID = operationID ?? "\(generation):\(UUID().uuidString)"
        let target = FlintBreakScope.Target(kind: .application, token: Data("app-\(id)".utf8))
        let scope = FlintBreakScope(targets: [target])
        let cause = FlintCauseState(
            causeID: "session-\(id)",
            occurrenceID: "occ-\(id)",
            revision: 1,
            kind: .session,
            tier: .easy,
            isActive: true,
            end: acceptedAt.wall.addingTimeInterval(3600)
        )
        let contributor = FlintBreakContributor(
            cause: cause,
            selection: .blockList(scope),
            logicalEnd: FlintLedgerInstant(
                wall: acceptedAt.wall.addingTimeInterval(3600),
                monotonic: acceptedAt.monotonic + 3600,
                bootID: acceptedAt.bootID
            ),
            timeKnown: true
        )
        let authority = try FlintBreakAuthority(contributor: contributor, storeName: "flint")
        let deadline = FlintLedgerInstant(
            wall: acceptedAt.wall.addingTimeInterval(duration),
            monotonic: acceptedAt.monotonic + duration,
            bootID: acceptedAt.bootID
        )
        let grant = FlintBreakGrant(
            id: id,
            operationID: opID,
            scope: scope,
            causes: [FlintBreakGrant.Cause(cause)],
            acceptedAt: acceptedAt,
            deadline: deadline
        )
        var record = FlintOrdinaryGrantState.Record(grant: grant, authorities: [authority])
        record.applicationPending = applicationPending
        if let endReason {
            record.end(endReason, at: acceptedAt)
        }
        return (record, opID)
    }

    private func makeGrantState(
        records: [(FlintOrdinaryGrantState.Record, String)],
        generation: String = "22222222-2222-2222-2222-222222222222"
    ) -> FlintOrdinaryGrantState {
        var state = FlintOrdinaryGrantState()
        state.generation = generation
        for (record, opID) in records {
            state.records.append(record)
            state.acceptedOperations.insert(opID)
        }
        return state
    }

    private func makeRule(
        id: String = "rule-1",
        name: String = "Instagram",
        startHour: Int = 9,
        startMinute: Int = 0,
        endHour: Int = 10,
        endMinute: Int = 0,
        daysOfWeek: Set<Int> = [],
        timeZoneID: String? = "UTC",
        enabled: Bool = true,
        oneShot: FlintRuleWindow? = nil,
        queuedChange: FlintQueuedRuleChange? = nil,
        pendingEditDelay: FlintPendingEditDelay? = nil,
        timeAnchor: FlintRuleTimeAnchor? = nil
    ) -> FlintScheduleRule {
        var protection: FlintRuleProtection?
        if let timeZoneID {
            var p = FlintRuleProtection(revision: 1, timeZoneID: timeZoneID)
            p.queuedChange = queuedChange
            p.pendingEditDelay = pendingEditDelay
            p.timeAnchor = timeAnchor
            protection = p
        }
        return FlintScheduleRule(
            id: id,
            name: name,
            schedule: FlintSchedule(
                daysOfWeek: daysOfWeek,
                startHour: startHour,
                startMinute: startMinute,
                endHour: endHour,
                endMinute: endMinute
            ),
            breakLevel: .easy,
            selection: FamilyActivitySelection(),
            allowListMode: false,
            enabled: enabled,
            protection: protection,
            oneShot: oneShot
        )
    }

    private func makeNotifier(
        center: HeadsUpNotificationCenterStub,
        host: Bool = true,
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) },
        instant: @escaping () -> FlintLedgerInstant,
        grants: @escaping () -> FlintOrdinaryGrantState? = { FlintOrdinaryGrantState() },
        gate: @escaping (FlintLedgerInstant) -> FlintPassRecoveryGate = { _ in .enforcing },
        schedules: @escaping (Date) -> [FlintScheduleRule]? = { _ in [] },
        isArmable: @escaping (FlintScheduleRule) -> Bool = { _ in true },
        ruleClock: (() -> FlintClock)? = nil
    ) -> FlintCompletionNotifier {
        let env = FlintHeadsUpNotificationEnvironment(
            instant: instant,
            loadOrdinaryGrants: grants,
            passRecoveryGate: gate,
            loadSchedules: schedules,
            isScheduleArmable: isArmable,
            ruleClock: ruleClock ?? { self.makeClock(wall: now()) }
        )
        return FlintCompletionNotifier(
            center: center,
            defaults: defaults,
            isHost: host,
            clock: now,
            history: history,
            headsUp: env
        )
    }

    private func drain(_ sut: FlintCompletionNotifier) {
        let done = expectation(description: "notifier drained")
        sut.drainForTesting { done.fulfill() }
        wait(for: [done], timeout: 10)
    }

    private func triggerDate(of request: UNNotificationRequest) throws -> Date {
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        return try XCTUnwrap(trigger.dateComponents.calendar?.date(from: trigger.dateComponents))
    }

    // MARK: - NOTIF-U01: Default OFF + zero statusCount on startup + orphan cleanup

    func testU01DefaultOffStartupAndReconcileNeverQueriesStatusOrSchedules() throws {
        let center = HeadsUpNotificationCenterStub()
        center.pending = [
            "flint.break.ending.stale-grant",
            "flint.schedule.preblock.1800003300",
            "unrelated.notification"
        ]
        let nowInstant = instant()
        let activeBreak = try makeBreakRecord(id: "g1", acceptedAt: nowInstant, duration: 300)
        let grantState = makeGrantState(records: [activeBreak])
        let rules = [
            makeRule(id: "r1", startHour: 9, endHour: 10),
            makeRule(id: "r2", startHour: 11, endHour: 12)
        ]

        let sut = makeNotifier(
            center: center,
            instant: { nowInstant },
            grants: { grantState },
            schedules: { _ in rules }
        )
        drain(sut)

        XCTAssertFalse(sut.isBreakEndingEnabled)
        XCTAssertFalse(sut.isPreBlockEnabled)
        XCTAssertEqual(center.pending, ["unrelated.notification"])
        XCTAssertEqual(Set(center.cancelled), [
            "flint.break.ending.stale-grant",
            "flint.schedule.preblock.1800003300"
        ])

        sut.reconcileHeadsUpWarnings()
        drain(sut)

        XCTAssertEqual(center.statusCount, 0)
        XCTAssertEqual(center.requestCount, 0)
        XCTAssertTrue(center.requests.isEmpty)
        XCTAssertEqual(center.pending, ["unrelated.notification"])
    }

    // MARK: - NOTIF-U02: Explicit tap-on permission request & separation

    func testU02ExplicitTapRequestsPermissionOnceOnlyFlipsTappedToggleAndNeverRepromptsDenied() {
        let center = HeadsUpNotificationCenterStub()
        center.status = .notDetermined
        center.grantOnRequest = true
        let nowInstant = instant()
        let sut = makeNotifier(center: center, instant: { nowInstant })
        drain(sut)

        XCTAssertFalse(sut.isBreakEndingEnabled)
        XCTAssertFalse(sut.isPreBlockEnabled)
        XCTAssertTrue(sut.isEnabled) // default-on sessionCompletionEnabled untouched

        let granted = expectation(description: "break permission granted")
        sut.enableBreakEndingWithPermission { ok in
            XCTAssertTrue(ok)
            granted.fulfill()
        }
        wait(for: [granted], timeout: 10)
        drain(sut)

        XCTAssertEqual(center.requestCount, 1)
        XCTAssertTrue(sut.isBreakEndingEnabled)
        XCTAssertFalse(sut.isPreBlockEnabled)
        XCTAssertTrue(sut.isEnabled)

        // Denied path must never re-prompt and keeps toggled flag false.
        let deniedSuite = "FlintHeadsUpNotificationTests.denied.\(UUID().uuidString)"
        let deniedDefaults = UserDefaults(suiteName: deniedSuite)!
        defer { deniedDefaults.removePersistentDomain(forName: deniedSuite) }

        let deniedCenter = HeadsUpNotificationCenterStub()
        deniedCenter.status = .denied
        let deniedSut = FlintCompletionNotifier(
            center: deniedCenter,
            defaults: deniedDefaults,
            isHost: true,
            clock: { self.baseNow },
            history: history,
            headsUp: .init(instant: { nowInstant }, loadOrdinaryGrants: { FlintOrdinaryGrantState() },
                           passRecoveryGate: { _ in .enforcing }, loadSchedules: { _ in [] },
                           isScheduleArmable: { _ in true }, ruleClock: { self.makeClock(wall: self.baseNow) })
        )
        drain(deniedSut)

        let deniedResult = expectation(description: "denied no reprompt")
        deniedSut.enablePreBlockWithPermission { ok in
            XCTAssertFalse(ok)
            deniedResult.fulfill()
        }
        wait(for: [deniedResult], timeout: 10)
        drain(deniedSut)

        XCTAssertEqual(deniedCenter.requestCount, 0)
        XCTAssertFalse(deniedSut.isBreakEndingEnabled)
        XCTAssertFalse(deniedSut.isPreBlockEnabled)
    }

    // MARK: - NOTIF-U03: Single monotonic sample, 1-slot earliest-ending cap, <= 2.0s dedupe, clock jump

    func testU03BreakEndingSingleMonotonicSampleEarliestSlotCapAndTwoSecondDedupe() throws {
        let center = HeadsUpNotificationCenterStub()
        var currentInstant = instant(wall: baseNow, monotonic: 10_000)
        let grantA = try makeBreakRecord(id: "grant-later", acceptedAt: currentInstant, duration: 300)
        let grantB = try makeBreakRecord(id: "grant-earlier", acceptedAt: currentInstant, duration: 180)
        var grantState = makeGrantState(records: [grantA])

        let sut = makeNotifier(
            center: center,
            instant: { currentInstant },
            grants: { grantState }
        )
        drain(sut)
        sut.setBreakEndingEnabled(true)
        drain(sut)

        XCTAssertEqual(center.requests.count, 1)
        let firstReq = try XCTUnwrap(center.requests.last)
        XCTAssertEqual(firstReq.identifier, "flint.break.ending.grant-later")
        XCTAssertEqual(firstReq.content.title, "Break ends in 1 minute")
        XCTAssertEqual(try triggerDate(of: firstReq), baseNow.addingTimeInterval(240))

        // Drift <= 2.0s skips redundant center.add.
        currentInstant = instant(wall: baseNow.addingTimeInterval(11.5), monotonic: 10_010)
        sut.reconcileBreakWarnings()
        drain(sut)
        XCTAssertEqual(center.requests.count, 1)

        // Real wall-clock jump (> 2.0s drift) reschedules using monotonic remaining.
        currentInstant = instant(wall: baseNow.addingTimeInterval(610), monotonic: 10_010)
        sut.reconcileBreakWarnings()
        drain(sut)
        XCTAssertEqual(center.requests.count, 2)
        let jumpedReq = try XCTUnwrap(center.requests.last)
        XCTAssertEqual(jumpedReq.identifier, "flint.break.ending.grant-later")
        // remaining = 300 - 10 = 290; fireDate = (baseNow + 610) + (290 - 60) = baseNow + 840
        XCTAssertEqual(try triggerDate(of: jumpedReq), baseNow.addingTimeInterval(840))

        // Two concurrent valid grants: 1-slot cap picks ONLY earliest-ending grant and cancels the other.
        currentInstant = instant(wall: baseNow, monotonic: 10_000)
        grantState = makeGrantState(records: [grantA, grantB])
        sut.reconcileBreakWarnings()
        drain(sut)

        XCTAssertEqual(center.pending, ["flint.break.ending.grant-earlier"])
        XCTAssertTrue(center.cancelled.contains("flint.break.ending.grant-later"))
        let earliestReq = try XCTUnwrap(center.requests.last)
        XCTAssertEqual(earliestReq.identifier, "flint.break.ending.grant-earlier")
        XCTAssertEqual(try triggerDate(of: earliestReq), baseNow.addingTimeInterval(120))
    }

    // MARK: - NOTIF-U04: <= 60s, applicationPending, or invalid grants schedule 0

    func testU04ShortPendingOrInvalidBreaksScheduleNothing() throws {
        let nowInstant = instant(wall: baseNow, monotonic: 10_000)
        let exact60 = try makeBreakRecord(id: "g60", acceptedAt: nowInstant, duration: 60)
        let short45 = try makeBreakRecord(id: "g45", acceptedAt: nowInstant, duration: 45)
        let pendingApp = try makeBreakRecord(id: "gpend", acceptedAt: nowInstant, duration: 300, applicationPending: true)
        var invalidGrants = makeGrantState(records: [try makeBreakRecord(id: "ginv", acceptedAt: nowInstant, duration: 300)])
        invalidGrants.version = 999 // invalid version makes grants.isValid == false

        for candidateState in [
            makeGrantState(records: [exact60]),
            makeGrantState(records: [short45]),
            makeGrantState(records: [pendingApp]),
            invalidGrants
        ] {
            let center = HeadsUpNotificationCenterStub()
            let sut = makeNotifier(center: center, instant: { nowInstant }, grants: { candidateState })
            drain(sut)
            sut.setBreakEndingEnabled(true)
            drain(sut)
            XCTAssertTrue(center.requests.isEmpty)
            XCTAssertTrue(center.pending.isEmpty)
        }
    }

    // MARK: - NOTIF-U05: Cancel paths & strict per-family isolation

    func testU05BreakCancellationPathsAndPerFamilyIsolation() throws {
        let center = HeadsUpNotificationCenterStub()
        let nowInstant = instant(wall: baseNow, monotonic: 10_000)
        let activeBreak = try makeBreakRecord(id: "g1", acceptedAt: nowInstant, duration: 300)
        var grantState = makeGrantState(records: [activeBreak])
        let rules = [makeRule(id: "r1", startHour: 9, endHour: 10)]

        let sut = makeNotifier(
            center: center,
            instant: { nowInstant },
            grants: { grantState },
            schedules: { _ in rules }
        )
        drain(sut)

        let session = FlintActiveSession(id: "s1", name: "Focus", startedAt: baseNow,
                                         endsAt: baseNow.addingTimeInterval(1800), breakLevel: .easy, monitorName: "m")
        sut.handle(.started(session, source: .manual, at: baseNow))
        sut.setBreakEndingEnabled(true)
        sut.setPreBlockEnabled(true)
        drain(sut)

        XCTAssertTrue(center.pending.contains("flint.session.complete.s1"))
        XCTAssertTrue(center.pending.contains("flint.break.ending.g1"))
        XCTAssertTrue(center.pending.contains { $0.hasPrefix(FlintCompletionNotifier.preBlockPrefix) })

        // (e) Toggle break OFF cancels ONLY break warnings.
        sut.setBreakEndingEnabled(false)
        drain(sut)
        XCTAssertFalse(center.pending.contains("flint.break.ending.g1"))
        XCTAssertTrue(center.pending.contains("flint.session.complete.s1"))
        XCTAssertTrue(center.pending.contains { $0.hasPrefix(FlintCompletionNotifier.preBlockPrefix) })

        // Re-enable break, toggle pre-block OFF cancels ONLY pre-block warnings.
        sut.setBreakEndingEnabled(true)
        drain(sut)
        sut.setPreBlockEnabled(false)
        drain(sut)
        XCTAssertTrue(center.pending.contains("flint.break.ending.g1"))
        XCTAssertTrue(center.pending.contains("flint.session.complete.s1"))
        XCTAssertFalse(center.pending.contains { $0.hasPrefix(FlintCompletionNotifier.preBlockPrefix) })

        // (a)/(c)/(d) Resume Now / early stop / supersession / reboot ends break in ledger -> publish cancels break.
        var endedRecord = activeBreak.0
        endedRecord.end(.resumeNow, at: nowInstant)
        grantState = makeGrantState(records: [(endedRecord, activeBreak.1)])
        sut.reconcileBreakWarnings()
        drain(sut)
        XCTAssertFalse(center.pending.contains("flint.break.ending.g1"))
        XCTAssertTrue(center.pending.contains("flint.session.complete.s1"))

        // Re-arm break + pre-block, then (b) Emergency Pass cancels heads-up while preserving session completion.
        grantState = makeGrantState(records: [activeBreak])
        sut.setPreBlockEnabled(true)
        sut.reconcileBreakWarnings()
        drain(sut)
        sut.handle(.globalPassUsed(operationID: "op-1", sessions: [session],
                                   recoveryEnd: baseNow.addingTimeInterval(300), at: baseNow))
        drain(sut)
        XCTAssertFalse(center.pending.contains("flint.break.ending.g1"))
        XCTAssertFalse(center.pending.contains { $0.hasPrefix(FlintCompletionNotifier.preBlockPrefix) })
        XCTAssertTrue(center.pending.contains("flint.session.complete.s1"))

        // Pass event when NO break/pre-block IDs are pending must not call center.cancel.
        center.cancelled.removeAll()
        sut.handle(.passUsed(session, at: baseNow))
        drain(sut)
        XCTAssertTrue(center.cancelled.isEmpty)
        XCTAssertEqual(center.pending, ["flint.session.complete.s1"])
    }

    // MARK: - NOTIF-U06: Async cancel/add race & same-grant reschedule race (Adj 1)

    func testU06BreakAsyncAddCancelAndSameGrantRescheduleRaces() throws {
        // (a) Start A, hold add, cancel A + start B, release A -> A cancelled, B survives.
        do {
            let center = HeadsUpNotificationCenterStub()
            let nowInstant = instant(wall: baseNow, monotonic: 10_000)
            let grantA = try makeBreakRecord(id: "A", acceptedAt: nowInstant, duration: 300)
            let grantB = try makeBreakRecord(id: "B", acceptedAt: nowInstant, duration: 240)
            var grantState = makeGrantState(records: [grantA])

            var finishAddA: ((Error?) -> Void)?
            let addAStarted = expectation(description: "add A started")
            center.onAdd = { req, completion in
                if req.identifier == "flint.break.ending.A" {
                    finishAddA = completion
                    addAStarted.fulfill()
                } else {
                    completion(nil)
                }
            }

            let sut = makeNotifier(center: center, instant: { nowInstant }, grants: { grantState })
            drain(sut)
            sut.setBreakEndingEnabled(true)
            wait(for: [addAStarted], timeout: 10)

            // Replace A with B while A's add is in flight.
            grantState = makeGrantState(records: [grantB])
            sut.reconcileBreakWarnings()
            drain(sut)

            // Release stale A completion -> A must be cancelled, B must remain pending.
            finishAddA?(nil)
            drain(sut)

            XCTAssertEqual(center.pending, ["flint.break.ending.B"])
            XCTAssertTrue(center.cancelled.contains("flint.break.ending.A"))
        }

        // (b) Same grant ID A rescheduled after clock jump while req0 is in flight -> req1 wins with 0 cancels.
        do {
            let center = HeadsUpNotificationCenterStub()
            var currentInstant = instant(wall: baseNow, monotonic: 10_000)
            let grantA = try makeBreakRecord(id: "A", acceptedAt: currentInstant, duration: 300)
            let grantState = makeGrantState(records: [grantA])

            var heldCompletions: [(UNNotificationRequest, (Error?) -> Void)] = []
            let req0Started = expectation(description: "req0 started")
            let req1Started = expectation(description: "req1 started")
            center.onAdd = { req, completion in
                heldCompletions.append((req, completion))
                if heldCompletions.count == 1 { req0Started.fulfill() }
                if heldCompletions.count == 2 { req1Started.fulfill() }
            }

            let sut = makeNotifier(center: center, instant: { currentInstant }, grants: { grantState })
            drain(sut)
            sut.setBreakEndingEnabled(true)
            wait(for: [req0Started], timeout: 10)

            // Clock jumps +600s while req0 is still in flight; reconcile reschedules SAME grant A.
            currentInstant = instant(wall: baseNow.addingTimeInterval(610), monotonic: 10_010)
            sut.reconcileBreakWarnings()
            drain(sut)
            XCTAssertEqual(heldCompletions.count, 1, "req1 waits serialized behind in-flight req0")

            // Release req0 -> must NOT cancel A; must re-dispatch req1.
            heldCompletions[0].1(nil)
            wait(for: [req1Started], timeout: 10)
            heldCompletions[1].1(nil)
            drain(sut)

            XCTAssertTrue(center.cancelled.isEmpty, "same-grant reschedule must not cancel its own identifier")
            XCTAssertEqual(center.pending, ["flint.break.ending.A"])
            let finalReq = try XCTUnwrap(center.requests.last)
            XCTAssertEqual(try triggerDate(of: finalReq), baseNow.addingTimeInterval(840))
        }
    }

    // MARK: - NOTIF-U07: 16-slot cap, anchored <= 60.0s coalescing, strict start > now + 300s

    func testU07PreBlockCapSixteenAnchoredSixtySecondCoalescingAndLeadBoundary() throws {
        let now = iso("2027-01-15T08:00:00Z")
        let nowInstant = instant(wall: now)
        let center = HeadsUpNotificationCenterStub()

        // 5 daily rules = 35 starts over 7 days, including:
        // - 08:05 exact (now + 300s -> must be skipped today, kept tomorrow!)
        // - 09:00 + 09:00 + 09:01 (within <= 60.0s anchored -> coalesce to 1 slot at 08:55)
        // - 09:01:01 via one-shot (61.0s after 09:00 -> keeps its own slot at 08:56:01)
        // - 14:00, 18:00, 21:00 daily to exceed 16 slots across 7 days.
        let oneShot61s = makeRule(
            id: "oneshot-61s",
            name: "OneShot",
            oneShot: FlintRuleWindow(
                start: iso("2027-01-15T09:01:01Z"),
                end: iso("2027-01-15T09:30:00Z")
            )
        )
        let rules: [FlintScheduleRule] = [
            makeRule(id: "exact-300", startHour: 8, startMinute: 5, endHour: 8, endMinute: 30),
            makeRule(id: "r-0900a", startHour: 9, startMinute: 0, endHour: 10, endMinute: 0),
            makeRule(id: "r-0900b", startHour: 9, startMinute: 0, endHour: 10, endMinute: 0),
            makeRule(id: "r-0901", startHour: 9, startMinute: 1, endHour: 10, endMinute: 0),
            oneShot61s,
            makeRule(id: "r-1400", startHour: 14, startMinute: 0, endHour: 15, endMinute: 0),
            makeRule(id: "r-1800", startHour: 18, startMinute: 0, endHour: 19, endMinute: 0),
            makeRule(id: "r-2100", startHour: 21, startMinute: 0, endHour: 22, endMinute: 0)
        ]

        let sut = makeNotifier(
            center: center,
            now: { now },
            instant: { nowInstant },
            schedules: { _ in rules }
        )
        drain(sut)
        sut.setPreBlockEnabled(true)
        drain(sut)

        let preBlockIDs = center.pending.filter { $0.hasPrefix(FlintCompletionNotifier.preBlockPrefix) }
        XCTAssertEqual(preBlockIDs.count, 16)

        // Exact 08:05 today (fireDate == 08:00 == now) must be skipped.
        let exact300ID = FlintCompletionNotifier.preBlockPrefix + String(Int(now.timeIntervalSince1970))
        XCTAssertFalse(preBlockIDs.contains(exact300ID))

        // 09:00 + 09:00 + 09:01 coalesce to 08:55; 09:01 (08:56) is absent; 09:01:01 (08:56:01) is kept!
        let id0855 = FlintCompletionNotifier.preBlockPrefix + String(Int(iso("2027-01-15T08:55:00Z").timeIntervalSince1970))
        let id0856 = FlintCompletionNotifier.preBlockPrefix + String(Int(iso("2027-01-15T08:56:00Z").timeIntervalSince1970))
        let id085601 = FlintCompletionNotifier.preBlockPrefix + String(Int(iso("2027-01-15T08:56:01Z").timeIntervalSince1970))
        XCTAssertTrue(preBlockIDs.contains(id0855))
        XCTAssertFalse(preBlockIDs.contains(id0856))
        XCTAssertTrue(preBlockIDs.contains(id085601))

        // Total Flint pending ceiling with 1 session + 1 break + 16 pre-block <= 18.
        let breakRec = try makeBreakRecord(id: "b1", acceptedAt: nowInstant, duration: 300)
        let session = FlintActiveSession(id: "s1", name: "S", startedAt: now,
                                         endsAt: now.addingTimeInterval(1800), breakLevel: .easy, monitorName: "m")
        let fullCenter = HeadsUpNotificationCenterStub()
        let fullSut = makeNotifier(
            center: fullCenter,
            now: { now },
            instant: { nowInstant },
            grants: { self.makeGrantState(records: [breakRec]) },
            schedules: { _ in rules }
        )
        drain(fullSut)
        fullSut.handle(.started(session, source: .manual, at: now))
        fullSut.setBreakEndingEnabled(true)
        fullSut.setPreBlockEnabled(true)
        drain(fullSut)
        XCTAssertLessThanOrEqual(fullCenter.pending.count, 18)
        XCTAssertEqual(fullCenter.pending.count, 18)
    }

    // MARK: - NOTIF-U08: Rule edits, Option A Strict Recovery Silence, overlapping rebuild, OFF->ON race

    func testU08PreBlockRuleEditsStrictRecoverySilenceOverlappingRebuildAndOffOnRaces() {
        let now = iso("2027-01-15T08:00:00Z")
        let nowInstant = instant(wall: now)
        let t1Rule = makeRule(id: "t1", oneShot: FlintRuleWindow(
            start: iso("2027-01-15T09:00:00Z"), end: iso("2027-01-15T10:00:00Z")))
        let t2Rule = makeRule(id: "t2", oneShot: FlintRuleWindow(
            start: iso("2027-01-15T11:00:00Z"), end: iso("2027-01-15T12:00:00Z")))
        let idT1 = FlintCompletionNotifier.preBlockPrefix + String(Int(iso("2027-01-15T08:55:00Z").timeIntervalSince1970))
        let idT2 = FlintCompletionNotifier.preBlockPrefix + String(Int(iso("2027-01-15T10:55:00Z").timeIntervalSince1970))

        // (a) + (b) Rule edit & Option A Strict Recovery Silence.
        do {
            let center = HeadsUpNotificationCenterStub()
            var rules = [t1Rule, t2Rule]
            var gate: FlintPassRecoveryGate = .enforcing
            let sut = makeNotifier(
                center: center, now: { now }, instant: { nowInstant },
                gate: { _ in gate }, schedules: { _ in rules }
            )
            drain(sut)
            sut.setPreBlockEnabled(true)
            drain(sut)
            XCTAssertEqual(Set(center.pending), [idT1, idT2])

            // Disable/delete t2 -> stale idT2 cancelled, idT1 kept.
            rules = [t1Rule]
            sut.rebuildPreBlockWarnings(at: now)
            drain(sut)
            XCTAssertEqual(center.pending, [idT1])
            XCTAssertTrue(center.cancelled.contains(idT2))

            // Option A Strict Recovery Silence: .suspended cancels ALL pre-block warnings even when
            // t1 starts AFTER recoveryEnd!
            gate = .suspended(until: iso("2027-01-15T08:15:00Z"))
            sut.rebuildPreBlockWarnings(at: now)
            drain(sut)
            XCTAssertTrue(center.pending.isEmpty)

            // Recovery ends -> rebuilds cleanly.
            gate = .enforcing
            rules = [t1Rule, t2Rule]
            sut.rebuildPreBlockWarnings(at: now)
            drain(sut)
            XCTAssertEqual(Set(center.pending), [idT1, idT2])
        }

        // (c) Overlapping Rebuild 1 {T1} + Rebuild 2 {T1, T2} while Rebuild 1 add(T1) is in flight -> T1 kept!
        do {
            let center = HeadsUpNotificationCenterStub()
            var rules = [t1Rule]
            var finishAddT1: ((Error?) -> Void)?
            let addT1Held = expectation(description: "add T1 held")
            center.onAdd = { req, completion in
                if req.identifier == idT1 && finishAddT1 == nil {
                    finishAddT1 = completion
                    addT1Held.fulfill()
                } else {
                    completion(nil)
                }
            }

            let sut = makeNotifier(center: center, now: { now }, instant: { nowInstant }, schedules: { _ in rules })
            drain(sut)
            sut.setPreBlockEnabled(true)
            wait(for: [addT1Held], timeout: 10)

            // Rebuild 2 desires {T1, T2} while Rebuild 1's add(T1) is still in flight.
            rules = [t1Rule, t2Rule]
            sut.rebuildPreBlockWarnings(at: now)
            drain(sut)

            // Now Rebuild 1's add(T1) finishes late -> MUST NOT cancel T1!
            finishAddT1?(nil)
            drain(sut)
            XCTAssertEqual(Set(center.pending), [idT1, idT2])
            XCTAssertFalse(center.cancelled.contains(idT1))
        }

        // (d) Toggle OFF -> immediate toggle ON while OFF's pendingIdentifiers is held -> new targets survive!
        do {
            let center = HeadsUpNotificationCenterStub()
            let sut = makeNotifier(center: center, now: { now }, instant: { nowInstant }, schedules: { _ in [t1Rule] })
            drain(sut)
            sut.setPreBlockEnabled(true)
            drain(sut)
            XCTAssertEqual(center.pending, [idT1])

            var releaseOffPending: (([String]) -> Void)?
            let offPendingHeld = expectation(description: "OFF pending held")
            center.onPending = { completion in
                if releaseOffPending == nil {
                    releaseOffPending = completion
                    offPendingHeld.fulfill()
                } else {
                    completion(center.pending)
                }
            }

            sut.setPreBlockEnabled(false)
            wait(for: [offPendingHeld], timeout: 10)

            // Re-enable immediately before OFF enumeration completes.
            sut.setPreBlockEnabled(true)
            drain(sut)

            // Release OFF's stale enumeration containing old + new IDs.
            let oldID = FlintCompletionNotifier.preBlockPrefix + "1799999000"
            releaseOffPending?([oldID, idT1, "unrelated.notification"])
            drain(sut)

            XCTAssertEqual(center.pending, [idT1])
            XCTAssertTrue(center.cancelled.contains(oldID))
            XCTAssertFalse(center.cancelled.contains(idT1))
            XCTAssertFalse(center.cancelled.contains("unrelated.notification"))
        }
    }

    // MARK: - NOTIF-U09: Lock Screen privacy parity (expanded Adj 7 assertions)

    func testU09LockScreenPrivacyZeroSensitiveStringsAndEmptyMetadata() throws {
        let now = iso("2027-01-15T08:00:00Z")
        let nowInstant = instant(wall: now)
        let center = HeadsUpNotificationCenterStub()
        let breakRec = try makeBreakRecord(id: "Instagram-twitter.com", acceptedAt: nowInstant, duration: 300)
        let sensitiveRule = makeRule(
            id: "LateNightBlock",
            name: "Instagram twitter.com Late Night Block",
            oneShot: FlintRuleWindow(start: iso("2027-01-15T09:00:00Z"), end: iso("2027-01-15T10:00:00Z"))
        )

        let sut = makeNotifier(
            center: center, now: { now }, instant: { nowInstant },
            grants: { self.makeGrantState(records: [breakRec]) },
            schedules: { _ in [sensitiveRule] }
        )
        drain(sut)
        sut.setBreakEndingEnabled(true)
        sut.setPreBlockEnabled(true)
        drain(sut)

        XCTAssertEqual(center.requests.count, 2)
        let breakReq = try XCTUnwrap(center.requests.first { $0.identifier.hasPrefix(FlintCompletionNotifier.breakEndingPrefix) })
        let preBlockReq = try XCTUnwrap(center.requests.first { $0.identifier.hasPrefix(FlintCompletionNotifier.preBlockPrefix) })

        XCTAssertEqual(breakReq.content.title, "Break ends in 1 minute")
        XCTAssertEqual(breakReq.content.body, "Protection resumes automatically when your break ends.")
        XCTAssertEqual(preBlockReq.content.title, "Scheduled block starts in 5 minutes")
        XCTAssertEqual(preBlockReq.content.body, "Open Flint if you need to check your upcoming schedule.")

        let forbidden = ["Instagram", "twitter.com", "Late Night Block", "LateNightBlock"]
        for req in [breakReq, preBlockReq] {
            let combined = req.content.title + " " + req.content.body
            for term in forbidden {
                XCTAssertFalse(combined.localizedCaseInsensitiveContains(term), "Leaked sensitive term: \(term)")
            }
            XCTAssertTrue(req.content.userInfo.isEmpty)
            XCTAssertTrue(req.content.subtitle.isEmpty)
            XCTAssertTrue(req.content.categoryIdentifier.isEmpty)
            XCTAssertTrue(req.content.threadIdentifier.isEmpty)
            XCTAssertTrue(req.content.attachments.isEmpty)
        }
    }

    // MARK: - NOTIF-U10: .appex isolation & unavailable storage / recovery preserve pending

    func testU10AppexIsolationAndUnavailableStorageOrRecoveryPreservePending() throws {
        let now = iso("2027-01-15T08:00:00Z")
        let nowInstant = instant(wall: now)

        // (a) .appex (isHost == false) makes 0 center/defaults calls.
        do {
            let extCenter = HeadsUpNotificationCenterStub()
            var grantsLoaded = false
            var schedulesLoaded = false
            let extSut = makeNotifier(
                center: extCenter, host: false, now: { now }, instant: { nowInstant },
                grants: { grantsLoaded = true; return FlintOrdinaryGrantState() },
                schedules: { _ in schedulesLoaded = true; return [] }
            )
            extSut.setBreakEndingEnabled(true)
            extSut.setPreBlockEnabled(true)
            extSut.reconcileBreakWarnings()
            extSut.rebuildPreBlockWarnings(at: now)
            extSut.reconcileHeadsUpWarnings(at: now)
            extSut.cancelAllBreakWarnings()
            extSut.cancelAllPreBlockWarnings()
            extSut.enableBreakEndingWithPermission { XCTAssertFalse($0) }
            extSut.enablePreBlockWithPermission { XCTAssertFalse($0) }
            drain(extSut)

            XCTAssertFalse(grantsLoaded)
            XCTAssertFalse(schedulesLoaded)
            XCTAssertFalse(extSut.isBreakEndingEnabled)
            XCTAssertFalse(extSut.isPreBlockEnabled)
            XCTAssertEqual(extCenter.statusCount, 0)
            XCTAssertEqual(extCenter.requestCount, 0)
            XCTAssertTrue(extCenter.requests.isEmpty)
            XCTAssertTrue(extCenter.cancelled.isEmpty)
        }

        // (b) + (c) Unavailable schedule storage or .unavailable recovery gate preserve last valid pending.
        do {
            let center = HeadsUpNotificationCenterStub()
            let validRule = makeRule(id: "r1", oneShot: FlintRuleWindow(
                start: iso("2027-01-15T09:00:00Z"), end: iso("2027-01-15T10:00:00Z")))
            let breakRec = try makeBreakRecord(id: "g1", acceptedAt: nowInstant, duration: 300)
            var schedulesAvailable: [FlintScheduleRule]? = [validRule]
            var grantsAvailable: FlintOrdinaryGrantState? = makeGrantState(records: [breakRec])
            var gate: FlintPassRecoveryGate = .enforcing

            let sut = makeNotifier(
                center: center, now: { now }, instant: { nowInstant },
                grants: { grantsAvailable }, gate: { _ in gate }, schedules: { _ in schedulesAvailable }
            )
            drain(sut)
            sut.setBreakEndingEnabled(true)
            sut.setPreBlockEnabled(true)
            drain(sut)
            let baselinePending = Set(center.pending)
            XCTAssertEqual(baselinePending.count, 2)

            // Schedules nil -> preserve pending.
            schedulesAvailable = nil
            sut.rebuildPreBlockWarnings(at: now)
            drain(sut)
            XCTAssertEqual(Set(center.pending), baselinePending)

            // Recovery gate .unavailable -> preserve pending.
            schedulesAvailable = [validRule]
            gate = .unavailable
            sut.rebuildPreBlockWarnings(at: now)
            drain(sut)
            XCTAssertEqual(Set(center.pending), baselinePending)

            // Grants nil -> preserve pending.
            grantsAvailable = nil
            sut.reconcileBreakWarnings()
            drain(sut)
            XCTAssertEqual(Set(center.pending), baselinePending)
            XCTAssertTrue(center.cancelled.isEmpty)
        }
    }

    // MARK: - NOTIF-U11: DST spring-forward / fall-back, TZ travel, overnight, one-shot

    func testU11DSTTimezoneOvernightAndOneShotProjections() throws {
        // 1. DST spring-forward (2026-03-08 America/New_York: 02:00 EST -> 03:00 EDT).
        // 06:00Z = 01:00 EST on 2026-03-08.
        let springNow = iso("2026-03-08T06:00:00Z")
        let springInstant = instant(wall: springNow)
        let springClock = makeClock(wall: springNow)

        // 02:30-04:00 -> shifts to 03:30-04:00 EDT -> fireDate 03:25 EDT (07:25Z).
        let rule0230 = makeRule(id: "sf-0230", startHour: 2, startMinute: 30, endHour: 4, endMinute: 0,
                                daysOfWeek: [1], timeZoneID: "America/New_York") // Sunday
        let slots0230 = FlintPreBlockSchedulePlanner.plan(rules: [rule0230], now: springNow,
                                                          instant: springInstant, clock: springClock, isArmable: { _ in true })
        XCTAssertEqual(slots0230.first?.fireDate, iso("2026-03-08T07:25:00Z"))

        // 02:00-03:30 -> shifts to 03:00-03:30 EDT (07:00Z) -> fireDate 01:55 EST (06:55Z).
        let rule0200 = makeRule(id: "sf-0200", startHour: 2, startMinute: 0, endHour: 3, endMinute: 30,
                                daysOfWeek: [1], timeZoneID: "America/New_York")
        let slots0200 = FlintPreBlockSchedulePlanner.plan(rules: [rule0200], now: springNow,
                                                          instant: springInstant, clock: springClock, isArmable: { _ in true })
        XCTAssertEqual(slots0200.first?.fireDate, iso("2026-03-08T06:55:00Z"))

        // Collapsed spring-forward window (02:30-03:15 -> start 03:30 > end 03:15) skipped on Sunday;
        // Monday 2026-03-09 still projects at 02:25 EDT (06:25Z).
        let collapsed = makeRule(id: "sf-collapsed", startHour: 2, startMinute: 30, endHour: 3, endMinute: 15,
                                 daysOfWeek: [], timeZoneID: "America/New_York")
        let collapsedSlots = FlintPreBlockSchedulePlanner.plan(rules: [collapsed], now: springNow,
                                                               instant: springInstant, clock: springClock, isArmable: { _ in true })
        XCTAssertEqual(collapsedSlots.first?.fireDate, iso("2026-03-09T06:25:00Z"))

        // 2. DST fall-back (2026-11-01 America/New_York: 02:00 EDT -> 01:00 EST).
        // 04:00Z = 00:00 EDT on 2026-11-01.
        // 01:02-03:00 uses .first 01:02 EDT (05:02Z) -> fireDate 00:57 EDT (04:57Z).
        let fallNow = iso("2026-11-01T04:00:00Z")
        let fallRule = makeRule(id: "fb-0102", startHour: 1, startMinute: 2, endHour: 3, endMinute: 0,
                                daysOfWeek: [1], timeZoneID: "America/New_York")
        let fallSlots = FlintPreBlockSchedulePlanner.plan(rules: [fallRule], now: fallNow,
                                                          instant: instant(wall: fallNow),
                                                          clock: makeClock(wall: fallNow), isArmable: { _ in true })
        XCTAssertEqual(fallSlots.first?.fireDate, iso("2026-11-01T04:57:00Z"))

        // 3. Timezone handling: locked protection.timeZoneID stays in its saved zone regardless of
        //    the host timezone; legacy protection == nil follows TimeZone.current.
        let travelNow = iso("2027-01-15T06:00:00Z") // Before 09:00 in UTC, EST, and PST
        let lockedNY = makeRule(id: "locked-ny", startHour: 9, endHour: 10, daysOfWeek: [6], timeZoneID: "America/New_York")
        let lockedLA = makeRule(id: "locked-la", startHour: 9, endHour: 10, daysOfWeek: [6], timeZoneID: "America/Los_Angeles")
        let legacyNil = makeRule(id: "legacy-nil", startHour: 9, endHour: 10, daysOfWeek: [6], timeZoneID: nil)

        let nySlots = FlintPreBlockSchedulePlanner.plan(rules: [lockedNY], now: travelNow,
                                                        instant: instant(wall: travelNow),
                                                        clock: makeClock(wall: travelNow), isArmable: { _ in true })
        let laSlots = FlintPreBlockSchedulePlanner.plan(rules: [lockedLA], now: travelNow,
                                                        instant: instant(wall: travelNow),
                                                        clock: makeClock(wall: travelNow), isArmable: { _ in true })
        let legacySlots = FlintPreBlockSchedulePlanner.plan(rules: [legacyNil], now: travelNow,
                                                            instant: instant(wall: travelNow),
                                                            clock: makeClock(wall: travelNow), isArmable: { _ in true })
        XCTAssertEqual(nySlots.first?.fireDate, iso("2027-01-15T13:55:00Z"), "locked NY timeZoneID stays at 08:55 EST")
        XCTAssertEqual(laSlots.first?.fireDate, iso("2027-01-15T16:55:00Z"), "locked LA timeZoneID stays at 08:55 PST")

        var currentCal = Calendar(identifier: .gregorian)
        currentCal.timeZone = TimeZone.current
        let currentStart = try XCTUnwrap(
            FlintScheduleWindow.resolve(legacyNil.schedule, at: travelNow, calendar: currentCal)?.upcoming.first?.start
        )
        XCTAssertEqual(
            legacySlots.first?.fireDate,
            currentStart.addingTimeInterval(-FlintCompletionNotifier.preBlockLeadTime),
            "legacy nil protection follows TimeZone.current"
        )

        // 4. Overnight 22:00-07:00 UTC: active at 01:00 skips active tail; at 21:57 (<= 300s) skips tonight.
        let overnight = makeRule(id: "overnight", startHour: 22, endHour: 7, daysOfWeek: [], timeZoneID: "UTC")
        let at0100 = iso("2027-01-15T01:00:00Z")
        let slots0100 = FlintPreBlockSchedulePlanner.plan(rules: [overnight], now: at0100,
                                                          instant: instant(wall: at0100),
                                                          clock: makeClock(wall: at0100), isArmable: { _ in true })
        XCTAssertEqual(slots0100.first?.fireDate, iso("2027-01-15T21:55:00Z"))

        let at2157 = iso("2027-01-15T21:57:00Z")
        let slots2157 = FlintPreBlockSchedulePlanner.plan(rules: [overnight], now: at2157,
                                                          instant: instant(wall: at2157),
                                                          clock: makeClock(wall: at2157), isArmable: { _ in true })
        XCTAssertEqual(slots2157.first?.fireDate, iso("2027-01-16T21:55:00Z"))

        // 5. One-shot bounds: within (now+300s, now+7d] vs <= 300s vs finished vs > 7d.
        let oneShotNow = iso("2027-01-15T08:00:00Z")
        let osWithin = makeRule(id: "os-ok", oneShot: FlintRuleWindow(
            start: oneShotNow.addingTimeInterval(3600), end: oneShotNow.addingTimeInterval(7200)))
        let osTooSoon = makeRule(id: "os-soon", oneShot: FlintRuleWindow(
            start: oneShotNow.addingTimeInterval(300), end: oneShotNow.addingTimeInterval(3600)))
        let osFinished = makeRule(id: "os-done", oneShot: FlintRuleWindow(
            start: oneShotNow.addingTimeInterval(-7200), end: oneShotNow.addingTimeInterval(-3600)))
        let osTooFar = makeRule(id: "os-far", oneShot: FlintRuleWindow(
            start: oneShotNow.addingTimeInterval(7 * 86_400 + 60), end: oneShotNow.addingTimeInterval(7 * 86_400 + 3660)))

        let osSlots = FlintPreBlockSchedulePlanner.plan(
            rules: [osWithin, osTooSoon, osFinished, osTooFar],
            now: oneShotNow,
            instant: instant(wall: oneShotNow),
            clock: makeClock(wall: oneShotNow),
            isArmable: { _ in true }
        )
        XCTAssertEqual(osSlots.count, 1)
        XCTAssertEqual(osSlots.first?.fireDate, oneShotNow.addingTimeInterval(3300))
    }

    // MARK: - NOTIF-U12: pendingEditDelay, un-armable, invalid, and sleep.* exclusion

    func testU12PendingEditDelayUnarmableAndSleepRulesExcluded() {
        let now = iso("2027-01-15T08:00:00Z")
        let nowInstant = instant(wall: now, monotonic: 10_000)
        let clock = makeClock(wall: now, monotonic: 10_000)

        let validAnchor = FlintEditDelayAnchor(duration: 3600, remainingSeconds: 3600, instant: nowInstant)
        let readyDelete = FlintPendingEditDelay(action: .delete, baseRevision: 1, snapshot: nil,
                                                fingerprint: "fp1", anchor: validAnchor, status: .readyForHostDelete)
        let vetoedDelete = FlintPendingEditDelay(action: .delete, baseRevision: 1, snapshot: nil,
                                                 fingerprint: "fp2", anchor: validAnchor, status: .deleteVetoed)
        let countingDown = FlintPendingEditDelay(action: .turnOff, baseRevision: 1, snapshot: Data("{}".utf8),
                                                 fingerprint: "fp3", anchor: validAnchor, status: .countingDown)

        // (a) pendingEditDelay rules:
        let ruleReadyDelete = makeRule(id: "ed-ready", startHour: 8, startMinute: 30, endHour: 9, endMinute: 0,
                                       pendingEditDelay: readyDelete)
        let ruleVetoed = makeRule(id: "ed-vetoed", startHour: 8, startMinute: 30, endHour: 9, endMinute: 0,
                                  pendingEditDelay: vetoedDelete)
        let ruleCorrupt = makeRule(id: "ed-corrupt", startHour: 8, startMinute: 30, endHour: 9, endMinute: 0,
                                   pendingEditDelay: .corruptSentinel)
        // Matures at 09:00Z: start at 08:30Z (< 09:00Z) KEPT; tomorrow 08:30Z (>= 09:00Z) EXCLUDED!
        let ruleBeforeMaturity = makeRule(id: "ed-before", startHour: 8, startMinute: 30, endHour: 8, endMinute: 45,
                                          pendingEditDelay: countingDown)
        // Matures at 09:00Z: start at exact 09:00Z (>= 09:00Z) EXCLUDED!
        let ruleAtMaturity = makeRule(id: "ed-at", startHour: 9, startMinute: 0, endHour: 10, endMinute: 0,
                                      pendingEditDelay: countingDown)

        let delaySlots = FlintPreBlockSchedulePlanner.plan(
            rules: [ruleReadyDelete, ruleVetoed, ruleCorrupt, ruleBeforeMaturity, ruleAtMaturity],
            now: now, instant: nowInstant, clock: clock, isArmable: { _ in true }
        )
        XCTAssertEqual(delaySlots.count, 1)
        XCTAssertEqual(delaySlots.first?.fireDate, iso("2027-01-15T08:25:00Z"))

        // (b) Un-armable, validationIssue != nil, and invalid timeAnchor produce 0 warnings.
        let unarmable = makeRule(id: "empty-selection", startHour: 10, endHour: 11)
        let invalidHour = makeRule(id: "bad-hour", startHour: 25, endHour: 11)
        let badAnchor = makeRule(id: "bad-anchor", startHour: 10, endHour: 11, timeAnchor: .unavailable)
        let badSlots = FlintPreBlockSchedulePlanner.plan(
            rules: [unarmable, invalidHour, badAnchor],
            now: now, instant: nowInstant, clock: clock,
            isArmable: { $0.id != "empty-selection" }
        )
        XCTAssertTrue(badSlots.isEmpty)

        // Live default isArmable rejects empty block-list FamilyActivitySelection.
        let emptySelectionSlots = FlintPreBlockSchedulePlanner.plan(
            rules: [unarmable], now: now, instant: nowInstant, clock: clock
        )
        XCTAssertTrue(emptySelectionSlots.isEmpty)

        // (c) All sleep.* rules (sleep.night and sleep.morning) excluded in v1.
        let sleepNight = makeRule(id: FlintSleepRulesController.nightID, startHour: 22, endHour: 7)
        let sleepMorning = makeRule(id: FlintSleepRulesController.morningID, startHour: 7, endHour: 8)
        let sleepSlots = FlintPreBlockSchedulePlanner.plan(
            rules: [sleepNight, sleepMorning],
            now: now, instant: nowInstant, clock: clock, isArmable: { _ in true }
        )
        XCTAssertTrue(sleepSlots.isEmpty)
    }

    // MARK: - NOTIF-S05: Settings model canToggle, denied visual-OFF binding, a11y metadata, NOTIF-P04 restore

    @MainActor
    func testS05SettingsModelCanToggleDeniedVisualOffAndAccessibilityContract() throws {
        // Pure canToggle matrix
        XCTAssertFalse(CompletionNotificationSettingsModel.canToggle(status: nil, isRequesting: false))
        XCTAssertFalse(CompletionNotificationSettingsModel.canToggle(status: .denied, isRequesting: false))
        XCTAssertTrue(CompletionNotificationSettingsModel.canToggle(status: .notDetermined, isRequesting: false))
        XCTAssertTrue(CompletionNotificationSettingsModel.canToggle(status: .authorized, isRequesting: false))
        XCTAssertTrue(CompletionNotificationSettingsModel.canToggle(status: .provisional, isRequesting: false))
        XCTAssertTrue(CompletionNotificationSettingsModel.canToggle(status: .ephemeral, isRequesting: false))
        XCTAssertFalse(CompletionNotificationSettingsModel.canToggle(status: .authorized, isRequesting: true))
        XCTAssertFalse(CompletionNotificationSettingsModel.canToggle(status: .notDetermined, isRequesting: true))
        let unknown = try XCTUnwrap(UNAuthorizationStatus(rawValue: 999))
        XCTAssertFalse(CompletionNotificationSettingsModel.canToggle(status: unknown, isRequesting: false))

        // Exact accessibility IDs and hints
        XCTAssertEqual(CompletionNotificationSettingsModel.breakEndingAccessibilityID, "settings.notifications.breakEnding.toggle")
        XCTAssertEqual(CompletionNotificationSettingsModel.preBlockAccessibilityID, "settings.notifications.preBlock.toggle")
        XCTAssertEqual(CompletionNotificationSettingsModel.settingsLinkAccessibilityID, "settings.completionNotifications.settings")
        XCTAssertEqual(
            CompletionNotificationSettingsModel.breakEndingHint(status: .notDetermined, canToggle: true),
            "Off by default. Sends a local alert 1 minute before a 5-minute break ends."
        )
        XCTAssertEqual(
            CompletionNotificationSettingsModel.breakEndingHint(status: .denied, canToggle: false),
            "Unavailable while iOS notifications are off. Use Open iOS Settings below."
        )
        XCTAssertEqual(
            CompletionNotificationSettingsModel.preBlockHint(status: .authorized, canToggle: true),
            "Off by default. Sends a local alert 5 minutes before a scheduled block starts."
        )
        XCTAssertEqual(
            CompletionNotificationSettingsModel.preBlockHint(status: .denied, canToggle: false),
            "Unavailable while iOS notifications are off. Use Open iOS Settings below."
        )

        // Prior opted-in breakEnding preference + revoked OS permission (.denied):
        // visual toggle MUST render OFF while stored preference stays true, then restore ON
        // and reconcile when returning from iOS Settings (.authorized) without flipping default-OFF preBlock!
        let center = HeadsUpNotificationCenterStub()
        center.status = .denied
        defaults.set(true, forKey: FlintCompletionNotifier.breakEndingPreferenceKey)
        let nowInstant = instant()
        let breakRec = try makeBreakRecord(id: "g-restore", acceptedAt: nowInstant, duration: 300)
        let sut = makeNotifier(center: center, instant: { nowInstant }, grants: { self.makeGrantState(records: [breakRec]) })
        drain(sut)

        let model = CompletionNotificationSettingsModel(notifier: sut)
        model.refresh()
        let settledDenied = expectation(description: "denied refresh")
        DispatchQueue.main.async { settledDenied.fulfill() }
        wait(for: [settledDenied], timeout: 5)

        XCTAssertEqual(model.status, .denied)
        XCTAssertFalse(model.canToggle)
        XCTAssertTrue(model.breakEndingEnabled, "stored preference retained")
        XCTAssertFalse(model.breakEndingIsOn, "visually OFF while OS permission denied")
        XCTAssertFalse(model.preBlockEnabled)
        XCTAssertFalse(model.preBlockIsOn)
        XCTAssertTrue(model.showsSettingsLink)

        // User enables notifications in iOS Settings and returns to Flint (NOTIF-P04).
        center.status = .authorized
        model.refresh()
        let settledAuthorized = expectation(description: "authorized refresh")
        DispatchQueue.main.async { settledAuthorized.fulfill() }
        wait(for: [settledAuthorized], timeout: 5)
        drain(sut)

        XCTAssertTrue(model.canToggle)
        XCTAssertTrue(model.breakEndingIsOn, "previously opted-in pref restores visually ON")
        XCTAssertFalse(model.preBlockIsOn, "default-OFF pref must not auto-flip to ON")
        XCTAssertEqual(center.pending, ["flint.break.ending.g-restore"])
    }

    // MARK: - NOTIF-S06: Midnight break boundary (23:57 -> 00:02 fires at 00:01 next day UTC)

    func testS06MidnightBreakBoundaryUsesUTCGregorianNextDayTrigger() throws {
        let midnightEve = iso("2026-12-28T23:57:00Z")
        let nowInstant = instant(wall: midnightEve, monotonic: 20_000)
        let breakRec = try makeBreakRecord(id: "midnight-break", acceptedAt: nowInstant, duration: 300)
        let center = HeadsUpNotificationCenterStub()
        let sut = makeNotifier(
            center: center,
            now: { midnightEve },
            instant: { nowInstant },
            grants: { self.makeGrantState(records: [breakRec]) }
        )
        drain(sut)
        sut.setBreakEndingEnabled(true)
        drain(sut)

        let req = try XCTUnwrap(center.requests.last)
        XCTAssertEqual(req.identifier, "flint.break.ending.midnight-break")
        let trigger = try XCTUnwrap(req.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(trigger.dateComponents.year, 2026)
        XCTAssertEqual(trigger.dateComponents.month, 12)
        XCTAssertEqual(trigger.dateComponents.day, 29)
        XCTAssertEqual(trigger.dateComponents.hour, 0)
        XCTAssertEqual(trigger.dateComponents.minute, 1)
        XCTAssertEqual(trigger.dateComponents.second, 0)
        XCTAssertEqual(try triggerDate(of: req), iso("2026-12-29T00:01:00Z"))
    }
}

private final class HeadsUpNotificationCenterStub: FlintNotificationCenter {
    var status: UNAuthorizationStatus = .authorized
    var grantOnRequest = true
    var requestCount = 0
    var statusCount = 0
    var pending: [String] = []
    var requests: [UNNotificationRequest] = []
    var cancelled: [String] = []
    var onStatus: ((@escaping (UNAuthorizationStatus) -> Void) -> Void)?
    var onAdd: ((UNNotificationRequest, @escaping (Error?) -> Void) -> Void)?
    var onCancel: (([String]) -> Void)?
    var onPending: ((@escaping ([String]) -> Void) -> Void)?

    func authorizationStatus(_ completion: @escaping (UNAuthorizationStatus) -> Void) {
        statusCount += 1
        if let onStatus { onStatus(completion) } else { completion(status) }
    }

    func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        requestCount += 1
        if grantOnRequest { status = .authorized } else { status = .denied }
        completion(grantOnRequest)
    }

    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) {
        requests.append(request)
        pending.removeAll { $0 == request.identifier }
        pending.append(request.identifier)
        if let onAdd { onAdd(request, completion) } else { completion(nil) }
    }

    func cancel(_ identifiers: [String]) {
        cancelled.append(contentsOf: identifiers)
        pending.removeAll { identifiers.contains($0) }
        onCancel?(identifiers)
    }

    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void) {
        if let onPending { onPending(completion) } else { completion(pending) }
    }
}
