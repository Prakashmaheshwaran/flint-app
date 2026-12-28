import XCTest
import CryptoKit
import FamilyControls
import ManagedSettings
import DeviceActivity
import UserNotifications
@testable import FlintCore

/// Host/unit test suite covering all 14 Core acceptance cases (`EXT-U01..EXT-U14`), all 11
/// anti-bypass invariants (`INV-E1..INV-E11`), and all 8 Scout Core-seam pre-review adjustments
/// for Add-Only Tightening Batch 2: Monotonic Active-Session Duration Extension.
/// Uses fake OS seams only — never boots a simulator or claims physical-device Screen Time proof.
final class FlintSessionExtensionTests: XCTestCase {

    private var shield: ExtFakeShield!
    private var registrar: ExtFakeRegistrar!
    private var store: ExtFakeStore!
    private var clock: ExtFakeClock!
    private var authorized = true
    private var preferences: FlintTestPreferences!
    private var defaults: UserDefaults!
    private var ledgerDirectory: URL!
    private var ledgerAvailable = true
    private var publications = 0
    private var removalGuardReconciles = 0
    private var removalGuardOffPendingFlag = false
    private var orderLog: [String] = []

    override func setUp() {
        super.setUp()
        shield = ExtFakeShield()
        registrar = ExtFakeRegistrar()
        store = ExtFakeStore()
        clock = ExtFakeClock()
        authorized = true
        preferences = FlintTestPreferences()
        defaults = preferences.defaults
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-extend-\(UUID().uuidString)", isDirectory: true)
        ledgerAvailable = true
        publications = 0
        removalGuardReconciles = 0
        removalGuardOffPendingFlag = false
        orderLog = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: ledgerDirectory)
        preferences.finish()
        super.tearDown()
    }

    private func makeController(
        storeAvailable: Bool = true,
        customStore: FlintSessionStateStoring? = nil,
        reconcilePass: @escaping () -> Bool = { true },
        recoveryGate: @escaping () -> FlintPassRecoveryGate = { .enforcing },
        transitionLock: (() -> FlintSessionTransitionLock?)? = nil,
        requiresTransitionLock: Bool = false,
        captureRemovalGuard: @escaping () -> Bool = { false },
        onPublish: (() -> Void)? = nil
    ) -> FlintSessionController {
        let storeRef = customStore ?? self.store!
        let defaultsRef = self.defaults
        let dir = self.ledgerDirectory!
        let flintClock = clock.flintClock
        var env = FlintSessionEnvironment(
            store: { storeAvailable ? storeRef : nil },
            shield: shield,
            webRestrictions: ExtNoWebRestrictions(),
            registrar: registrar,
            isAuthorized: { [unowned self] in self.authorized },
            clock: flintClock,
            healthDefaults: { defaultsRef },
            ledger: { [unowned self] in
                guard self.ledgerAvailable else { return nil }
                return FlintProtectionLedger(
                    directory: dir,
                    clock: flintClock,
                    initializedMarker: { nil },
                    setInitializedMarker: { _ in },
                    migrate: { $0.importLegacyPass(.absent, at: $1) }
                )
            },
            publishStatus: { [unowned self] in
                self.publications += 1
                self.orderLog.append("publish")
                onPublish?()
            },
            transitionLock: transitionLock ?? { FlintSessionTransitionLock(directory: dir, timeout: 0.15) },
            monitorLockTimeout: 1,
            wait: { [unowned self] in self.clock.advance($0) },
            reconcileEmergencyPass: reconcilePass,
            prepareNewSession: { _ in .success(()) },
            recoveryGate: recoveryGate,
            captureRemovalGuard: captureRemovalGuard,
            removalGuardOffPending: { [unowned self] in self.removalGuardOffPendingFlag },
            reconcileRemovalGuard: { [unowned self] in self.removalGuardReconciles += 1 }
        )
        env.requiresTransitionLock = requiresTransitionLock
        return FlintSessionController(environment: env)
    }

    private func ledger() -> FlintProtectionLedger {
        FlintProtectionLedger(
            directory: ledgerDirectory,
            clock: clock.flintClock,
            initializedMarker: { nil },
            setInitializedMarker: { _ in },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )
    }

    private func token<Token: Decodable>(_ sentinel: String) throws -> Token {
        let data = try JSONSerialization.data(
            withJSONObject: ["data": Data(sentinel.utf8).base64EncodedString()]
        )
        return try JSONDecoder().decode(Token.self, from: data)
    }

    private func selection(
        apps: [String] = [],
        categories: [String] = [],
        webs: [String] = [],
        includeEntireCategory: Bool = false
    ) throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection(includeEntireCategory: includeEntireCategory)
        sel.applicationTokens = try Set(apps.map { try token($0) as ApplicationToken })
        sel.categoryTokens = try Set(categories.map { try token($0) as ActivityCategoryToken })
        sel.webDomainTokens = try Set(webs.map { try token($0) as WebDomainToken })
        return sel
    }

    @discardableResult
    private func startSession(
        _ c: FlintSessionController,
        selection: FamilyActivitySelection,
        minutes: Double = 30,
        level: BreakLevel = .hardcore,
        pomodoro: FlintPomodoroPlan? = nil,
        allowList: Bool = false
    ) throws -> FlintActiveSession {
        try c.startBlockNow(
            selection: selection,
            duration: minutes * 60,
            breakLevel: level,
            name: pomodoro == nil ? "Focus" : "Pomodoro",
            source: pomodoro == nil ? .manual : .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: pomodoro,
            allowList: allowList
        )
    }

    // MARK: - EXT-U01: Timed Block List extension (Hardcore + Easy/Harder), commitments & removal guard

    func testEXTU01_ExtendBlockListHardcorePreservesCommitmentsAndReconcilesRemovalGuard() throws {
        // Enable allFiniteGuard preference so the started session captures both removalGuard and allFiniteGuard.
        let consentID = UUID()
        let finitePref = FlintRemovalGuardPreference(
            enabled: true,
            disclosedAt: clock.now.addingTimeInterval(-60),
            disclosureVersion: FlintRemovalGuardPreference.currentDisclosureVersion,
            deferredOffUntil: nil,
            consentID: consentID
        )
        try FlintRemovalGuardPreference.Store(
            defaults: defaults,
            key: FlintRemovalGuardPreference.allActiveBlocksKey
        ).save(finitePref)
        let hardcorePref = FlintRemovalGuardPreference(
            enabled: true,
            disclosedAt: clock.now.addingTimeInterval(-60),
            disclosureVersion: FlintRemovalGuardPreference.currentDisclosureVersion,
            deferredOffUntil: nil,
            consentID: UUID()
        )
        try FlintRemovalGuardPreference.Store(
            defaults: defaults,
            key: FlintRemovalGuardPreference.key
        ).save(hardcorePref)

        let c = makeController(captureRemovalGuard: { true })
        let frozen = try selection(apps: ["AppA"], categories: ["Cat1"], webs: ["Web1"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .hardcore)
        let oldEnd = try XCTUnwrap(active.endsAt)
        let oldPlanned = try XCTUnwrap(active.plannedDuration)
        let oldRevision = try XCTUnwrap(try ledger().peek().get().sessionAuthority?.revision)

        // Seed both lastArmFailure (must clear) and lastRefusal (must stay preserved — Adjustment 8).
        let seededRefusal = FlintSessionHealth.Refusal(
            action: .stop,
            sessionName: active.name,
            reason: "Hardcore session",
            at: clock.now
        )
        var health = FlintSessionHealth.load(from: defaults)
        health.lastArmFailure = .init(sessionName: active.name, reason: "prior_transient_error", at: clock.now)
        health.lastRefusal = seededRefusal
        health.save(to: defaults)

        let beforeReconciles = removalGuardReconciles
        let startWholeSecond = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: clock.now)

        let outcome = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 30)
        guard case let .extended(extended, previousEndsAt, addedMinutes) = outcome else {
            return XCTFail("Expected .extended, got \(outcome)")
        }
        XCTAssertEqual(previousEndsAt, oldEnd)
        XCTAssertEqual(addedMinutes, 30)
        XCTAssertEqual(extended.endsAt, oldEnd.addingTimeInterval(1800))
        XCTAssertEqual(try XCTUnwrap(extended.plannedDuration), oldPlanned + 1800, accuracy: 0.001)
        XCTAssertEqual(extended.lastRearmAt, startWholeSecond)

        // Verify wake plan exactness (`validSessionWake` uses lastRearmAt + usesEndWarning — Adjustment 4).
        let expectedPlan = FlintSessionAutoClearPlan.make(
            start: startWholeSecond,
            end: try XCTUnwrap(extended.endsAt),
            calendar: clock.calendar,
            strategy: .endWarning
        )
        XCTAssertEqual(extended.usesEndWarning, expectedPlan.usesEndWarning)
        XCTAssertEqual(registrar.plans[extended.monitorName], expectedPlan)
        XCTAssertFalse(registrar.registeredActivityNames().contains(active.monitorName))
        XCTAssertTrue(registrar.registeredActivityNames().contains(extended.monitorName))

        // Immutable commitment fields preserved (INV-E2).
        XCTAssertEqual(extended.id, active.id)
        XCTAssertEqual(extended.name, active.name)
        XCTAssertEqual(extended.startedAt, active.startedAt)
        XCTAssertEqual(extended.breakLevel, .hardcore)
        XCTAssertEqual(extended.allowListMode, active.allowListMode)
        XCTAssertEqual(extended.removalGuard, true)
        XCTAssertEqual(extended.allFiniteGuard, consentID)
        XCTAssertEqual(extended.hardcoreGeneration, active.hardcoreGeneration)
        XCTAssertEqual(extended.monotonicStart, active.monotonicStart)
        XCTAssertEqual(extended.bootSessionID, active.bootSessionID)
        XCTAssertEqual(extended.origin, active.origin)
        XCTAssertEqual(extended.startRequestID, active.startRequestID)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), frozen)
        XCTAssertEqual(store.loadActiveSession(), extended)

        // Authority revision incremented by 1; removal guard reconciled; lastArmFailure cleared while lastRefusal preserved.
        let newRevision = try XCTUnwrap(try ledger().peek().get().sessionAuthority?.revision)
        XCTAssertEqual(newRevision, oldRevision + 1)
        XCTAssertEqual(removalGuardReconciles, beforeReconciles + 1)

        let updatedHealth = FlintSessionHealth.load(from: defaults)
        XCTAssertNil(updatedHealth.lastArmFailure)
        XCTAssertEqual(updatedHealth.lastRefusal, seededRefusal)
    }

    // MARK: - EXT-U02: Timed Allow List session extension

    func testEXTU02_ExtendTimedAllowListSession() throws {
        let c = makeController()
        let allowed = try selection(apps: ["Phone", "Messages"])
        let active = try startSession(c, selection: allowed, minutes: 20, level: .harder, allowList: true)
        let oldEnd = try XCTUnwrap(active.endsAt)

        let outcome = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 15)
        guard case let .extended(extended, previousEndsAt, addedMinutes) = outcome else {
            return XCTFail("Expected .extended, got \(outcome)")
        }
        XCTAssertEqual(previousEndsAt, oldEnd)
        XCTAssertEqual(addedMinutes, 15)
        XCTAssertEqual(extended.allowListMode, true)
        XCTAssertTrue(extended.isAllowList)
        XCTAssertEqual(extended.endsAt, oldEnd.addingTimeInterval(900))
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), allowed)
        XCTAssertTrue(registrar.registeredActivityNames().contains(extended.monitorName))
        XCTAssertFalse(registrar.registeredActivityNames().contains(active.monitorName))
    }

    // MARK: - EXT-U03: Non-positive durations rejected with zero mutation

    func testEXTU03_RejectsNonPositiveDurations() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .easy)
        let revBefore = try ledger().peek().get().sessionAuthority?.revision
        let monitorsBefore = registrar.registeredActivityNames()

        for invalid in [0, -1, -15, Int.min] {
            XCTAssertEqual(
                c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: invalid),
                .nonPositiveDuration
            )
        }
        XCTAssertEqual(try ledger().peek().get().sessionAuthority?.revision, revBefore)
        XCTAssertEqual(store.loadActiveSession(), active)
        XCTAssertEqual(registrar.registeredActivityNames(), monitorsBefore)
    }

    // MARK: - EXT-U04: 23h 59m cap on non-DST day

    func testEXTU04_Enforces23h59mDurationCapNonDST() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])
        // Start a 23h 31m session, advance 30s -> 23h 30m 30s remaining -> maxAddableMinutes == 28.
        let active = try startSession(c, selection: frozen, minutes: 23 * 60 + 31, level: .hardcore)
        clock.advance(30)
        let startBefore = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: clock.now)
        let maxAddable = FlintSessionExtensionMath.maxAddableMinutes(for: active, clock: clock.flintClock)
        XCTAssertEqual(maxAddable, 28)

        let beforeMonitor = active.monitorName
        let refused = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 30)
        XCTAssertEqual(refused, .durationCapExceeded(maxAddableMinutes: 28, maxDurationMinutes: 1439))
        XCTAssertEqual(store.loadActiveSession()?.monitorName, beforeMonitor)

        let accepted = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 28)
        guard case let .extended(extended, _, added) = accepted else {
            return XCTFail("Expected .extended for 28 min, got \(accepted)")
        }
        XCTAssertEqual(added, 28)
        let newEnd = try XCTUnwrap(extended.endsAt)
        XCTAssertLessThanOrEqual(newEnd.timeIntervalSince(startBefore), FlintSessionAutoClearPlan.maximumDuration)

        // B1 regression: fractional-second wall clock near 23h 59m cap (`tStart + 14*60 + 59.5`)
        // must never advertise +15m when `newRemaining == 86,340.5 > 86,340.0` (authority cap).
        tearDown(); setUp()
        let cFrac = makeController()
        let fracSession = try startSession(cFrac, selection: frozen, minutes: 23 * 60 + 59, level: .hardcore)
        clock.advance(14 * 60 + 59.5)
        XCTAssertEqual(
            FlintSessionExtensionMath.maxAddableMinutes(for: fracSession, clock: clock.flintClock),
            14
        )
        XCTAssertEqual(
            cFrac.extendActiveSession(expectedSessionID: fracSession.id, additionalMinutes: 15),
            .durationCapExceeded(maxAddableMinutes: 14, maxDurationMinutes: 1439)
        )
        let fracAccepted = cFrac.extendActiveSession(expectedSessionID: fracSession.id, additionalMinutes: 14)
        guard case let .extended(fracExtended, _, fracAdded) = fracAccepted else {
            return XCTFail("Expected .extended for 14 min on fractional clock, got \(fracAccepted)")
        }
        XCTAssertEqual(fracAdded, 14)
        XCTAssertLessThanOrEqual(
            try XCTUnwrap(fracExtended.remainingCheckpoint?.remaining),
            FlintSessionAutoClearPlan.maximumDuration
        )
    }

    // MARK: - EXT-U05: Open-ended and Pomodoro sessions rejected

    func testEXTU05_RejectsOpenEndedAndPomodoroSessions() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])

        let openEnded = try startSession(c, selection: frozen, minutes: 0, level: .easy)
        XCTAssertNil(openEnded.endsAt)
        XCTAssertEqual(
            c.extendActiveSession(expectedSessionID: openEnded.id, additionalMinutes: 15),
            .openEndedSession
        )
        XCTAssertEqual(store.loadActiveSession(), openEnded)

        _ = c.requestStop(confirmed: true)
        let plan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 3))
        let pomo = try startSession(c, selection: frozen, minutes: Double(plan.totalMinutes), level: .hardcore, pomodoro: plan)
        XCTAssertEqual(
            c.extendActiveSession(expectedSessionID: pomo.id, additionalMinutes: 15),
            .notAllowedForPomodoro
        )
        XCTAssertEqual(store.loadActiveSession()?.id, pomo.id)
        XCTAssertEqual(store.loadActiveSession()?.endsAt, pomo.endsAt)
    }

    // MARK: - EXT-U06: Stale identity, expired, naturalEndObservedAt, tombstone vs noActiveSession

    func testEXTU06_StaleIdentityExpiredNaturalEndAndTombstone() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])

        // (a) Active S1 replaced by S2 -> .sessionChanged, S2 untouched.
        let s1 = try startSession(c, selection: frozen, minutes: 30, level: .easy)
        _ = c.requestStop(confirmed: true)
        let s2 = try startSession(c, selection: frozen, minutes: 45, level: .hardcore)
        XCTAssertEqual(
            c.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15),
            .sessionChanged
        )
        XCTAssertEqual(store.loadActiveSession()?.id, s2.id)

        // (b) Expired S2 (clock past endsAt) -> .sessionEnded.
        clock.advance(46 * 60)
        XCTAssertEqual(
            c.extendActiveSession(expectedSessionID: s2.id, additionalMinutes: 15),
            .sessionEnded
        )

        // (c) Session with naturalEndObservedAt != nil -> .sessionEnded.
        tearDown(); setUp()
        let c2 = makeController()
        let s3 = try startSession(c2, selection: frozen, minutes: 10, level: .easy)
        clock.advance(11 * 60)
        let naturalEndRecord = s3.checkpointed(clock: clock.flintClock, naturalEndObservedAt: clock.now)
        store.saveActiveSession(naturalEndRecord)
        XCTAssertEqual(
            c2.extendActiveSession(expectedSessionID: s3.id, additionalMinutes: 15),
            .sessionEnded
        )

        // (d) resolved.session == nil with matching tombstone -> .sessionEnded.
        tearDown(); setUp()
        let c3 = makeController()
        let s4 = try startSession(c3, selection: frozen, minutes: 30, level: .easy)
        _ = c3.requestStop(confirmed: true)
        XCTAssertEqual(
            c3.extendActiveSession(expectedSessionID: s4.id, additionalMinutes: 15),
            .sessionEnded
        )

        // (e) resolved.session == nil with non-matching tombstone -> .noActiveSession.
        XCTAssertEqual(
            c3.extendActiveSession(expectedSessionID: "never-existed", additionalMinutes: 15),
            .noActiveSession
        )
    }

    // MARK: - EXT-U07: Fail-closed refusal gates

    func testEXTU07_FailClosedRefusalGates() throws {
        let frozen = try selection(apps: ["AppA"])

        // (a) Active ordinary 5-min break -> .ordinaryBreakActive.
        let c1 = makeController()
        let s1 = try startSession(c1, selection: frozen, minutes: 30, level: .easy)
        let nowInstant = FlintLedgerInstant(clock: clock.flintClock)
        let appATarget = FlintBreakScope.Target(
            kind: .application,
            token: try JSONEncoder().encode(try token("AppA") as ApplicationToken)
        )
        let scope = FlintBreakScope(targets: [appATarget])
        var seededGrants = FlintOrdinaryGrantState()
        let opID = try seededGrants.newOperationID()
        let contributor = FlintBreakContributor(
            cause: FlintCauseState(causeID: s1.id, kind: .session, tier: .easy, isActive: true, end: s1.endsAt),
            selection: .blockList(scope),
            logicalEnd: FlintLedgerInstant(wall: try XCTUnwrap(s1.endsAt), monotonic: nowInstant.monotonic + 1800, bootID: nowInstant.bootID),
            timeKnown: true,
            harder: nil
        )
        let breakAuthority = try FlintBreakAuthority(contributor: contributor, storeName: "flint")
        let breakGrant = FlintBreakGrant(
            id: "ext-break-grant-1",
            operationID: opID,
            scope: scope,
            causes: [breakAuthority.cause],
            acceptedAt: nowInstant,
            deadline: FlintLedgerInstant(wall: nowInstant.wall.addingTimeInterval(300), monotonic: nowInstant.monotonic + 300, bootID: nowInstant.bootID)
        )
        seededGrants.records = [FlintOrdinaryGrantState.Record(grant: breakGrant, authorities: [breakAuthority])]
        seededGrants.acceptedOperations.insert(opID)
        try ledger().transaction { state in
            state.ordinaryGrants = seededGrants
        }.get()
        XCTAssertEqual(
            c1.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15),
            .ordinaryBreakActive
        )

        // (b) Emergency Pass recovery active (checked BEFORE isAuthorized!) -> .recoverySuspended.
        authorized = false
        var reconcileCalled = false
        let cRecovery = makeController(
            reconcilePass: { reconcileCalled = true; return true },
            recoveryGate: { .suspended(until: self.clock.now.addingTimeInterval(600)) }
        )
        XCTAssertEqual(
            cRecovery.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15),
            .recoverySuspended
        )
        XCTAssertTrue(reconcileCalled)

        // (c) Unauthorized (when recoveryGate == .enforcing) -> .notAuthorized.
        let cUnauth = makeController()
        XCTAssertEqual(
            cUnauth.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15),
            .notAuthorized
        )
        authorized = true

        // (d) Unreadable store / isProtectionStateReadable == false / grants.isValid == false / missing transition lock -> .unavailable.
        let cNoStore = makeController(storeAvailable: false)
        XCTAssertEqual(cNoStore.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15), .unavailable)

        let cNoLock = makeController(transitionLock: { nil }, requiresTransitionLock: true)
        XCTAssertEqual(cNoLock.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15), .unavailable)

        store.readable = false
        XCTAssertEqual(c1.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15), .unavailable)
        store.readable = true

        // Corrupt grants (version mismatch on disk -> ledger / grants.isValid == false) -> .unavailable.
        let ledgerFile = ledgerDirectory.appendingPathComponent(FlintProtectionLedger.fileName)
        let originalLedgerData = try Data(contentsOf: ledgerFile)
        var ledgerJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: originalLedgerData) as? [String: Any])
        if var grantsObj = ledgerJSON["ordinaryGrants"] as? [String: Any] {
            grantsObj["version"] = 999
            ledgerJSON["ordinaryGrants"] = grantsObj
        }
        try JSONSerialization.data(withJSONObject: ledgerJSON).write(to: ledgerFile)
        XCTAssertEqual(c1.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15), .unavailable)
        try originalLedgerData.write(to: ledgerFile)

        // (e) Transition lock held externally past timeout -> .transitionBusy.
        let lock = FlintSessionTransitionLock(directory: ledgerDirectory, timeout: 0.05)
        let held = try XCTUnwrap(lock.acquire(timeout: 0.2))
        let busyController = makeController(transitionLock: { FlintSessionTransitionLock(directory: self.ledgerDirectory, timeout: 0.05) })
        XCTAssertEqual(
            busyController.extendActiveSession(expectedSessionID: s1.id, additionalMinutes: 15),
            .transitionBusy
        )
        held.end()

        // (f1) removalGuard deferred-off pending -> .removalGuardOffPending(until:).
        tearDown(); setUp()
        let cGuard = makeController(captureRemovalGuard: { true })
        let sHardcore = try startSession(cGuard, selection: frozen, minutes: 30, level: .hardcore)
        removalGuardOffPendingFlag = true
        let guardOutcome = cGuard.extendActiveSession(expectedSessionID: sHardcore.id, additionalMinutes: 15)
        XCTAssertEqual(guardOutcome, .removalGuardOffPending(until: sHardcore.endsAt))
        XCTAssertEqual(store.loadActiveSession()?.endsAt, sHardcore.endsAt)

        // (f1b) B2 regression: malformed bytes at FlintRemovalGuardPreference.key must fail closed
        //       with .unavailable (never .extended) even when env.removalGuardOffPending() is false.
        removalGuardOffPendingFlag = false
        defaults.set(Data("corrupt-removal-guard-payload".utf8), forKey: FlintRemovalGuardPreference.key)
        XCTAssertEqual(
            cGuard.extendActiveSession(expectedSessionID: sHardcore.id, additionalMinutes: 15),
            .unavailable
        )
        XCTAssertEqual(store.loadActiveSession()?.endsAt, sHardcore.endsAt)

        // (f2) allFiniteGuard deferred-off pending -> .removalGuardOffPending(until:).
        tearDown(); setUp()
        let finiteConsent = UUID()
        let allFiniteStore = FlintRemovalGuardPreference.Store(
            defaults: defaults,
            key: FlintRemovalGuardPreference.allActiveBlocksKey
        )
        try allFiniteStore.save(FlintRemovalGuardPreference(
            enabled: true,
            disclosedAt: clock.now.addingTimeInterval(-60),
            disclosureVersion: FlintRemovalGuardPreference.currentDisclosureVersion,
            deferredOffUntil: nil,
            consentID: finiteConsent
        ))
        let cFinite = makeController()
        let sFinite = try startSession(cFinite, selection: frozen, minutes: 30, level: .easy)
        XCTAssertEqual(sFinite.allFiniteGuard, finiteConsent)
        // Now mark allFinite deferred-off pending.
        try allFiniteStore.save(FlintRemovalGuardPreference(
            enabled: true,
            disclosedAt: clock.now.addingTimeInterval(-60),
            disclosureVersion: FlintRemovalGuardPreference.currentDisclosureVersion,
            deferredOffUntil: sFinite.endsAt,
            consentID: finiteConsent
        ))
        let finiteOutcome = cFinite.extendActiveSession(expectedSessionID: sFinite.id, additionalMinutes: 15)
        XCTAssertEqual(finiteOutcome, .removalGuardOffPending(until: sFinite.endsAt))
        XCTAssertEqual(store.loadActiveSession()?.endsAt, sFinite.endsAt)
    }

    // MARK: - EXT-U08: Arming failure leaves old monitor, ledger & store untouched

    func testEXTU08_ArmingFailureLeavesOldMonitorLedgerAndStoreUntouched() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .hardcore)
        let revBefore = try ledger().peek().get().sessionAuthority?.revision

        registrar.shouldThrowOnStart = true
        let outcome = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 15)
        XCTAssertEqual(outcome, .armingFailed)
        XCTAssertTrue(registrar.registeredActivityNames().contains(active.monitorName))
        XCTAssertEqual(registrar.registeredActivityNames().count, 1)
        XCTAssertEqual(try ledger().peek().get().sessionAuthority?.revision, revBefore)
        XCTAssertEqual(store.loadActiveSession(), active)

        let health = FlintSessionHealth.load(from: defaults)
        XCTAssertNotNil(health.lastArmFailure)
        XCTAssertTrue(health.lastArmFailure?.reason.contains("extend_monitor_registration_failed") == true)
    }

    // MARK: - EXT-U09: Step 3 projection readback failure & double-fault restorePrevious self-healing

    func testEXTU09_ProjectionReadbackFailureAndDoubleFaultRestorePreviousRollback() throws {
        let frozen = try selection(apps: ["AppA"])

        // (a) Single-fault: saveActiveSession(extended) fails readback, rollback saveActiveSession(active) succeeds.
        let c1 = makeController()
        let active1 = try startSession(c1, selection: frozen, minutes: 30, level: .hardcore)
        let clearCountBefore = shield.clearCount

        store.failNextExtendReadback = true
        let outcome1 = c1.extendActiveSession(expectedSessionID: active1.id, additionalMinutes: 15)
        XCTAssertEqual(outcome1, .unavailable)
        XCTAssertEqual(shield.clearCount, clearCountBefore, "Rollback must never clear shields")
        XCTAssertTrue(registrar.registeredActivityNames().contains(active1.monitorName))
        XCTAssertEqual(registrar.registeredActivityNames().count, 1, "New monitor must be stopped")
        XCTAssertEqual(store.loadActiveSession()?.monitorName, active1.monitorName)
        let auth1 = try XCTUnwrap(try ledger().peek().get().sessionAuthority)
        XCTAssertEqual(auth1.latest?.phase, .applied)
        XCTAssertEqual(auth1.latest?.session.monitorName, active1.monitorName)
        XCTAssertNotNil(FlintSessionHealth.load(from: defaults).lastArmFailure)

        // (b) Double-fault: extended partially written (readback mismatches) AND rollback save fails!
        // Authority must remain `.installing` via `restorePrevious` so next resolve() self-heals back to active.
        tearDown(); setUp()
        let c2 = makeController()
        let active2 = try startSession(c2, selection: frozen, minutes: 30, level: .hardcore)
        let clears2 = shield.clearCount

        store.simulateDoubleFaultOnExtend = true
        let outcome2 = c2.extendActiveSession(expectedSessionID: active2.id, additionalMinutes: 15)
        XCTAssertEqual(outcome2, .unavailable)
        XCTAssertEqual(shield.clearCount, clears2)

        let authMid = try XCTUnwrap(try ledger().peek().get().sessionAuthority)
        XCTAssertEqual(authMid.latest?.phase, .installing, "Double-fault must leave restorePrevious .installing for self-heal")
        XCTAssertEqual(authMid.latest?.session.monitorName, active2.monitorName)
        XCTAssertEqual(authMid.latest?.restoresAppliedSession, true)

        // Storage recovers -> next reconcile() resolves and self-heals UserDefaults back to active2!
        store.simulateDoubleFaultOnExtend = false
        c2.reconcile()
        let healedAuth = try XCTUnwrap(try ledger().peek().get().sessionAuthority)
        XCTAssertEqual(healedAuth.latest?.phase, .applied)
        XCTAssertEqual(healedAuth.latest?.session.id, active2.id)
        XCTAssertEqual(healedAuth.latest?.session.endsAt, active2.endsAt)
        XCTAssertEqual(store.loadActiveSession()?.monitorName, active2.monitorName)
    }

    // MARK: - EXT-U10: boottime: fallback, wall-clock jump verdict, reboot & startedAt rollback

    func testEXTU10_BoottimeFallbackClockJumpRebootAndStartedAtRollback() throws {
        clock.bootID = "boottime:1700000000"
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .hardcore)

        // Simulate iOS 27 same-boot wall-clock jump (+120s ahead, boottime shifts by +120s, monotonic advances +60s).
        clock.now = clock.now.addingTimeInterval(180)
        clock.monotonic += 60
        clock.bootID = "boottime:1700000120"

        let outcome = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 30)
        guard case let .extended(extended, _, _) = outcome else {
            return XCTFail("Expected .extended under boottime: shift, got \(outcome)")
        }
        // Time verdict (.wallAhead) must be recorded before writing the fresh checkpoint (Adjustment 5).
        let health = FlintSessionHealth.load(from: defaults)
        XCTAssertEqual(health.lastTimeAnomaly?.kind, .wallAhead)

        // observedSession(matching:clock:) and resolve() must preserve the extended duration without clamping.
        let auth = try XCTUnwrap(try ledger().peek().get().sessionAuthority)
        let observed = try XCTUnwrap(auth.observedSession(matching: extended, clock: clock.flintClock))
        XCTAssertEqual(try XCTUnwrap(observed.logicalRemaining(clock: clock.flintClock)), 59 * 60, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(observed.plannedDuration), 60 * 60, accuracy: 2)

        // Simulate device reboot (monotonic resets to 10, new boottime, wall advances 5 min).
        clock.monotonic = 10
        clock.now = clock.now.addingTimeInterval(5 * 60)
        clock.bootID = "boottime:1700000500"
        c.reconcile()
        let postReboot = try XCTUnwrap(store.loadActiveSession())
        XCTAssertEqual(try XCTUnwrap(postReboot.logicalRemaining(clock: clock.flintClock)), 54 * 60, accuracy: 5)

        // Wall clock rolled far back so newEnd <= startedAt -> fails closed .unavailable.
        tearDown(); setUp()
        let cRollback = makeController()
        let sRollback = try startSession(cRollback, selection: frozen, minutes: 30, level: .hardcore)
        clock.now = sRollback.startedAt.addingTimeInterval(-3 * 3600)
        clock.monotonic += 60
        XCTAssertEqual(
            cRollback.extendActiveSession(expectedSessionID: sRollback.id, additionalMinutes: 15),
            .unavailable
        )

        // Authority-level revision overflow guard (`revision < UInt64.max - 2`) & immutable diff guard.
        var overflowAuth = FlintSessionAuthority(initializedAt: clock.now)
        overflowAuth.adopt(sRollback)
        overflowAuth.revision = UInt64.max - 2
        overflowAuth.latest?.revision = overflowAuth.revision
        let dummyExtended = sRollback.extended(
            endsAt: try XCTUnwrap(sRollback.endsAt).addingTimeInterval(900),
            plannedDuration: try XCTUnwrap(sRollback.plannedDuration) + 900,
            monitorName: "flint.session.next",
            plan: FlintSessionAutoClearPlan.make(start: clock.now, end: try XCTUnwrap(sRollback.endsAt).addingTimeInterval(900), calendar: clock.calendar),
            checkpoint: FlintSessionRemainingCheckpoint(remaining: 2700, wall: clock.now, monotonic: clock.monotonic, bootID: clock.bootID, overrun: 0, timeUncertain: false),
            lastRearmAt: clock.now
        )
        XCTAssertThrowsError(try overflowAuth.extend(dummyExtended, selection: Data()))
    }

    // MARK: - EXT-U11: Pending Harder waits ("break", "stop", "replace") cancelled, committedCount preserved

    func testEXTU11_HarderWaitCancellationPreservesCommittedCount() throws {
        let frozen = try selection(apps: ["AppA"])

        for waitKind in ["break", "stop", "replace"] {
            tearDown(); setUp()
            let c = makeController()
            let active = try startSession(c, selection: frozen, minutes: 30, level: .harder)
            let nowInstant = FlintLedgerInstant(clock: clock.flintClock)

            // Seed committedCount == 2 and an active pending wait of `waitKind`, plus ordinaryGrants.pending.
            _ = ledger().transaction { state in
                state.harder[active.id] = FlintLedgerState.Harder(
                    committedCount: 2,
                    pending: FlintLedgerState.PendingWait(
                        operationID: "op-\(waitKind)",
                        kind: waitKind,
                        scope: [active.id],
                        requestedAt: nowInstant,
                        wait: 300
                    )
                )
                var grants = state.ordinaryGrants ?? FlintOrdinaryGrantState()
                grants.pending = FlintBreakAuthorization.Request(
                    operationID: "op-\(waitKind)",
                    scope: FlintBreakScope(targets: [])
                )
                state.ordinaryGrants = grants
            }

            let outcome = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 15)
            guard case .extended = outcome else {
                return XCTFail("Expected .extended for waitKind=\(waitKind), got \(outcome)")
            }
            let afterState = try ledger().peek().get()
            XCTAssertNil(afterState.harder[active.id]?.pending, "Pending \(waitKind) wait must be cancelled")
            XCTAssertEqual(afterState.harder[active.id]?.committedCount, 2, "committedCount must stay 2 for \(waitKind)")
            XCTAssertNil(afterState.ordinaryGrants?.pending, "ordinaryGrants.pending must be cleared")
        }
    }

    // MARK: - EXT-U12: Focus History .rescheduled, CompletionNotifier race, publishStatus ordering & crash recovery

    func testEXTU12_HistoryRescheduledNotifierRacePublishOrderAndCrashRecovery() throws {
        let frozen = try selection(apps: ["AppA"])

        // 1. Order check: publishStatus() runs BEFORE didExtend(...); History records .rescheduled (0 dup .started).
        let historyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-ext-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: historyDir) }
        let historyStore = FlintHistoryStore(directory: historyDir, clock: { self.clock.now })

        let notifSuite = "FlintExtNotif.\(UUID().uuidString)"
        let notifDefaults = UserDefaults(suiteName: notifSuite)!
        defer { notifDefaults.removePersistentDomain(forName: notifSuite) }
        let notifCenter = ExtNotificationCenterStub()
        let notifier = FlintCompletionNotifier(
            center: notifCenter,
            defaults: notifDefaults,
            isHost: true,
            clock: { self.clock.now },
            history: historyStore
        )

        let spySink = ExtLifecycleSpySink { [unowned self] event in
            if case .extended = event.unannotated {
                self.orderLog.append("didExtend")
            }
            historyStore.append(FlintHistoryEvent(event, timeZone: self.clock.calendar.timeZone))
            notifier.handle(event)
        }
        FlintSessionLifecycle.register(spySink)
        defer { FlintSessionLifecycle.unregister(spySink) }

        // Hold `.started` notification add in flight so we can test late req0 completion AFTER extend!
        var finishReq0: ((Error?) -> Void)?
        var addedRequests: [UNNotificationRequest] = []
        let req0Started = expectation(description: "req0 add started")
        let req1Completed = expectation(description: "req1 add completed")
        var addCallIndex = 0
        notifCenter.onAdd = { request, completion in
            addedRequests.append(request)
            addCallIndex += 1
            if addCallIndex == 1 {
                finishReq0 = completion
                req0Started.fulfill()
            } else if addCallIndex == 2 {
                completion(nil)
                req1Completed.fulfill()
            } else {
                completion(nil)
            }
        }

        let c = makeController()
        let active = try startSession(c, selection: frozen, minutes: 30, level: .hardcore)
        let oldEnd = try XCTUnwrap(active.endsAt)
        wait(for: [req0Started], timeout: 5)

        orderLog.removeAll()
        clock.advance(10 * 60) // 10 min in, 20 min left
        let ext1 = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 30)
        guard case let .extended(sExt1, _, _) = ext1 else { return XCTFail("Expected .extended") }
        let newEnd1 = try XCTUnwrap(sExt1.endsAt)
        XCTAssertEqual(orderLog, ["publish", "didExtend"], "publishStatus() must run BEFORE didExtend(...) (Adjustment 8)")
        wait(for: [req1Completed], timeout: 5)

        // Late req0 completes AFTER req1 already completed -> must NOT cancel req1, and re-asserts req1!
        var cancelCallsAfterLateReq0 = 0
        notifCenter.onCancel = { _ in cancelCallsAfterLateReq0 += 1 }
        finishReq0?(nil)
        let drained1 = expectation(description: "notifier drained after late req0")
        notifier.drainForTesting { drained1.fulfill() }
        wait(for: [drained1], timeout: 5)
        XCTAssertEqual(cancelCallsAfterLateReq0, 0, "Late req0 completion must NEVER cancel newer req1")
        let lastTrigger = try XCTUnwrap(notifCenter.requests.last?.trigger as? UNCalendarNotificationTrigger)
        let lastScheduledDate = try XCTUnwrap(lastTrigger.dateComponents.calendar?.date(from: lastTrigger.dateComponents))
        XCTAssertEqual(lastScheduledDate, Date(timeIntervalSince1970: ceil(newEnd1.timeIntervalSince1970)))

        // Consecutive second extension (+15m) produces a second unique-ID .rescheduled event.
        clock.advance(5 * 60)
        let ext2 = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 15)
        guard case let .extended(sExt2, _, _) = ext2 else { return XCTFail("Expected second .extended") }
        let newEnd2 = try XCTUnwrap(sExt2.endsAt)
        let drained2 = expectation(description: "notifier drained after second extend")
        notifier.drainForTesting { drained2.fulfill() }
        wait(for: [drained2], timeout: 5)

        let historyEvents = historyStore.read().events.filter { $0.session == active.id }
        let startedEvents = historyEvents.filter { $0.type == .started }
        let rescheduledEvents = historyEvents.filter { $0.type == .rescheduled }
        XCTAssertEqual(startedEvents.count, 1, "Zero duplicate .started events allowed")
        XCTAssertEqual(rescheduledEvents.count, 2, "Each consecutive extension persists a unique-ID .rescheduled")
        XCTAssertEqual(Set(rescheduledEvents.map(\.id)).count, 2)
        XCTAssertEqual(rescheduledEvents.last?.plannedEnd, FlintHistoryEvent.milliseconds(newEnd2))

        // History summary stays `.running` past oldEnd (40m in > 30m oldEnd).
        let midNow = oldEnd.addingTimeInterval(10 * 60)
        let runningSummary = FlintHistoryAggregator.summarize(
            historyStore.read(),
            activeSessionID: active.id,
            now: midNow,
            calendar: clock.calendar
        )
        XCTAssertEqual(runningSummary.sessions.first(where: { $0.id == active.id })?.outcome, .running)

        // Complete at newEnd2 -> full 75m focused duration credited and streak == 1!
        clock.now = newEnd2
        clock.monotonic += newEnd2.timeIntervalSince(sExt2.startedAt)
        let completedEvent = FlintSessionLifecycleEvent.ended(sExt2, route: .completed, at: newEnd2)
        historyStore.append(FlintHistoryEvent(completedEvent, timeZone: clock.calendar.timeZone))
        let finalSummary = FlintHistoryAggregator.summarize(
            historyStore.read(),
            activeSessionID: nil,
            now: newEnd2.addingTimeInterval(60),
            calendar: clock.calendar
        )
        let summarySession = try XCTUnwrap(finalSummary.sessions.first(where: { $0.id == active.id }))
        XCTAssertEqual(summarySession.outcome, .completed)
        XCTAssertEqual(summarySession.focusedSeconds, 75 * 60, accuracy: 1)
        XCTAssertEqual(finalSummary.streak, 1)

        // 2. Notifier: disabling notifications before extend cancels stale oldEnd before returning;
        //    early stop while rescheduled add is in flight cancels.
        let notifCenter2 = ExtNotificationCenterStub()
        let notifDefaults2 = UserDefaults(suiteName: "FlintExtNotif2.\(UUID().uuidString)")!
        defer { notifDefaults2.removePersistentDomain(forName: "FlintExtNotif2") }
        let notifier2 = FlintCompletionNotifier(
            center: notifCenter2, defaults: notifDefaults2, isHost: true, clock: { self.clock.now }, history: historyStore
        )
        let sNotif = FlintActiveSession(
            id: "notif-race", name: "Focus", startedAt: clock.now,
            endsAt: clock.now.addingTimeInterval(1800), breakLevel: .easy, monitorName: "m1"
        )
        notifier2.handle(.started(sNotif, source: .manual, at: clock.now))
        let dStart = expectation(description: "start drained")
        notifier2.drainForTesting { dStart.fulfill() }
        wait(for: [dStart], timeout: 5)

        // Disable notifications, then extend -> must cancel stale oldEnd before early-returning.
        var cancelledDisabled = false
        notifCenter2.onCancel = { ids in
            if ids.contains("flint.session.complete.notif-race") { cancelledDisabled = true }
        }
        notifier2.setEnabled(false)
        let sNotifExt = FlintActiveSession(
            id: "notif-race", name: "Focus", startedAt: clock.now,
            endsAt: clock.now.addingTimeInterval(3600), breakLevel: .easy, monitorName: "m2"
        )
        notifier2.handle(.extended(sNotifExt, previousEndsAt: try XCTUnwrap(sNotif.endsAt), at: clock.now))
        let dDisabled = expectation(description: "disabled extend drained")
        notifier2.drainForTesting { dDisabled.fulfill() }
        wait(for: [dDisabled], timeout: 5)
        XCTAssertTrue(cancelledDisabled)

        // Early stop while rescheduled add is in flight -> cancels.
        notifier2.setEnabled(true)
        let sNotif2 = FlintActiveSession(
            id: "notif-stop-race", name: "Focus", startedAt: clock.now,
            endsAt: clock.now.addingTimeInterval(1800), breakLevel: .easy, monitorName: "m3"
        )
        var holdRescheduleAdd: ((Error?) -> Void)?
        let rescheduleInFlight = expectation(description: "reschedule add in flight")
        notifCenter2.onAdd = { req, completion in
            if req.identifier == "flint.session.complete.notif-stop-race" {
                holdRescheduleAdd = completion
                rescheduleInFlight.fulfill()
            } else {
                completion(nil)
            }
        }
        var stopCancelCount = 0
        notifCenter2.onCancel = { ids in
            if ids.contains("flint.session.complete.notif-stop-race") { stopCancelCount += 1 }
        }
        notifier2.handle(.extended(sNotif2, previousEndsAt: clock.now.addingTimeInterval(900), at: clock.now))
        wait(for: [rescheduleInFlight], timeout: 5)
        notifier2.handle(.ended(sNotif2, route: .manualStop, at: clock.now.addingTimeInterval(60)))
        holdRescheduleAdd?(nil)
        let dStopRace = expectation(description: "stop race drained")
        notifier2.drainForTesting { dStopRace.fulfill() }
        wait(for: [dStopRace], timeout: 5)
        XCTAssertGreaterThanOrEqual(stopCancelCount, 2)

        // 3. Crash recovery between Step 2 and Step 6 drains emitsExtension ONCE.
        tearDown(); setUp()
        let cCrash = makeController()
        let baseSession = try startSession(cCrash, selection: frozen, minutes: 30, level: .harder)
        let baseEnd = try XCTUnwrap(baseSession.endsAt)
        let extEnd = baseEnd.addingTimeInterval(1800)
        let startWhole = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: clock.now)
        let crashPlan = FlintSessionAutoClearPlan.make(start: startWhole, end: extEnd, calendar: clock.calendar, strategy: .endWarning)
        let newMonitor = "flint.session.crash-recovered"
        try registrar.startMonitoring(newMonitor, plan: crashPlan)
        let crashedExtended = baseSession.extended(
            endsAt: extEnd,
            plannedDuration: try XCTUnwrap(baseSession.plannedDuration) + 1800,
            monitorName: newMonitor,
            plan: crashPlan,
            checkpoint: FlintSessionRemainingCheckpoint(
                remaining: 3600, wall: clock.now, monotonic: clock.monotonic,
                bootID: clock.bootID, overrun: 0, timeUncertain: false
            ),
            lastRearmAt: startWhole
        )
        let encodedFrozen = try JSONEncoder().encode(frozen)
        _ = ledger().transaction { state in
            try state.sessionAuthority?.extend(crashedExtended, selection: encodedFrozen)
        }

        var crashExtendEvents = 0
        let crashSpy = ExtLifecycleSpySink { event in
            if case .extended(let s, let prev, _) = event.unannotated, s.id == baseSession.id {
                XCTAssertEqual(prev, baseEnd)
                crashExtendEvents += 1
            }
        }
        FlintSessionLifecycle.register(crashSpy)
        defer { FlintSessionLifecycle.unregister(crashSpy) }

        cCrash.reconcile()
        XCTAssertEqual(crashExtendEvents, 1, "Crash recovery must drain emitsExtension exactly once")
        XCTAssertEqual(store.loadActiveSession()?.endsAt, extEnd)
        XCTAssertFalse(registrar.registeredActivityNames().contains(baseSession.monitorName))

        // Second reconcile must NOT double-emit.
        cCrash.reconcile()
        XCTAssertEqual(crashExtendEvents, 1, "Subsequent resolve must never double-emit .extended")
    }

    // MARK: - EXT-U13: DST spring-forward and fall-back boundaries

    func testEXTU13_DSTSpringForwardAndFallBackBoundaries() throws {
        let nyZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = nyZone
        let frozen = try selection(apps: ["AppA"])

        // (a) Spring-forward: 2026-03-08 00:30:00 EST (UTC-5). 02:00 jumps to 03:00 EDT (UTC-4).
        clock.calendar = nyCal
        clock.now = try XCTUnwrap(nyCal.date(from: DateComponents(
            timeZone: nyZone, year: 2026, month: 3, day: 8, hour: 0, minute: 30, second: 0
        )))
        let cSpring = makeController()
        let sSpring = try startSession(cSpring, selection: frozen, minutes: 30, level: .hardcore)

        // Attempt +23h 00m (1380m -> 23h 30m real span, 24h 30m wall-clock span!) -> refused.
        let refusedSpring = cSpring.extendActiveSession(expectedSessionID: sSpring.id, additionalMinutes: 23 * 60)
        XCTAssertEqual(
            refusedSpring,
            .durationCapExceeded(maxAddableMinutes: 22 * 60 + 29, maxDurationMinutes: 1439)
        )

        // Attempt +22h 28m (1348m -> 22h 58m real span, 23h 58m wall-clock span) -> accepted, intervalEnd < intervalStart.
        let acceptedSpring = cSpring.extendActiveSession(expectedSessionID: sSpring.id, additionalMinutes: 22 * 60 + 28)
        guard case let .extended(extSpring, _, _) = acceptedSpring else {
            return XCTFail("Expected .extended for 22h 58m on spring-forward day, got \(acceptedSpring)")
        }
        let springPlan = try XCTUnwrap(registrar.plans[extSpring.monitorName])
        let startSec = (springPlan.intervalStart.hour ?? 0) * 3600 + (springPlan.intervalStart.minute ?? 0) * 60
        let endSec = (springPlan.intervalEnd.hour ?? 0) * 3600 + (springPlan.intervalEnd.minute ?? 0) * 60
        XCTAssertLessThan(endSec, startSec, "Non-wrapping 23h58m wall span must have intervalEnd (00:28) < intervalStart (00:30)")

        // (b) Fall-back: 2026-11-01 01:30:00 EDT (UTC-4). 02:00 falls back to 01:00 EST (UTC-5).
        tearDown(); setUp()
        clock.calendar = nyCal
        // 2026-11-01 01:30:00 EDT is 2026-11-01 05:30:00 UTC.
        let fallBackStart = Date(timeIntervalSince1970: 1_793_511_000) // Verify exact components below
        XCTAssertEqual(nyZone.secondsFromGMT(for: fallBackStart), -4 * 3600)
        XCTAssertEqual(nyCal.component(.hour, from: fallBackStart), 1)
        XCTAssertEqual(nyCal.component(.minute, from: fallBackStart), 30)
        clock.now = fallBackStart

        // (b1) 23h 58m total (+23h 28m from 30m) accepted cleanly.
        let cFall = makeController()
        let sFall = try startSession(cFall, selection: frozen, minutes: 30, level: .hardcore)
        let acceptedFall = cFall.extendActiveSession(expectedSessionID: sFall.id, additionalMinutes: 23 * 60 + 28)
        guard case .extended = acceptedFall else {
            return XCTFail("Expected .extended for 23h 58m on fall-back day, got \(acceptedFall)")
        }

        // (b2) Repeated-hour exact 60m span (01:30 EDT -> 01:30 EST, wallClockSpan == 0):
        //      rejected with .armingFailed; NEVER passes intervalStart == intervalEnd to registrar!
        tearDown(); setUp()
        clock.calendar = nyCal
        clock.now = fallBackStart
        let cZero = makeController()
        let sZero = try startSession(cZero, selection: frozen, minutes: 30, level: .hardcore)
        let startCallsBefore = registrar.startCallCount
        XCTAssertEqual(
            cZero.extendActiveSession(expectedSessionID: sZero.id, additionalMinutes: 30),
            .armingFailed
        )
        XCTAssertEqual(registrar.startCallCount, startCallsBefore, "Must never arm intervalStart == intervalEnd")
        XCTAssertEqual(store.loadActiveSession()?.endsAt, sZero.endsAt)

        // (b3) Repeated-hour 70m span (01:30 EDT -> 01:40 EST, wallClockSpan == 10m):
        //      if startMonitoring throws -> .armingFailed with clean rollback;
        //      if accepted and early intervalDidEnd fires at 01:40 EDT -> shields NEVER release early!
        registrar.shouldThrowOnStart = true
        XCTAssertEqual(
            cZero.extendActiveSession(expectedSessionID: sZero.id, additionalMinutes: 40),
            .armingFailed
        )
        XCTAssertEqual(store.loadActiveSession()?.monitorName, sZero.monitorName)
        registrar.shouldThrowOnStart = false

        let ext70 = cZero.extendActiveSession(expectedSessionID: sZero.id, additionalMinutes: 40)
        guard case let .extended(s70, _, _) = ext70 else {
            return XCTFail("Expected .extended for 70m when registrar accepts, got \(ext70)")
        }
        let clearsBeforeEarlyCallback = shield.clearCount
        clock.advance(10 * 60) // 01:40 EDT — 60m real time still remaining!
        cZero.handleMonitorEvent(.intervalDidEnd, activity: s70.monitorName)
        XCTAssertEqual(shield.clearCount, clearsBeforeEarlyCallback, "Early fall-back callback must NEVER release shields while logicalRemaining > 0")
        XCTAssertNotNil(store.loadActiveSession())
    }

    // MARK: - EXT-U14: Easy Break Budget coexistence (consumedCount, 10m cooldown, exhaustion)

    func testEXTU14_EasyBreakBudgetCoexistenceAndSuppressionLift() throws {
        let frozen = try selection(apps: ["AppA"])

        // (a) consumedCount == 1, active 10m monotonic cooldown, remaining (8m) <= cooldown (10m) ->
        //     extend +15m -> consumedCount stays 1, exact monotonic cooldown deadline unchanged,
        //     budget NOT pruned, and newRemaining (23m) > cooldownRemaining (10m) lifts suppression!
        let c = makeController()
        let active = try startSession(c, selection: frozen, minutes: 8, level: .easy)
        let cooldownStart = FlintLedgerInstant(clock: clock.flintClock)
        _ = ledger().transaction { state in
            var grants = state.ordinaryGrants ?? FlintOrdinaryGrantState()
            let budget = FlintOrdinaryGrantState.EasyBreakBudget(
                sessionID: active.id,
                consumedCount: 1,
                cooldownRemaining: FlintProtectionConstants.easyBreakCooldown,
                checkpoint: cooldownStart
            )
            var budgets = grants.easyBudgets ?? [:]
            budgets[active.id] = budget
            grants.easyBudgets = budgets
            state.ordinaryGrants = grants
        }

        let beforeRemaining = try XCTUnwrap(active.logicalRemaining(clock: clock.flintClock))
        XCTAssertLessThanOrEqual(beforeRemaining, 600, "Precondition: short-session suppression active")

        let outcome = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 15)
        guard case let .extended(extended, _, _) = outcome else {
            return XCTFail("Expected .extended, got \(outcome)")
        }
        let afterState = try ledger().peek().get()
        let budgetAfter = try XCTUnwrap(afterState.ordinaryGrants?.easyBudgets?[active.id], "easyBudgets[session.id] must NOT be pruned")
        XCTAssertEqual(budgetAfter.consumedCount, 1, "consumedCount must never reset or decrement")
        XCTAssertEqual(budgetAfter.checkpoint, cooldownStart, "10m monotonic cooldown checkpoint must stay unchanged")
        let cooldownRem = budgetAfter.projectedCooldown(at: FlintLedgerInstant(clock: clock.flintClock))
        XCTAssertEqual(cooldownRem, 600, accuracy: 0.01, "10m monotonic cooldown remaining must stay unchanged")
        let newRemaining = try XCTUnwrap(extended.logicalRemaining(clock: clock.flintClock))
        XCTAssertGreaterThan(newRemaining, cooldownRem, "Short-session suppression lifts cleanly once newRemaining > cooldownRemaining")

        // (b) consumedCount == 3 (exhausted) stays exhausted after extending by +15m.
        _ = ledger().transaction { state in
            state.ordinaryGrants?.easyBudgets?[active.id]?.consumedCount = 3
            state.ordinaryGrants?.easyBudgets?[active.id]?.cooldownRemaining = 0
            state.ordinaryGrants?.easyBudgets?[active.id]?.checkpoint = nil
        }
        let outcome2 = c.extendActiveSession(expectedSessionID: active.id, additionalMinutes: 15)
        guard case .extended = outcome2 else {
            return XCTFail("Expected .extended when break budget exhausted, got \(outcome2)")
        }
        let exhaustedBudget = try XCTUnwrap(try ledger().peek().get().ordinaryGrants?.easyBudgets?[active.id])
        XCTAssertEqual(exhaustedBudget.consumedCount, 3)
        XCTAssertTrue(exhaustedBudget.isExhausted)
    }

}

// MARK: - Local Test Doubles

private final class ExtFakeClock {
    var now: Date = Date(timeIntervalSince1970: 1_793_206_800) // Non-DST UTC
    var monotonic: TimeInterval = 50_000
    var bootID: String? = "ext-boot-1"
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

private final class ExtFakeShield: FlintSessionShielding {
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

    func applyBlockList(_ selection: FamilyActivitySelection) throws {
        appliedBlockLists.append(selection)
    }

    func applyAllowList(_ selection: FamilyActivitySelection) throws {
        appliedAllowLists.append(selection)
    }

    func clear() {
        clearCount += 1
    }

    func retainsAppliedSettings() -> Bool {
        !appliedBlockLists.isEmpty || !appliedAllowLists.isEmpty
    }
}

private final class ExtFakeRegistrar: FlintSessionActivityRegistering {
    enum StubError: Error { case denied }
    var registered: Set<String> = []
    var plans: [String: FlintSessionAutoClearPlan] = [:]
    var shouldThrowOnStart = false
    var startCallCount = 0

    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        startCallCount += 1
        if shouldThrowOnStart { throw StubError.denied }
        registered.insert(name)
        plans[name] = plan
    }

    func stopMonitoring(_ names: [String]) {
        for name in names {
            registered.remove(name)
        }
    }

    func registeredActivityNames() -> Set<String> { registered }
}

private final class ExtFakeStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var pickerSelection: FamilyActivitySelection?
    var frozenSelection: (id: String, selection: FamilyActivitySelection)?
    var readable = true
    var failNextExtendReadback = false
    var simulateDoubleFaultOnExtend = false
    private var didFailFirstExtendSave = false

    func loadActiveSession() -> FlintActiveSession? {
        if failNextExtendReadback {
            failNextExtendReadback = false
            return nil
        }
        return active
    }

    func hasActiveSessionRecord() -> Bool { active != nil }

    func saveActiveSession(_ session: FlintActiveSession) {
        if simulateDoubleFaultOnExtend {
            if !didFailFirstExtendSave {
                // First write (extended) partially persists, then next readback mismatches,
                // and rollback write (active) is dropped!
                active = session
                didFailFirstExtendSave = true
                failNextExtendReadback = true
                return
            } else {
                // Rollback save dropped in double-fault!
                return
            }
        }
        didFailFirstExtendSave = false
        active = session
    }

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
    func isProtectionStateReadable() -> Bool { readable }
}

private final class ExtNoWebRestrictions: FlintSessionWebRestricting {
    func prepareReplacement(_ next: FlintActiveSession, replacing previous: FlintActiveSession?, clock: FlintClock) -> Bool { true }
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class ExtLifecycleSpySink: FlintSessionEventSink {
    let handler: (FlintSessionLifecycleEvent) -> Void
    init(_ handler: @escaping (FlintSessionLifecycleEvent) -> Void) { self.handler = handler }
    func handle(_ event: FlintSessionLifecycleEvent) { handler(event) }
}

private final class ExtNotificationCenterStub: FlintNotificationCenter {
    var status: UNAuthorizationStatus = .authorized
    var requests: [UNNotificationRequest] = []
    var onAdd: ((UNNotificationRequest, @escaping (Error?) -> Void) -> Void)?
    var onCancel: (([String]) -> Void)?

    func authorizationStatus(_ completion: @escaping (UNAuthorizationStatus) -> Void) {
        completion(status)
    }
    func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        completion(status == .authorized)
    }
    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) {
        requests.removeAll { $0.identifier == request.identifier }
        requests.append(request)
        if let onAdd {
            onAdd(request, completion)
        } else {
            completion(nil)
        }
    }
    func cancel(_ identifiers: [String]) {
        requests.removeAll { identifiers.contains($0.identifier) }
        onCancel?(identifiers)
    }
    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void) {
        completion(requests.map(\.identifier))
    }
}
