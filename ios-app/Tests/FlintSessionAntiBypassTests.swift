import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// Regression tests for Priority P0 Anti-Bypass Batch 1 (Focus Session & Pomodoro):
///  - P0-1: iOS 27 `boottime:` forward wall jump must not prematurely expire active finite
///    Focus Sessions or Pomodoros (shields + `removalGuard` stay active); true reboot
///    (`monotonic < anchor`) still takes the bounded reboot path safely.
///  - P0-2: Allow List Pomodoro must preserve `allowListMode == true` across planned rests
///    (`observingPomodoroPhase`) and carrier repairs (`repairPomodoroCarriers`), reapplying
///    `applyAllowList` in round 2 focus, and `FlintSessionAuthority.checkpoint` must reject
///    commitment mutations such as dropping `allowListMode`.
///  - P1-1: Replacing a continuous Hardcore session with a Pomodoro containing planned rests
///    (or replacing a Pomodoro with wider/shifted planned rests) must be denied as
///    `.wouldWeakenHardcore`, while a dominating continuous replacement still succeeds.
final class FlintSessionAntiBypassTests: XCTestCase {

    private var shield: AntiBypassShield!
    private var web: AntiBypassWebRestrictions!
    private var registrar: AntiBypassRegistrar!
    private var store: AntiBypassStore!
    private var clock: AntiBypassClock!
    private var preferences: FlintTestPreferences!
    private var defaults: UserDefaults!
    private var ledgerDirectory: URL!

    override func setUp() {
        super.setUp()
        shield = AntiBypassShield()
        web = AntiBypassWebRestrictions()
        registrar = AntiBypassRegistrar()
        store = AntiBypassStore()
        clock = AntiBypassClock()
        preferences = FlintTestPreferences()
        defaults = preferences.defaults
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-antibypass-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: ledgerDirectory)
        preferences.finish()
        super.tearDown()
    }

    private func controller(removalGuard: Bool = true) -> FlintSessionController {
        let store = self.store!
        let defaults = self.defaults!
        let directory = self.ledgerDirectory!
        let clock = self.clock!
        return FlintSessionController(environment: FlintSessionEnvironment(
            store: { store },
            shield: shield,
            webRestrictions: web,
            registrar: registrar,
            isAuthorized: { true },
            clock: clock.flintClock,
            healthDefaults: { defaults },
            ledger: { FlintProtectionLedger(directory: directory, clock: clock.flintClock,
                                            initializedMarker: { nil }, setInitializedMarker: { _ in }) },
            publishStatus: {},
            transitionLock: { FlintSessionTransitionLock(directory: directory, timeout: 0.2) },
            monitorLockTimeout: 1,
            wait: { _ in },
            reconcileEmergencyPass: { true },
            prepareNewSession: { _ in .success(()) },
            recoveryGate: { .enforcing },
            captureRemovalGuard: { removalGuard },
            removalGuardOffPending: { false },
            reconcileRemovalGuard: {}
        ))
    }

    private func ledger() -> FlintProtectionLedger {
        FlintProtectionLedger(directory: ledgerDirectory, clock: clock.flintClock,
                              initializedMarker: { nil }, setInitializedMarker: { _ in })
    }

    private func appSelection(_ names: String...) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = try Set(names.map { try fictionalRuleToken($0) as ApplicationToken })
        return selection
    }

    // MARK: - P0-1: iOS 27 boottime: wall-clock forward jump

    func testHardcoreSessionSurvivesIOS27BootTimeForwardJump2h05m() throws {
        let c = controller(removalGuard: true)
        let session = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: 2 * 3600,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true
        )
        XCTAssertEqual(session.removalGuard, true)
        XCTAssertEqual(shield.applyBlockListCount, 1)

        // Advance Settings > Date & Time by +2h05m (7500s) with 10s real monotonic time.
        clock.jumpWallIOS27(wallDelta: 7500, realElapsed: 10)

        XCTAssertEqual(session.logicalRemaining(clock: clock.flintClock), 7190)
        XCTAssertFalse(session.isLogicallyExpired(clock: clock.flintClock))
        let checkpointed = session.checkpointed(clock: clock.flintClock)
        XCTAssertEqual(checkpointed.remainingCheckpoint?.remaining, 7190)
        XCTAssertEqual(checkpointed.remainingCheckpoint?.timeUncertain, false)

        let report = c.reconcile()
        XCTAssertEqual(report.outcome, .running)
        XCTAssertEqual(report.timeVerdict, .wallAhead(seconds: 7500))
        XCTAssertEqual(shield.clearCount, 0, "shields must stay applied across a boottime: forward jump")
        XCTAssertEqual(store.active?.id, session.id)
        XCTAssertEqual(store.active?.removalGuard, true)

        // Monitor callback after a second +2h05m jump must also re-arm instead of completing.
        let currentMonitor = try XCTUnwrap(store.active?.monitorName)
        clock.jumpWallIOS27(wallDelta: 7500, realElapsed: 15)
        c.handleMonitorEvent(.intervalDidEnd, activity: currentMonitor)
        XCTAssertEqual(shield.clearCount, 0)
        XCTAssertEqual(store.active?.id, session.id)
        XCTAssertEqual(store.active?.logicalRemaining(clock: clock.flintClock), 7175)
    }

    func testHardcorePomodoroSurvivesIOS27BootTimeForwardJump2h05m() throws {
        let c = controller(removalGuard: true)
        let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        let session = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: plan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: plan
        )

        clock.jumpWallIOS27(wallDelta: 7500, realElapsed: 10)

        let report = c.reconcile()
        XCTAssertEqual(report.outcome, .running)
        XCTAssertEqual(shield.clearCount, 0)
        XCTAssertEqual(store.active?.id, session.id)
        XCTAssertEqual(store.active?.logicalRemaining(clock: clock.flintClock), plan.totalDuration - 10)
        let phase = store.active?.pomodoroPhase(clock: clock.flintClock)?.phase
        XCTAssertEqual(phase?.kind, .focus)
        XCTAssertEqual(phase?.round, 1)
    }

    func testTrueRebootWithMonotonicResetStillBehavesSafelyUnderBootTimeFallback() throws {
        let c = controller(removalGuard: true)
        _ = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: 2 * 3600,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true
        )
        clock.advance(600)
        _ = c.reconcile() // checkpoints remaining = 6600 at monotonic = 50_600

        // True reboot with monotonic reset (10 < 50_600) and wall rollback (-1h): never adds time.
        clock.rebootIOS27(wallDelta: -3600, newUptime: 10)
        let afterReboot = try XCTUnwrap(store.active).checkpointed(clock: clock.flintClock)
        XCTAssertEqual(afterReboot.remainingCheckpoint?.remaining, 6600)
        XCTAssertEqual(afterReboot.remainingCheckpoint?.timeUncertain, true)

        // Genuine expiry across a true reboot (powered off > 2h) completes cleanly.
        shield.clear()
        store.active = nil
        store.sessionSelections.removeAll()
        try? FileManager.default.removeItem(at: ledgerDirectory)
        let c2 = controller(removalGuard: true)
        clock.now = Date(timeIntervalSince1970: 1_793_206_800)
        clock.monotonic = 50_000
        clock.boot = "boottime:1793156800"
        _ = try c2.startBlockNow(
            selection: try appSelection("social"),
            duration: 2 * 3600,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true
        )
        clock.rebootIOS27(wallDelta: 7500, newUptime: 10)
        XCTAssertEqual(c2.reconcile().outcome, .finishedExpired)
    }

    func testLegacyUncheckpointedSessionSurvivesBootTimeForwardJump() {
        let legacy = FlintActiveSession(
            name: "Legacy",
            startedAt: clock.now,
            endsAt: clock.now.addingTimeInterval(2 * 3600),
            breakLevel: .hardcore,
            monitorName: "flint.session.legacy",
            monotonicStart: clock.monotonic,
            bootSessionID: clock.boot,
            plannedDuration: 2 * 3600
        )
        clock.jumpWallIOS27(wallDelta: 7500, realElapsed: 10)
        XCTAssertEqual(legacy.logicalRemaining(clock: clock.flintClock), 7190)
        XCTAssertEqual(legacy.logicalOverrun(clock: clock.flintClock), -7190)
        let saved = legacy.checkpointed(clock: clock.flintClock)
        XCTAssertEqual(saved.remainingCheckpoint?.remaining, 7190)
        XCTAssertEqual(saved.remainingCheckpoint?.timeUncertain, false)
    }

    // MARK: - P0-2: Allow List Pomodoro mode preservation and authority checkpoint guard

    func testHardcoreAllowListPomodoroSurvivesRest1AndReappliesAllowListInRound2() throws {
        let c = controller(removalGuard: true)
        let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        let allowed = try appSelection("phone", "maps")
        let session = try c.startBlockNow(
            selection: allowed,
            duration: plan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: plan,
            allowList: true
        )
        let carriers = FlintSessionController.pomodoroCarrierNames(for: session)
        XCTAssertEqual(session.allowListMode, true)
        XCTAssertEqual(shield.applyAllowListCount, 1)
        XCTAssertEqual(shield.applyBlockListCount, 0)

        // Enter planned rest 1 (triggers observingPomodoroPhase(1)).
        clock.advance(25 * 60 + 10)
        c.handlePomodoroCarrier(.intervalDidStart, activity: carriers[0])
        XCTAssertEqual(shield.clearCount, 1)
        XCTAssertEqual(store.active?.allowListMode, true)
        XCTAssertEqual(try ledger().peek().get().sessionAuthority?.latest?.session.allowListMode, true)

        // Enter focus round 2 (must reapply allow list, never block list).
        clock.advance(5 * 60 - 10)
        c.handlePomodoroCarrier(.intervalWillEndWarning, activity: carriers[0])
        XCTAssertEqual(store.active?.allowListMode, true)
        XCTAssertEqual(shield.applyAllowListCount, 2)
        XCTAssertEqual(shield.applyBlockListCount, 0)
    }

    func testHardcoreAllowListPomodoroSurvivesCarrierRepair() throws {
        let c = controller(removalGuard: true)
        let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        let session = try c.startBlockNow(
            selection: try appSelection("phone"),
            duration: plan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: plan,
            allowList: true
        )
        let carriers = FlintSessionController.pomodoroCarrierNames(for: session)
        registrar.registered.remove(carriers[1])

        let report1 = c.reconcile()
        XCTAssertEqual(report1.outcome, .running)
        XCTAssertFalse(report1.recordUnreadable)
        XCTAssertEqual(store.active?.allowListMode, true)
        XCTAssertEqual(store.active?.clockRearmCount, 1)
        XCTAssertEqual(shield.applyBlockListCount, 0)

        let report2 = c.reconcile()
        XCTAssertEqual(report2.outcome, .running)
        XCTAssertFalse(report2.recordUnreadable)
        XCTAssertEqual(store.active?.allowListMode, true)
        XCTAssertEqual(shield.applyBlockListCount, 0)
        XCTAssertGreaterThanOrEqual(shield.applyAllowListCount, 3)
    }

    func testSessionAuthorityCheckpointRejectsAllowListModeMutation() throws {
        let wall = clock.now
        let instant = FlintLedgerInstant(wall: wall, monotonic: 50_000, bootID: "boot-1")
        let allowSession = FlintActiveSession(
            id: "S-allow",
            name: "Allow Pomodoro",
            startedAt: wall,
            endsAt: wall.addingTimeInterval(3600),
            breakLevel: .hardcore,
            monitorName: "flint.session.allow",
            monotonicStart: 50_000,
            bootSessionID: "boot-1",
            plannedDuration: 3600,
            startRequestID: "req.allow",
            removalGuard: true,
            allFiniteGuard: UUID(),
            hardcoreGeneration: UUID(),
            pomodoro: .standard,
            pomodoroObservedPhase: 0,
            allowListMode: true
        )
        var authority = FlintSessionAuthority(initializedAt: wall)
        try authority.install(allowSession, selection: Data(), source: .pomodoro,
                              operationID: "req.allow", fingerprint: "fp", expectedRevision: 0, at: instant)
        try authority.markApplied(allowSession)

        // Mutating allowListMode (true -> nil) must be rejected by checkpoint(_:).
        let mutated = FlintActiveSession(
            id: allowSession.id, name: allowSession.name, startedAt: allowSession.startedAt,
            endsAt: allowSession.endsAt, breakLevel: allowSession.breakLevel,
            monitorName: allowSession.monitorName, monotonicStart: allowSession.monotonicStart,
            bootSessionID: allowSession.bootSessionID, plannedDuration: allowSession.plannedDuration,
            startRequestID: allowSession.startRequestID, removalGuard: allowSession.removalGuard,
            allFiniteGuard: allowSession.allFiniteGuard, hardcoreGeneration: allowSession.hardcoreGeneration,
            pomodoro: allowSession.pomodoro, pomodoroObservedPhase: 1, allowListMode: nil
        )
        XCTAssertThrowsError(try authority.checkpoint(mutated)) {
            XCTAssertEqual($0 as? FlintSessionAuthorityError, .generationMismatch)
        }
        XCTAssertEqual(authority.latest?.session.allowListMode, true)

        // Valid phase observation preserving all commitment fields succeeds.
        let valid = allowSession.observingPomodoroPhase(1)
        XCTAssertEqual(valid.allowListMode, true)
        XCTAssertEqual(valid.removalGuard, true)
        XCTAssertEqual(valid.allFiniteGuard, allowSession.allFiniteGuard)
        XCTAssertEqual(valid.hardcoreGeneration, allowSession.hardcoreGeneration)
        XCTAssertEqual(valid.pomodoro, allowSession.pomodoro)
        XCTAssertNoThrow(try authority.checkpoint(valid))
        XCTAssertEqual(authority.latest?.session.pomodoroObservedPhase, 1)
        XCTAssertEqual(authority.latest?.session.allowListMode, true)
    }

    // MARK: - P1-1: Hardcore replacement cannot introduce or widen planned rests

    func testPolicyDeniesReplacingContinuousHardcoreWithPomodoroPlannedRest() {
        let start = clock.now
        let continuous = FlintProtectionSnapshot<String>(
            mode: .blockList(applications: ["A"], categories: [], webDomains: []),
            tier: .hardcore,
            end: start.addingTimeInterval(60 * 60)
        )
        let pomodoro = FlintProtectionSnapshot<String>(
            mode: .blockList(applications: ["A"], categories: [], webDomains: []),
            tier: .hardcore,
            end: start.addingTimeInterval(70 * 60),
            plannedRests: [FlintPlannedRestWindow(start: start.addingTimeInterval(5 * 60),
                                                  end: start.addingTimeInterval(65 * 60))]
        )
        let cause = FlintCauseState(causeID: "c1", kind: .session, tier: .hardcore,
                                    isActive: true, end: continuous.end)
        XCTAssertFalse(FlintProtectionPolicy.dominates(pomodoro, over: continuous))
        XCTAssertEqual(FlintProtectionPolicy.decideReplace(pomodoro, over: continuous, for: cause),
                       .deny(.wouldWeakenHardcore))

        // Continuous superset replacement with >= end still dominates.
        let strongerContinuous = FlintProtectionSnapshot<String>(
            mode: .blockList(applications: ["A", "B"], categories: [], webDomains: []),
            tier: .hardcore,
            end: start.addingTimeInterval(70 * 60)
        )
        XCTAssertTrue(FlintProtectionPolicy.dominates(strongerContinuous, over: continuous))
        XCTAssertEqual(FlintProtectionPolicy.decideReplace(strongerContinuous, over: continuous, for: cause),
                       .allow(confirm: true))

        // Narrower rest strictly inside old rest dominates; shifted/widened rest does not.
        let narrower = FlintProtectionSnapshot<String>(
            mode: .blockList(applications: ["A"], categories: [], webDomains: []),
            tier: .hardcore,
            end: start.addingTimeInterval(75 * 60),
            plannedRests: [FlintPlannedRestWindow(start: start.addingTimeInterval(10 * 60),
                                                  end: start.addingTimeInterval(60 * 60))]
        )
        XCTAssertTrue(FlintProtectionPolicy.dominates(narrower, over: pomodoro))
        let shifted = FlintProtectionSnapshot<String>(
            mode: .blockList(applications: ["A"], categories: [], webDomains: []),
            tier: .hardcore,
            end: start.addingTimeInterval(75 * 60),
            plannedRests: [FlintPlannedRestWindow(start: start.addingTimeInterval(4 * 60),
                                                  end: start.addingTimeInterval(60 * 60))]
        )
        XCTAssertFalse(FlintProtectionPolicy.dominates(shifted, over: pomodoro))
    }

    func testControllerDeniesReplacingContinuousHardcoreWithPomodoroAndAllowsStrongerContinuous() throws {
        let c = controller(removalGuard: true)
        let targets = try appSelection("social")
        let continuous = try c.startBlockNow(
            selection: targets,
            duration: 60 * 60,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true
        )
        let weakPomodoro = FlintPomodoroPlan(focusMinutes: 5, restMinutes: 60, rounds: 2)!
        XCTAssertThrowsError(try c.startBlockNow(
            selection: targets,
            duration: weakPomodoro.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            replacing: true,
            confirmed: true,
            pomodoro: weakPomodoro
        )) { error in
            guard case FlintSessionError.replacementDenied = error else {
                return XCTFail("expected replacementDenied, got \(error)")
            }
        }
        XCTAssertEqual(store.active?.id, continuous.id)
        XCTAssertNil(store.active?.pomodoro)

        let stronger = try c.startBlockNow(
            selection: try appSelection("social", "video"),
            duration: 70 * 60,
            breakLevel: .hardcore,
            origin: .appUI,
            replacing: true,
            confirmed: true
        )
        XCTAssertNotEqual(stronger.id, continuous.id)
        XCTAssertEqual(store.active?.id, stronger.id)
    }

    func testControllerDeniesWideningPomodoroRestAndAllowsContinuousUpgrade() throws {
        let c = controller(removalGuard: true)
        let targets = try appSelection("social")
        let basePlan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        let running = try c.startBlockNow(
            selection: targets,
            duration: basePlan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: basePlan
        )

        let widerPlan = FlintPomodoroPlan(focusMinutes: 5, restMinutes: 60, rounds: 3)!
        XCTAssertThrowsError(try c.startBlockNow(
            selection: targets,
            duration: widerPlan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            replacing: true,
            confirmed: true,
            pomodoro: widerPlan
        )) { error in
            guard case FlintSessionError.replacementDenied = error else {
                return XCTFail("expected replacementDenied, got \(error)")
            }
        }
        XCTAssertEqual(store.active?.id, running.id)

        // Upgrading a Hardcore Pomodoro to a continuous Hardcore block of >= end dominates.
        let upgraded = try c.startBlockNow(
            selection: targets,
            duration: 120 * 60,
            breakLevel: .hardcore,
            origin: .appUI,
            replacing: true,
            confirmed: true
        )
        XCTAssertNotEqual(upgraded.id, running.id)
        XCTAssertNil(store.active?.pomodoro)
    }

    // MARK: - Blocker 1a: Post-reboot iOS 27 boottime: crash recovery & future monotonic fail-closed

    func testPostRebootIOS27BootTimeCrashBetweenLedgerAndStoreRecoversWithoutLockout() throws {
        let c = controller(removalGuard: true)
        let session = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: 1800,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true
        )
        let preRebootStored = try XCTUnwrap(store.active)
        XCTAssertEqual(preRebootStored.remainingCheckpoint?.monotonic, 50_000)
        XCTAssertEqual(preRebootStored.remainingCheckpoint?.remaining, 1800)

        // Reboot on iOS 27: old mono 50_000 -> new mono 10, wall +120s, shifted boottime:.
        clock.rebootIOS27(wallDelta: 120, newUptime: 10)
        let postRebootSaved = preRebootStored.checkpointed(clock: clock.flintClock)
        XCTAssertEqual(postRebootSaved.remainingCheckpoint?.remaining, 1680)
        XCTAssertEqual(postRebootSaved.remainingCheckpoint?.monotonic, 10)
        XCTAssertEqual(postRebootSaved.remainingCheckpoint?.timeUncertain, true)

        // Simulate crash between ledger.transaction(checkpoint) and store.saveActiveSession:
        // ledger has postRebootSaved; store still holds preRebootStored (mono 50_000, rem 1800).
        try ledger().transaction { state in
            try state.sessionAuthority?.checkpoint(postRebootSaved)
        }.get()
        XCTAssertEqual(store.active, preRebootStored)

        // Immediately after reboot (mono 11 < old mono 50_000): must remain readable and heal.
        clock.advance(1)
        let authority = try XCTUnwrap(try ledger().peek().get().sessionAuthority)
        let observed = try XCTUnwrap(
            authority.observedSession(matching: preRebootStored, clock: clock.flintClock),
            "post-reboot crash projection must not return nil / permanently lock out"
        )
        XCTAssertEqual(observed.remainingCheckpoint, postRebootSaved.remainingCheckpoint)
        XCTAssertEqual(observed.logicalRemaining(clock: clock.flintClock), 1679)
        XCTAssertFalse(FlintSessionAuthority.recordIsUnavailable(
            preRebootStored, recordPresent: true, authority: authority, clock: clock.flintClock))

        // Also stays readable even if uptime later exceeds pre-reboot monotonic (55_000 > 50_000),
        // so an expired post-reboot session completes instead of locking shields forever.
        clock.advance(55_000)
        let observedLate = try XCTUnwrap(
            authority.observedSession(matching: preRebootStored, clock: clock.flintClock),
            "must still recover when new boot uptime exceeds pre-reboot monotonic"
        )
        XCTAssertTrue(observedLate.isLogicallyExpired(clock: clock.flintClock))

        let report = c.reconcile()
        XCTAssertEqual(report.outcome, .finishedExpired)
        XCTAssertFalse(report.recordUnreadable)
        XCTAssertNil(store.active)
        XCTAssertEqual(shield.clearCount, 1)
        XCTAssertEqual(session.id, preRebootStored.id)
    }

    func testCorruptFutureSavedMonotonicStillFailsClosed() throws {
        let wall = clock.now
        let realBootClock = FlintClock(now: { wall }, monotonic: { 50_000 },
                                       bootSessionID: { "boot-real-1" }, calendar: { self.clock.flintClock.calendar() })
        let base = FlintActiveSession(
            id: "S-corrupt", name: "Focus", startedAt: wall, endsAt: wall.addingTimeInterval(1800),
            breakLevel: .hardcore, monitorName: "flint.session.corrupt",
            monotonicStart: 50_000, bootSessionID: "boot-real-1", plannedDuration: 1800, startRequestID: "req.corrupt"
        )
        let corruptSaved = FlintActiveSession(
            id: base.id, name: base.name, startedAt: base.startedAt, endsAt: base.endsAt,
            breakLevel: base.breakLevel, monitorName: base.monitorName,
            monotonicStart: base.monotonicStart, bootSessionID: base.bootSessionID,
            plannedDuration: base.plannedDuration, startRequestID: base.startRequestID,
            remainingCheckpoint: FlintSessionRemainingCheckpoint(
                remaining: 1700, wall: wall, monotonic: 60_000, bootID: "boot-real-1"
            )
        )
        var authority = FlintSessionAuthority(initializedAt: wall)
        authority.adopt(corruptSaved)

        let priorBootStored = FlintActiveSession(
            id: base.id, name: base.name, startedAt: base.startedAt, endsAt: base.endsAt,
            breakLevel: base.breakLevel, monitorName: base.monitorName,
            monotonicStart: base.monotonicStart, bootSessionID: base.bootSessionID,
            plannedDuration: base.plannedDuration, startRequestID: base.startRequestID,
            remainingCheckpoint: FlintSessionRemainingCheckpoint(
                remaining: 1800, wall: wall, monotonic: 100, bootID: "boot-real-0"
            )
        )
        XCTAssertNil(authority.observedSession(matching: priorBootStored, clock: realBootClock),
                     "corrupt future saved.monotonic on real boot ID must fail closed")
        XCTAssertTrue(FlintSessionAuthority.recordIsUnavailable(
            priorBootStored, recordPresent: true, authority: authority, clock: realBootClock))

        // Exact-matching boottime: with corrupt future saved.monotonic also fails closed.
        let bootTimeClock = FlintClock(now: { wall }, monotonic: { 50_000 },
                                       bootSessionID: { "boottime:1000" }, calendar: { self.clock.flintClock.calendar() })
        let corruptBootTime = FlintActiveSession(
            id: base.id, name: base.name, startedAt: base.startedAt, endsAt: base.endsAt,
            breakLevel: base.breakLevel, monitorName: base.monitorName,
            monotonicStart: 50_000, bootSessionID: "boottime:1000",
            plannedDuration: base.plannedDuration, startRequestID: base.startRequestID,
            remainingCheckpoint: FlintSessionRemainingCheckpoint(
                remaining: 1700, wall: wall, monotonic: 60_000, bootID: "boottime:1000"
            )
        )
        var bootTimeAuthority = FlintSessionAuthority(initializedAt: wall)
        bootTimeAuthority.adopt(corruptBootTime)
        XCTAssertNil(bootTimeAuthority.observedSession(matching: corruptBootTime, clock: bootTimeClock))
    }

    // MARK: - Blocker 1b: Shifted boottime: anti-tamper deadline & legacy start+planned checks

    func testTamperedZeroRemainingAndNaturalEndWithShiftedBootTimeIsRejected() throws {
        let c = controller(removalGuard: true)
        _ = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: 1800,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true
        )
        let canonical = try XCTUnwrap(store.active)
        let authority = try XCTUnwrap(try ledger().peek().get().sessionAuthority)

        // Jump wall +1h (shifts boottime:) with +10s real monotonic time.
        clock.jumpWallIOS27(wallDelta: 3600, realElapsed: 10)
        let shiftedBoot = try XCTUnwrap(clock.boot)
        XCTAssertNotEqual(shiftedBoot, canonical.remainingCheckpoint?.bootID)

        // Craft tampered UserDefaults projection: remaining=0 + naturalEndObservedAt,
        // shifted boottime:, observed.monotonic > saved.monotonic (both timeUncertain=false and true).
        for uncertain in [false, true] {
            let tampered = FlintActiveSession(
                id: canonical.id, name: canonical.name, startedAt: canonical.startedAt,
                endsAt: canonical.endsAt, breakLevel: canonical.breakLevel,
                monitorName: canonical.monitorName, monotonicStart: canonical.monotonicStart,
                bootSessionID: canonical.bootSessionID, autoClearTimeZoneID: canonical.autoClearTimeZoneID,
                autoClearUTCOffset: canonical.autoClearUTCOffset, usesEndWarning: canonical.usesEndWarning,
                rearmCount: canonical.rearmCount, lastRearmAt: canonical.lastRearmAt,
                contractVersion: canonical.contractVersion, origin: canonical.origin, ownerID: canonical.ownerID,
                plannedDuration: canonical.plannedDuration, startRequestID: canonical.startRequestID,
                clockRearmCount: canonical.clockRearmCount,
                remainingCheckpoint: FlintSessionRemainingCheckpoint(
                    remaining: 0, wall: clock.now, monotonic: clock.monotonic,
                    bootID: shiftedBoot, overrun: 0, timeUncertain: uncertain
                ),
                naturalEndObservedAt: clock.now,
                removalGuard: canonical.removalGuard, allFiniteGuard: canonical.allFiniteGuard,
                hardcoreGeneration: canonical.hardcoreGeneration, pomodoro: canonical.pomodoro,
                pomodoroObservedPhase: canonical.pomodoroObservedPhase, allowListMode: canonical.allowListMode
            )
            XCTAssertNil(authority.observedSession(matching: tampered, clock: clock.flintClock),
                         "tampered remaining=0 + naturalEndObservedAt (timeUncertain=\(uncertain)) must be rejected")
            store.active = tampered
            let report = c.reconcile()
            XCTAssertEqual(report.outcome, .running)
            XCTAssertTrue(report.recordUnreadable)
            XCTAssertEqual(shield.clearCount, 0, "tampered projection must never clear shields or terminate session")
        }

        // Legacy uncheckpointed canonical (saved == nil) also rejects tampered shifted boottime:.
        let legacyCanonical = FlintActiveSession(
            id: "S-legacy", name: "Legacy", startedAt: Date(timeIntervalSince1970: 1_793_206_800),
            endsAt: Date(timeIntervalSince1970: 1_793_206_800 + 1800), breakLevel: .hardcore,
            monitorName: "flint.session.legacy", monotonicStart: 50_000,
            bootSessionID: "boottime:1793156800", plannedDuration: 1800
        )
        var legacyAuthority = FlintSessionAuthority(initializedAt: legacyCanonical.startedAt)
        legacyAuthority.adopt(legacyCanonical)
        let tamperedLegacy = FlintActiveSession(
            id: legacyCanonical.id, name: legacyCanonical.name, startedAt: legacyCanonical.startedAt,
            endsAt: legacyCanonical.endsAt, breakLevel: legacyCanonical.breakLevel,
            monitorName: legacyCanonical.monitorName, monotonicStart: legacyCanonical.monotonicStart,
            bootSessionID: legacyCanonical.bootSessionID, plannedDuration: legacyCanonical.plannedDuration,
            remainingCheckpoint: FlintSessionRemainingCheckpoint(
                remaining: 0, wall: clock.now, monotonic: clock.monotonic, bootID: shiftedBoot
            ),
            naturalEndObservedAt: clock.now
        )
        XCTAssertNil(legacyAuthority.observedSession(matching: tamperedLegacy, clock: clock.flintClock))
    }

    func testSameBootShiftedObservedBootIDMatchesCurrentBootDuringLedgerOutage() throws {
        let initialWall = clock.now
        let canonical = FlintActiveSession(
            id: "S-outage", name: "Focus", startedAt: initialWall,
            endsAt: initialWall.addingTimeInterval(1800), breakLevel: .hardcore,
            monitorName: "flint.session.outage", monotonicStart: 50_000,
            bootSessionID: "boottime:1793156800", plannedDuration: 1800,
            remainingCheckpoint: FlintSessionRemainingCheckpoint(
                remaining: 1800, wall: initialWall, monotonic: 50_000, bootID: "boottime:1793156800"
            )
        )
        var authority = FlintSessionAuthority(initializedAt: initialWall)
        authority.adopt(canonical)

        // Reboot with wall rollback during ledger outage: observed.remaining == saved.remaining (1800),
        // then wall jumps +2h shifting boottime: — only line :164 isSameBootCandidate selects stored.
        clock.rebootIOS27(wallDelta: -3600, newUptime: 10)
        let outageObserved = canonical.checkpointed(clock: clock.flintClock)
        XCTAssertEqual(outageObserved.remainingCheckpoint?.remaining, 1800)
        clock.jumpWallIOS27(wallDelta: 7200, realElapsed: 15)

        let recovered = try XCTUnwrap(authority.observedSession(matching: outageObserved, clock: clock.flintClock))
        XCTAssertEqual(recovered.remainingCheckpoint, outageObserved.remainingCheckpoint)
        XCTAssertEqual(recovered.logicalRemaining(clock: clock.flintClock), 1785)
    }

    // MARK: - Blocker 2: Interrupted Pomodoro carrier repair recovery & commitment mutation guard

    func testInterruptedPomodoroCarrierRepairRecoversWithoutLockoutAndRejectsMutations() throws {
        let c = controller(removalGuard: true)
        let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        let session = try c.startBlockNow(
            selection: try appSelection("phone"),
            duration: plan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: plan,
            allowList: true
        )
        let staleStored = try XCTUnwrap(store.active)
        XCTAssertNil(staleStored.clockRearmCount)

        // Simulate crash between ledger.transaction(recordPomodoroCarrierRepair) and store.saveActiveSession:
        let ledgerUpdated = staleStored.withClockRearmCount(1)
        try ledger().transaction { state in
            try state.sessionAuthority?.recordPomodoroCarrierRepair(ledgerUpdated)
        }.get()
        XCTAssertNil(store.active?.clockRearmCount, "UserDefaults still has prior count before healing")

        // Authority must accept staleStored (keeping canonical's count=1) without lockout.
        let authority = try XCTUnwrap(try ledger().peek().get().sessionAuthority)
        let observed = try XCTUnwrap(authority.observedSession(matching: staleStored, clock: clock.flintClock))
        XCTAssertEqual(observed.clockRearmCount, 1)
        XCTAssertEqual(observed.allowListMode, true)
        XCTAssertFalse(FlintSessionAuthority.recordIsUnavailable(
            staleStored, recordPresent: true, authority: authority, clock: clock.flintClock))

        // Reconcile heals UserDefaults back to clockRearmCount = 1 cleanly.
        let report = c.reconcile()
        XCTAssertEqual(report.outcome, .running)
        XCTAssertFalse(report.recordUnreadable)
        XCTAssertEqual(store.active?.clockRearmCount, 1)
        XCTAssertEqual(store.active?.allowListMode, true)

        // Tampered upward clockRearmCount > canonical is rejected.
        XCTAssertNil(authority.observedSession(matching: staleStored.withClockRearmCount(2), clock: clock.flintClock))

        // recordPomodoroCarrierRepair must reject any non-clockRearmCount commitment mutation.
        var mutatedAuthority = authority
        let droppedAllowList = FlintActiveSession(
            id: session.id, name: session.name, startedAt: session.startedAt, endsAt: session.endsAt,
            breakLevel: session.breakLevel, monitorName: session.monitorName,
            monotonicStart: session.monotonicStart, bootSessionID: session.bootSessionID,
            autoClearTimeZoneID: session.autoClearTimeZoneID, autoClearUTCOffset: session.autoClearUTCOffset,
            usesEndWarning: session.usesEndWarning, rearmCount: session.rearmCount,
            lastRearmAt: session.lastRearmAt, contractVersion: session.contractVersion,
            origin: session.origin, ownerID: session.ownerID, plannedDuration: session.plannedDuration,
            startRequestID: session.startRequestID, clockRearmCount: 2,
            remainingCheckpoint: ledgerUpdated.remainingCheckpoint,
            removalGuard: session.removalGuard, allFiniteGuard: session.allFiniteGuard,
            hardcoreGeneration: session.hardcoreGeneration, pomodoro: session.pomodoro,
            pomodoroObservedPhase: session.pomodoroObservedPhase, allowListMode: nil
        )
        XCTAssertThrowsError(try mutatedAuthority.recordPomodoroCarrierRepair(droppedAllowList)) {
            XCTAssertEqual($0 as? FlintSessionAuthorityError, .generationMismatch)
        }
        let skippedCount = ledgerUpdated.withClockRearmCount(3)
        XCTAssertThrowsError(try mutatedAuthority.recordPomodoroCarrierRepair(skippedCount)) {
            XCTAssertEqual($0 as? FlintSessionAuthorityError, .generationMismatch)
        }
        XCTAssertEqual(mutatedAuthority, authority)
    }

    // MARK: - P2: Pomodoro wallAhead single-charge & deferred reconcile cap

    func testWallAheadMonitorEventChargesClockRearmOnceForPomodoro() throws {
        let c = controller(removalGuard: true)
        let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        var current = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: plan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: plan
        )
        for jump in 1...FlintSessionController.maximumClockChangeRearms {
            clock.jumpWallIOS27(wallDelta: 3600, realElapsed: 5)
            c.handleMonitorEvent(.intervalDidEnd, activity: current.monitorName)
            current = try XCTUnwrap(store.active)
            XCTAssertEqual(current.clockRearmCount, jump,
                           "jump \(jump) must charge clockRearmCount once, not double-charge")
            XCTAssertEqual(current.rearmCount ?? 0, 0)
        }
        // Next forward jump (9th) falls back to misfire budget after all 8 clock-change re-arms.
        clock.jumpWallIOS27(wallDelta: 3600, realElapsed: 5)
        c.handleMonitorEvent(.intervalDidEnd, activity: current.monitorName)
        XCTAssertEqual(store.active?.rearmCount, 1)
    }

    func testDeferredReconcileDoesNotIncrementClockRearmCountUnboundedly() throws {
        let c = controller(removalGuard: true)
        let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        _ = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: plan.totalDuration,
            breakLevel: .hardcore,
            source: .pomodoro,
            origin: .appUI,
            confirmed: true,
            pomodoro: plan
        )
        // First small forward drift (> 5s threshold) re-arms and stamps lastRearmAt.
        clock.jumpWallIOS27(wallDelta: 20, realElapsed: 5)
        let first = c.reconcile()
        XCTAssertTrue(first.rearmed)
        XCTAssertEqual(store.active?.clockRearmCount ?? 0, 0)

        // Second small forward drift within 60s repairInterval: rearm(.repair) returns .deferred.
        clock.jumpWallIOS27(wallDelta: 20, realElapsed: 5)
        let startsBefore = registrar.started.count
        for _ in 0..<15 {
            let report = c.reconcile()
            XCTAssertEqual(report.outcome, .running)
            XCTAssertFalse(report.rearmed)
        }
        XCTAssertEqual(store.active?.clockRearmCount ?? 0, 0,
                       "deferred reconcile must not increment clockRearmCount unboundedly")
        XCTAssertEqual(registrar.started.count, startsBefore,
                       "deferred reconcile must not repeatedly re-register carriers")
    }

    // MARK: - Additional coverage: backward jump + NTP jitter, Harder replacementScope, legacy Codable

    func testBackwardWallJumpAndNTPJitterKeepRunningSessionConsistentAndReadable() throws {
        let c = controller(removalGuard: true)
        let session = try c.startBlockNow(
            selection: try appSelection("social"),
            duration: 3600,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true
        )

        // NTP ±1s boottime: jitter stays consistent and readable.
        clock.jumpWallIOS27(wallDelta: 1, realElapsed: 10)
        let ntpReport = c.reconcile()
        XCTAssertEqual(ntpReport.outcome, .running)
        XCTAssertEqual(ntpReport.timeVerdict, .consistent)
        XCTAssertEqual(store.active?.logicalRemaining(clock: clock.flintClock), 3590)

        clock.jumpWallIOS27(wallDelta: -1, realElapsed: 10)
        let ntpBackReport = c.reconcile()
        XCTAssertEqual(ntpBackReport.outcome, .running)
        XCTAssertEqual(ntpBackReport.timeVerdict, .consistent)
        XCTAssertEqual(store.active?.logicalRemaining(clock: clock.flintClock), 3580)

        // Backward wall jump (-1h) shifts boottime: backward, reports .wallBehind, keeps remaining.
        clock.jumpWallIOS27(wallDelta: -3600, realElapsed: 10)
        let backReport = c.reconcile()
        XCTAssertEqual(backReport.outcome, .running)
        XCTAssertEqual(backReport.timeVerdict, .wallBehind(seconds: 3600))
        XCTAssertEqual(store.active?.id, session.id)
        XCTAssertEqual(store.active?.logicalRemaining(clock: clock.flintClock), 3570)
    }

    func testHarderPomodoroReplacementScopeDistinguishesCadencesAndRestartsWait() throws {
        let planA = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        let planB = FlintPomodoroPlan(focusMinutes: 15, restMinutes: 10, rounds: 4,
                                      longRestMinutes: 20, longRestEvery: 2)!
        let continuousScope = FlintSessionController.replacementScope(
            tier: .harder, duration: planA.totalDuration, targets: "T", allowList: false, pomodoro: nil
        )
        let scopeA = FlintSessionController.replacementScope(
            tier: .harder, duration: planA.totalDuration, targets: "T", allowList: false, pomodoro: planA
        )
        let scopeB = FlintSessionController.replacementScope(
            tier: .harder, duration: planA.totalDuration, targets: "T", allowList: false, pomodoro: planB
        )
        XCTAssertNotEqual(continuousScope, scopeA)
        XCTAssertNotEqual(scopeA, scopeB)
        XCTAssertTrue(scopeB.contains("pomodoro:15:10:4:20:2"))

        // Switching requested Pomodoro cadence while a Harder session runs restarts the Harder wait.
        let c = controller(removalGuard: false)
        let targets = try appSelection("social")
        _ = try c.startBlockNow(
            selection: targets, duration: 2 * 3600, breakLevel: .harder,
            origin: .appUI, confirmed: true
        )
        XCTAssertThrowsError(try c.startBlockNow(
            selection: targets, duration: planA.totalDuration, breakLevel: .harder,
            source: .pomodoro, origin: .appUI, replacing: true, confirmed: true, pomodoro: planA
        )) { error in
            guard case let FlintSessionError.replacementWaiting(remaining) = error else {
                return XCTFail("expected replacementWaiting, got \(error)")
            }
            XCTAssertEqual(remaining, 60, accuracy: 1)
        }
        clock.advance(45)
        // Requesting a different Pomodoro cadence must start a fresh 60s wait, not inherit 15s left.
        XCTAssertThrowsError(try c.startBlockNow(
            selection: targets, duration: planB.totalDuration, breakLevel: .harder,
            source: .pomodoro, origin: .appUI, replacing: true, confirmed: true, pomodoro: planB
        )) { error in
            guard case let FlintSessionError.replacementWaiting(remaining) = error else {
                return XCTFail("expected replacementWaiting, got \(error)")
            }
            XCTAssertEqual(remaining, 60, accuracy: 1)
        }
    }

    func testProtectionSnapshotLegacyCodableDecodeWithoutPlannedRests() throws {
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        let snapshot = FlintProtectionSnapshot<String>(
            mode: .blockList(applications: ["A"], categories: [], webDomains: []),
            tier: .hardcore,
            end: end,
            budget: 3
        )
        let encoded = try JSONEncoder().encode(snapshot)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(json["plannedRests"], "empty plannedRests omits key for wire compatibility")
        json.removeValue(forKey: "plannedRests")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(FlintProtectionSnapshot<String>.self, from: legacyData)
        XCTAssertEqual(decoded, snapshot)
        XCTAssertTrue(decoded.plannedRests.isEmpty)

        // Non-empty plannedRests round-trips cleanly.
        let withRests = FlintProtectionSnapshot<String>(
            mode: .allowList(allowedApplications: ["Phone"]),
            tier: .hardcore,
            end: end,
            plannedRests: [FlintPlannedRestWindow(start: end.addingTimeInterval(-600), end: end.addingTimeInterval(-300))]
        )
        let roundTripped = try JSONDecoder().decode(
            FlintProtectionSnapshot<String>.self,
            from: JSONEncoder().encode(withRests)
        )
        XCTAssertEqual(roundTripped, withRests)
    }
}

// MARK: - Test Fakes

private final class AntiBypassWebRestrictions: FlintSessionWebRestricting {
    var reconciled: [String] = []
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) { reconciled.append(session.monitorName) }
}

private final class AntiBypassShield: FlintSessionShielding {
    var applyBlockListCount = 0
    var applyAllowListCount = 0
    var clearCount = 0
    var retains = false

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
        let encoder = JSONEncoder()
        let apps = selection.applicationTokens
            .map { (try? encoder.encode($0))?.base64EncodedString() ?? "?" }
            .sorted().joined(separator: ",")
        return "apps:\(apps)"
    }

    func applyBlockList(_ selection: FamilyActivitySelection) throws {
        applyBlockListCount += 1
        retains = true
    }

    func applyAllowList(_ selection: FamilyActivitySelection) throws {
        applyAllowListCount += 1
        retains = true
    }

    func clear() {
        clearCount += 1
        retains = false
    }

    func retainsAppliedSettings() -> Bool { retains }
}

private final class AntiBypassRegistrar: FlintSessionActivityRegistering {
    var started: [(name: String, plan: FlintSessionAutoClearPlan)] = []
    var stopped: [String] = []
    var registered: Set<String> = []

    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        started.append((name, plan))
        registered.insert(name)
    }

    func stopMonitoring(_ names: [String]) {
        stopped += names
        registered.subtract(names)
    }

    func registeredActivityNames() -> Set<String> { registered }
}

private final class AntiBypassStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var selection: FamilyActivitySelection?
    var sessionSelections: [String: FamilyActivitySelection] = [:]

    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) { active = session }
    func clearActiveSession() { active = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        sessionSelections[sessionID] = selection
    }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? {
        sessionSelections[sessionID]
    }
    func clearSessionSelection() { sessionSelections.removeAll() }
    func isProtectionStateReadable() -> Bool { true }
}

private final class AntiBypassClock {
    var now = Date(timeIntervalSince1970: 1_793_206_800)
    var monotonic: TimeInterval = 50_000
    var boot: String? = "boottime:1793156800"
    var timeZone = TimeZone(identifier: "America/Los_Angeles")!

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        monotonic += seconds
    }

    func jumpWallIOS27(wallDelta: TimeInterval, realElapsed: TimeInterval = 10) {
        now = now.addingTimeInterval(wallDelta + realElapsed)
        monotonic += realElapsed
        boot = "boottime:\(Int(now.timeIntervalSince1970 - monotonic))"
    }

    func rebootIOS27(wallDelta: TimeInterval, newUptime: TimeInterval = 10) {
        now = now.addingTimeInterval(wallDelta)
        monotonic = newUptime
        boot = "boottime:\(Int(now.timeIntervalSince1970 - monotonic))"
    }

    var flintClock: FlintClock {
        FlintClock(
            now: { [unowned self] in self.now },
            monotonic: { [unowned self] in self.monotonic },
            bootSessionID: { [unowned self] in self.boot },
            calendar: { [unowned self] in
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = self.timeZone
                return cal
            }
        )
    }
}
