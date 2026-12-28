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
