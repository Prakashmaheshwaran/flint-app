import XCTest
import CryptoKit
import FamilyControls
import ManagedSettings
import DeviceActivity
@testable import FlintCore

/// Host/unit test suite covering all 21 acceptance cases (`AT-U01..AT-U21`) and 9 anti-bypass
/// invariants (`INV-1..INV-9`) for Add-Only Mid-Session Tightening (Batch 1).
/// Uses fake OS seams only — never boots a simulator or claims physical-device Screen Time proof.
final class FlintSessionTighteningTests: XCTestCase {

    private var shield: TightenFakeShield!
    private var registrar: TightenFakeRegistrar!
    private var store: TightenFakeStore!
    private var clock: TightenFakeClock!
    private var authorized = true
    private var preferences: FlintTestPreferences!
    private var defaults: UserDefaults!
    private var ledgerDirectory: URL!
    private var ledgerAvailable = true
    private var publications = 0

    override func setUp() {
        super.setUp()
        shield = TightenFakeShield()
        registrar = TightenFakeRegistrar()
        store = TightenFakeStore()
        clock = TightenFakeClock()
        authorized = true
        preferences = FlintTestPreferences()
        defaults = preferences.defaults
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-tighten-\(UUID().uuidString)", isDirectory: true)
        ledgerAvailable = true
        publications = 0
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
        afterStartCommit: @escaping () throws -> Void = {},
        captureRemovalGuard: @escaping () -> Bool = { false }
    ) -> FlintSessionController {
        let storeRef = customStore ?? self.store!
        let defaultsRef = self.defaults
        let dir = self.ledgerDirectory!
        let flintClock = clock.flintClock
        return FlintSessionController(environment: FlintSessionEnvironment(
            store: { storeAvailable ? storeRef : nil },
            shield: shield,
            webRestrictions: TightenNoWebRestrictions(),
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
            publishStatus: { [unowned self] in self.publications += 1 },
            transitionLock: transitionLock ?? { FlintSessionTransitionLock(directory: dir, timeout: 0.2) },
            monitorLockTimeout: 1,
            wait: { [unowned self] in self.clock.advance($0) },
            reconcileEmergencyPass: reconcilePass,
            prepareNewSession: { _ in .success(()) },
            recoveryGate: recoveryGate,
            afterStartCommit: afterStartCommit,
            captureRemovalGuard: captureRemovalGuard,
            removalGuardOffPending: { false },
            reconcileRemovalGuard: {}
        ))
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

    // MARK: - AT-U01: Active block-list session across Easy, Harder, and Hardcore

    func testATU01_TightenBlockListAcrossEasyHarderHardcore() throws {
        for level in [BreakLevel.easy, .harder, .hardcore] {
            tearDown()
            setUp()
            let c = makeController()
            let frozen = try selection(apps: ["AppA"])
            let active = try startSession(c, selection: frozen, minutes: level == .easy ? 0 : 30, level: level)
            let beforeApplies = shield.appliedBlockLists.count
            let beforePubs = publications

            let additions = try selection(apps: ["AppB"], categories: ["Cat1"], webs: ["Web1"])
            let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: additions)

            let expectedMerged = try selection(apps: ["AppA", "AppB"], categories: ["Cat1"], webs: ["Web1"])
            let expectedAdded = try selection(apps: ["AppB"], categories: ["Cat1"], webs: ["Web1"])
            let expectedCounts = FlintSessionTightenAddedCounts(applications: 1, categories: 1, webDomains: 1)

            XCTAssertEqual(outcome, .applied(merged: expectedMerged, added: expectedAdded, addedCounts: expectedCounts), "level=\(level)")
            XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), expectedMerged)
            XCTAssertEqual(shield.appliedBlockLists.count, beforeApplies + 1)
            XCTAssertEqual(shield.appliedBlockLists.last, expectedMerged)
            XCTAssertEqual(publications, beforePubs + 1)
        }
    }

    // MARK: - AT-U02: Pure monotonic superset (omitting frozen tokens never removes them)

    func testATU02_MonotonicSupersetNeverRemovesOriginalTokens() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"], categories: ["Cat1"], webs: ["Web1"])
        let active = try startSession(c, selection: frozen, minutes: 45, level: .hardcore)

        let additions = try selection(apps: ["AppB"])
        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: additions)

        let expectedMerged = try selection(apps: ["AppA", "AppB"], categories: ["Cat1"], webs: ["Web1"])
        guard case let .applied(merged, _, counts) = outcome else {
            return XCTFail("Expected .applied, got \(outcome)")
        }
        XCTAssertEqual(merged, expectedMerged)
        XCTAssertEqual(counts, FlintSessionTightenAddedCounts(applications: 1, categories: 0, webDomains: 0))
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), expectedMerged)
        XCTAssertEqual(shield.appliedBlockLists.last, expectedMerged)
        XCTAssertTrue(frozen.applicationTokens.isSubset(of: merged.applicationTokens))
        XCTAssertTrue(frozen.categoryTokens.isSubset(of: merged.categoryTokens))
        XCTAssertTrue(frozen.webDomainTokens.isSubset(of: merged.webDomainTokens))
    }

    // MARK: - AT-U03: Preserves includeEntireCategory == true via immutable initializer

    func testATU03_PreservesIncludeEntireCategoryTrue() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"], includeEntireCategory: true)
        let active = try startSession(c, selection: frozen, minutes: 30, level: .hardcore)

        let additions = try selection(apps: ["AppB"], includeEntireCategory: false)
        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: additions)

        guard case let .applied(merged, _, _) = outcome else {
            return XCTFail("Expected .applied, got \(outcome)")
        }
        XCTAssertTrue(merged.includeEntireCategory)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id)?.includeEntireCategory, true)
        XCTAssertEqual(shield.appliedBlockLists.last?.includeEntireCategory, true)
    }

    // MARK: - AT-U04: Allow List sessions rejected (INV-2)

    func testATU04_RejectsAllowListSessions() throws {
        let c = makeController()
        let allowed = try selection(apps: ["Phone"])
        let active = try startSession(c, selection: allowed, minutes: 30, level: .hardcore, allowList: true)
        let allowCallsBefore = shield.appliedAllowLists.count
        let blockCallsBefore = shield.appliedBlockLists.count

        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"]))
        XCTAssertEqual(outcome, .notAllowedForAllowList)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), allowed)
        XCTAssertEqual(shield.appliedAllowLists.count, allowCallsBefore)
        XCTAssertEqual(shield.appliedBlockLists.count, blockCallsBefore)
    }

    // MARK: - AT-U05: Commitment immutability & zero DeviceActivity re-registration (INV-3)

    func testATU05_CommitmentImmutabilityAndZeroRegistrarCalls() throws {
        // 1. Hardcore finite session with removalGuard
        let c = makeController(captureRemovalGuard: { true })
        let active = try startSession(c, selection: try selection(apps: ["AppA"]), minutes: 45, level: .hardcore)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let beforeBytes = try encoder.encode(try XCTUnwrap(store.active))
        let startsBefore = registrar.started.count
        let stopsBefore = registrar.stopped.count

        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"]))
        guard case .applied = outcome else { return XCTFail("Expected .applied, got \(outcome)") }
        let afterBytes = try encoder.encode(try XCTUnwrap(store.active))
        XCTAssertEqual(beforeBytes, afterBytes, "FlintActiveSession must be byte-for-byte identical")
        XCTAssertEqual(registrar.started.count, startsBefore)
        XCTAssertEqual(registrar.stopped.count, stopsBefore)

        // 2. Pomodoro chain after clock advance: all commitment fields & registrar untouched
        tearDown()
        setUp()
        let cp = makeController(captureRemovalGuard: { true })
        let plan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 3, longRestMinutes: 15, longRestEvery: 2))
        let pomo = try startSession(cp, selection: try selection(apps: ["AppA"]), minutes: 0, level: .hardcore, pomodoro: plan)
        let pomoStartsBefore = registrar.started.count
        let pomoStopsBefore = registrar.stopped.count
        clock.advance(120)

        let pomoOutcome = cp.tightenBlockList(expectedSessionID: pomo.id, additions: try selection(apps: ["AppB"]))
        guard case .applied = pomoOutcome else { return XCTFail("Expected .applied, got \(pomoOutcome)") }
        let afterPomo = try XCTUnwrap(store.active)
        XCTAssertTrue(FlintSessionAuthority.sameCommitment(pomo, afterPomo))
        XCTAssertEqual(afterPomo.endsAt, pomo.endsAt)
        XCTAssertEqual(afterPomo.plannedDuration, pomo.plannedDuration)
        XCTAssertEqual(afterPomo.monitorName, pomo.monitorName)
        XCTAssertEqual(afterPomo.hardcoreGeneration, pomo.hardcoreGeneration)
        XCTAssertEqual(afterPomo.removalGuard, pomo.removalGuard)
        XCTAssertEqual(afterPomo.pomodoro, pomo.pomodoro)
        XCTAssertEqual(registrar.started.count, pomoStartsBefore)
        XCTAssertEqual(registrar.stopped.count, pomoStopsBefore)
    }

    // MARK: - AT-U06: 50-token silent-drop guard (apps vs web domains separately, INV-4)

    func testATU06_FiftyTokenCapAppsAndWebDomainsIndependently() throws {
        // Apps overflow: 48 + 3 = 51
        let c = makeController()
        let frozen48Apps = try selection(apps: (1...48).map { "app-\($0)" })
        let active = try startSession(c, selection: frozen48Apps, minutes: 30, level: .hardcore)
        let savesBefore = store.saveSelectionCalls
        let appliesBefore = shield.appliedBlockLists.count

        let add3Apps = try selection(apps: ["extra-1", "extra-2", "extra-3"])
        let appOutcome = c.tightenBlockList(expectedSessionID: active.id, additions: add3Apps)
        XCTAssertEqual(
            appOutcome,
            .tokenCapExceeded(FlintSessionTightenCapOverflow(applicationsCount: 51, webDomainsCount: 0, cap: 50))
        )
        if case let .tokenCapExceeded(overflow) = appOutcome {
            XCTAssertTrue(overflow.exceedsApplications)
            XCTAssertFalse(overflow.exceedsWebDomains)
            XCTAssertEqual(
                overflow.message,
                "Adding these would reach 51 apps. Apple's limit is 50 — pick fewer apps or use a category instead."
            )
        }
        XCTAssertEqual(store.saveSelectionCalls, savesBefore)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), frozen48Apps)

        // Web domains overflow: 49 + 2 = 51
        tearDown()
        setUp()
        let c2 = makeController()
        let frozen49Webs = try selection(apps: ["app-1"], webs: (1...49).map { "web-\($0)" })
        let active2 = try startSession(c2, selection: frozen49Webs, minutes: 30, level: .hardcore)
        let savesBefore2 = store.saveSelectionCalls
        let appliesBefore2 = shield.appliedBlockLists.count

        let add2Webs = try selection(webs: ["extra-web-1", "extra-web-2"])
        let webOutcome = c2.tightenBlockList(expectedSessionID: active2.id, additions: add2Webs)
        XCTAssertEqual(
            webOutcome,
            .tokenCapExceeded(FlintSessionTightenCapOverflow(applicationsCount: 1, webDomainsCount: 51, cap: 50))
        )
        if case let .tokenCapExceeded(overflow) = webOutcome {
            XCTAssertFalse(overflow.exceedsApplications)
            XCTAssertTrue(overflow.exceedsWebDomains)
            XCTAssertEqual(
                overflow.message,
                "Adding these would reach 51 websites. Apple's limit is 50 — pick fewer websites instead."
            )
        }
        XCTAssertEqual(store.saveSelectionCalls, savesBefore2)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore2)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active2.id), frozen49Webs)
    }

    // MARK: - AT-U07: Duplicate-only and empty drafts return .noNewTargets

    func testATU07_NoNewTargetsDuplicateAndEmpty() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA", "AppB"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .hardcore)
        let appliesBefore = shield.appliedBlockLists.count
        let savesBefore = store.saveSelectionCalls

        XCTAssertEqual(c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppA"])), .noNewTargets)
        XCTAssertEqual(c.tightenBlockList(expectedSessionID: active.id, additions: FamilyActivitySelection()), .noNewTargets)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)
        XCTAssertEqual(store.saveSelectionCalls, savesBefore)
    }

    // MARK: - AT-U08: Fail closed on expired, nil snapshot, unreadable ledger, missing container

    func testATU08_FailClosedOnExpiredNilSelectionUnreadableLedgerMissingContainer() throws {
        // 1. Logically expired
        let c = makeController()
        let active = try startSession(c, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        let appliesBefore = shield.appliedBlockLists.count
        clock.advance(31 * 60)
        XCTAssertEqual(
            c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"])),
            .sessionEnded
        )
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)

        // 2. loadSessionSelection == nil (never treats nil as empty)
        tearDown()
        setUp()
        let c2 = makeController()
        let active2 = try startSession(c2, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        store.sessionSelections.removeAll()
        let appliesBefore2 = shield.appliedBlockLists.count
        XCTAssertEqual(
            c2.tightenBlockList(expectedSessionID: active2.id, additions: try selection(apps: ["AppB"])),
            .unavailable
        )
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore2)

        // 3. Ledger read fails
        tearDown()
        setUp()
        let c3 = makeController()
        let active3 = try startSession(c3, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        ledgerAvailable = false
        XCTAssertEqual(
            c3.tightenBlockList(expectedSessionID: active3.id, additions: try selection(apps: ["AppB"])),
            .unavailable
        )

        // 4. Container / store unavailable returns .unavailable (NOT .transitionBusy)
        let c4 = makeController(storeAvailable: false, transitionLock: { nil })
        XCTAssertEqual(
            c4.tightenBlockList(expectedSessionID: active3.id, additions: try selection(apps: ["AppB"])),
            .unavailable
        )
    }

    // MARK: - AT-U09: Recovery suspended, unauthorized, transition lock busy

    func testATU09_RejectsRecoverySuspendedUnauthorizedTransitionBusy() throws {
        // 1. Recovery suspended
        let c = makeController(recoveryGate: { .suspended(until: self.clock.now.addingTimeInterval(600)) })
        let cEnforcing = makeController()
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(cEnforcing, selection: frozen, minutes: 30, level: .hardcore)
        let appliesBefore = shield.appliedBlockLists.count

        XCTAssertEqual(
            c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"])),
            .recoverySuspended
        )
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), frozen)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)

        // 2. Unauthorized
        authorized = false
        XCTAssertEqual(
            cEnforcing.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"])),
            .notAuthorized
        )
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), frozen)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)
        authorized = true

        // 3. Cross-process transition lock held (busy)
        let lock = FlintSessionTransitionLock(directory: ledgerDirectory, timeout: 0.05)
        let held = try XCTUnwrap(lock.acquire(timeout: 0.2))
        defer { held.end() }
        let cBusy = makeController(transitionLock: { FlintSessionTransitionLock(directory: self.ledgerDirectory, timeout: 0.05) })
        XCTAssertEqual(
            cBusy.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"])),
            .transitionBusy
        )
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), frozen)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)
    }

    // MARK: - AT-U10: Shield throw rolls back to frozen; forward readback failure aborts pre-shield

    func testATU10_ForwardReadbackFailureAndApplyShieldThrowRollback() throws {
        // 1. Shield throw -> rolls back to frozen and verifies rollback readback
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .hardcore)
        shield.throwOnNextBlockList = true

        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"]))
        XCTAssertEqual(outcome, .unavailable)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), frozen)
        XCTAssertNotNil(FlintSessionHealth.load(from: defaults).lastArmFailure)

        // 2. Forward saveSessionSelection readback fails -> aborts BEFORE applyBlockList
        tearDown()
        setUp()
        let c2 = makeController()
        let frozen2 = try selection(apps: ["AppA"])
        let active2 = try startSession(c2, selection: frozen2, minutes: 30, level: .hardcore)
        let appliesBefore = shield.appliedBlockLists.count
        store.dropNextSessionSelectionWrite = true

        let outcome2 = c2.tightenBlockList(expectedSessionID: active2.id, additions: try selection(apps: ["AppB"]))
        XCTAssertEqual(outcome2, .unavailable)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore, "forward readback failure must abort before applyBlockList")
        XCTAssertEqual(store.loadSessionSelection(sessionID: active2.id), frozen2)
    }

    // MARK: - AT-U11: Option A ordinary 5-min break active -> .ordinaryBreakActive

    func testATU11_OrdinaryFiveMinuteBreakActiveRejected() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .easy)
        let appliesBefore = shield.appliedBlockLists.count

        // Seed an active 5-minute ordinary break record in the ledger.
        let now = FlintLedgerInstant(clock: clock.flintClock)
        let appATarget = FlintBreakScope.Target(kind: .application, token: try JSONEncoder().encode(try token("AppA") as ApplicationToken))
        let scope = FlintBreakScope(targets: [appATarget])
        var grants = FlintOrdinaryGrantState()
        let opID = try grants.newOperationID()
        let contributor = FlintBreakContributor(
            cause: FlintCauseState(causeID: active.id, kind: .session, tier: .easy, isActive: true, end: active.endsAt),
            selection: .blockList(scope),
            logicalEnd: FlintLedgerInstant(wall: try XCTUnwrap(active.endsAt), monotonic: now.monotonic + 1800, bootID: now.bootID),
            timeKnown: true,
            harder: nil
        )
        let authority = try FlintBreakAuthority(contributor: contributor, storeName: "flint")
        let grant = FlintBreakGrant(
            id: "break-grant-1",
            operationID: opID,
            scope: scope,
            causes: [authority.cause],
            acceptedAt: now,
            deadline: FlintLedgerInstant(wall: now.wall.addingTimeInterval(300), monotonic: now.monotonic + 300, bootID: now.bootID)
        )
        let record = FlintOrdinaryGrantState.Record(grant: grant, authorities: [authority])
        grants.records = [record]
        grants.acceptedOperations.insert(opID)
        try ledger().transaction { state in
            state.ordinaryGrants = grants
        }.get()

        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"]))
        XCTAssertEqual(outcome, .ordinaryBreakActive)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), frozen)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)
        let afterGrants = try ledger().peek().get().ordinaryGrants
        XCTAssertEqual(afterGrants?.records, [record], "active break record, scope, and deadline must remain untouched")
    }

    // MARK: - AT-U12: Pomodoro short rest (.rest) defers shield until next focus round

    func testATU12_PomodoroShortRestDeferredToNextFocusRound() throws {
        let c = makeController()
        let plan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 2))
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(c, selection: frozen, minutes: 0, level: .hardcore, pomodoro: plan)

        // Advance into short rest (26 min elapsed) and reconcile so rest clears shield.
        clock.advance(26 * 60)
        XCTAssertTrue(active.isInPomodoroRest(clock: clock.flintClock))
        _ = c.reconcile()
        let appliesDuringRest = shield.appliedBlockLists.count

        let additions = try selection(apps: ["AppB"])
        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: additions)
        let expectedMerged = try selection(apps: ["AppA", "AppB"])
        guard case let .appliedDeferredToFocus(merged, _, counts) = outcome else {
            return XCTFail("Expected .appliedDeferredToFocus, got \(outcome)")
        }
        XCTAssertEqual(merged, expectedMerged)
        XCTAssertEqual(counts, FlintSessionTightenAddedCounts(applications: 1))
        XCTAssertEqual(shield.appliedBlockLists.count, appliesDuringRest, "must not shield during rest")
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), expectedMerged)

        // Advance to round 2 focus (31 min elapsed) and reconcile -> applies merged {AppA, AppB}.
        clock.advance(5 * 60)
        XCTAssertFalse(active.isInPomodoroRest(clock: clock.flintClock))
        _ = c.reconcile()
        XCTAssertEqual(shield.appliedBlockLists.last, expectedMerged)
    }

    // MARK: - AT-U13: Reconcile preserves tightened selection mid-session and clears on expiry

    func testATU13_ReconcilePreservesTightenedSelectionThenClearsOnExpiry() throws {
        let c = makeController()
        let active = try startSession(c, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        let expectedMerged = try selection(apps: ["AppA", "AppB"])
        guard case .applied = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"])) else {
            return XCTFail("Expected .applied")
        }

        // Mid-session reconcile preserves merged.
        clock.advance(10 * 60)
        XCTAssertEqual(c.reconcile().outcome, .running)
        XCTAssertEqual(shield.appliedBlockLists.last, expectedMerged)
        XCTAssertEqual(store.loadSessionSelection(sessionID: active.id), expectedMerged)

        // Post-expiry reconcile clears shield and sessionSelection cleanly.
        clock.advance(21 * 60)
        XCTAssertEqual(c.reconcile().outcome, .finishedExpired)
        XCTAssertGreaterThan(shield.clearCount, 0)
        XCTAssertNil(store.loadSessionSelection(sessionID: active.id))
    }

    // MARK: - AT-U14: Privacy — zero app/website/category names in FlintProtectionStatusSnapshot

    func testATU14_PrivacyNoTargetNamesInProtectionStatusSnapshot() throws {
        let c = makeController()
        let active = try startSession(c, selection: try selection(apps: ["SecretAppA"]), minutes: 30, level: .hardcore)
        guard case .applied = c.tightenBlockList(
            expectedSessionID: active.id,
            additions: try selection(apps: ["SecretAppB"], categories: ["SecretCatC"], webs: ["secret-site.example"])
        ) else {
            return XCTFail("Expected .applied")
        }
        let inputs = FlintProtectionStatusBuilder.Inputs(
            now: clock.now,
            activeSession: .init(active, armed: true, logicalEnd: active.stableLogicalEnd(clock: clock.flintClock)),
            authorized: true,
            pass: .init(eligibility: .available),
            timeIntegrity: .consistent
        )
        let snapshot = FlintProtectionStatusBuilder.make(inputs)
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(json.contains("SecretAppA"))
        XCTAssertFalse(json.contains("SecretAppB"))
        XCTAssertFalse(json.contains("SecretCatC"))
        XCTAssertFalse(json.contains("secret-site.example"))
    }

    // MARK: - AT-U15: Pomodoro .longRest & phase-boundary crossings

    func testATU15_PomodoroLongRestAndPhaseBoundaryCrossings() throws {
        let c = makeController()
        let plan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 3, longRestMinutes: 15, longRestEvery: 2))
        let active = try startSession(c, selection: try selection(apps: ["AppA"]), minutes: 0, level: .hardcore, pomodoro: plan)

        // Advance to .longRest (after round 2: 25 + 5 + 25 = 55m, enter at 57m).
        clock.advance(57 * 60)
        XCTAssertEqual(active.pomodoroPhase(clock: clock.flintClock)?.phase?.kind, .longRest)
        XCTAssertTrue(active.isInPomodoroRest(clock: clock.flintClock))
        _ = c.reconcile()
        let appliesBeforeLongRest = shield.appliedBlockLists.count

        // Crossing focus -> longRest while sheet was open: commit obeys commit-time logical phase (.appliedDeferredToFocus).
        let longRestOutcome = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"]))
        guard case .appliedDeferredToFocus = longRestOutcome else {
            return XCTFail("Expected .appliedDeferredToFocus in .longRest, got \(longRestOutcome)")
        }
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBeforeLongRest, "shields must stay clear during .longRest")

        // Crossing longRest -> focus round 3 (at 70m, advance +14m -> 71m): commit obeys commit-time focus (.applied).
        clock.advance(14 * 60)
        XCTAssertEqual(active.pomodoroPhase(clock: clock.flintClock)?.phase?.kind, .focus)
        let focusOutcome = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppC"]))
        let expectedAll = try selection(apps: ["AppA", "AppB", "AppC"])
        guard case let .applied(merged, _, _) = focusOutcome else {
            return XCTFail("Expected .applied after crossing into round 3 focus, got \(focusOutcome)")
        }
        XCTAssertEqual(merged, expectedAll)
        XCTAssertEqual(shield.appliedBlockLists.last, expectedAll)
    }

    // MARK: - AT-U16: Cross-session TOCTOU (expectedSessionID mismatch)

    func testATU16_CrossSessionTOCTOUExpectedSessionIDMismatch() throws {
        let c = makeController()
        let sessionA = try startSession(c, selection: try selection(apps: ["AppA"]), minutes: 30, level: .easy)
        XCTAssertEqual(c.requestStop(route: .manualStop, confirmed: true), .stopped)
        let sessionBSelection = try selection(apps: ["AppBOnly"])
        let sessionB = try startSession(c, selection: sessionBSelection, minutes: 30, level: .hardcore)
        let appliesBefore = shield.appliedBlockLists.count

        let outcome = c.tightenBlockList(expectedSessionID: sessionA.id, additions: try selection(apps: ["AppInjected"]))
        XCTAssertEqual(outcome, .sessionChanged)
        XCTAssertEqual(store.loadSessionSelection(sessionID: sessionB.id), sessionBSelection)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore)
    }

    // MARK: - AT-U17: Emergency Pass pending drain & stale preview invalidation (INV-9)

    func testATU17_EmergencyPassPendingDrainAndStalePreviewInvalidation() throws {
        // (a) Pending undrained Emergency Pass (releasePending == true) drains first and terminates session.
        var drained = false
        var gate: FlintPassRecoveryGate = .enforcing
        var controllerRef: FlintSessionController?
        let cDrain = makeController(
            reconcilePass: {
                if !drained {
                    drained = true
                    gate = .suspended(until: self.clock.now.addingTimeInterval(900))
                    // Simulate committed Emergency Pass terminating the session on drain.
                    if let active = self.store.active {
                        _ = self.ledger().transaction { state in
                            try? state.sessionAuthority?.terminate(active, outcome: .stopped, route: "emergency_pass", at: self.clock.now)
                        }
                        self.store.active = nil
                        self.store.clearSessionSelection()
                        self.shield.clear()
                    }
                }
                return true
            },
            recoveryGate: { gate }
        )
        controllerRef = cDrain
        _ = controllerRef
        let activeA = try startSession(makeController(), selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        let appliesBeforeDrain = shield.appliedBlockLists.count

        let drainOutcome = cDrain.tightenBlockList(expectedSessionID: activeA.id, additions: try selection(apps: ["AppB"]))
        XCTAssertTrue(drained)
        XCTAssertEqual(drainOutcome, .recoverySuspended)
        XCTAssertNil(store.active)
        XCTAssertNil(store.loadSessionSelection(sessionID: activeA.id))
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBeforeDrain, "must never re-shield after pass drain")

        // (b) Stale preview returns .stalePreview after tightening; fresh preview terminates and retires merged.
        tearDown()
        setUp()
        for key in FlintRuleStoreKey.allCases {
            defaults.set(Data("[]".utf8), forKey: key.rawValue)
        }
        defaults.set(clock.now.timeIntervalSince1970, forKey: FlintProtectionLedger.initializedMarkerKey)
        let realStore = FlintGroupStore(projectionDefaults: defaults)
        let cPass = makeController(customStore: realStore)
        let activeB = try startSession(cPass, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)

        let passController = FlintEmergencyPassController(environment: .init(
            ledger: { self.ledger() },
            clock: clock.flintClock,
            scope: { state, now in
                try FlintEmergencyPassScope.load(
                    state: state,
                    at: now,
                    defaults: self.defaults,
                    calendar: self.clock.flintClock.calendar(),
                    hasThresholdShield: { _ in false }
                )
            },
            registerCarrier: { _, _, _ in },
            terminate: { sessions, acceptedAt in
                for s in sessions {
                    _ = cPass.endCommittedEmergencyPass(s, at: acceptedAt)
                }
            },
            release: { _ in },
            resume: { _, _ in },
            disable: { _ in },
            emit: { _ in }
        ))

        let stalePreview = try passController.preview().get()
        let mergedExpected = try selection(apps: ["AppA", "AppB"])
        guard case .applied(let merged, _, _) = cPass.tightenBlockList(
            expectedSessionID: activeB.id,
            additions: try selection(apps: ["AppB"])
        ) else {
            return XCTFail("Expected .applied")
        }
        XCTAssertEqual(merged, mergedExpected)

        // Using pre-tighten preview must fail with .stalePreview because flint.activeSession.selection changed.
        let staleUse = passController.use(previewRevision: stalePreview.revision, operationID: "pass-stale-1")
        if case .failure(.stalePreview) = staleUse {
            // Expected
        } else {
            XCTFail("Expected .stalePreview, got \(staleUse)")
        }
        XCTAssertNotNil(realStore.loadActiveSession())

        // Fresh preview + use permanently terminates the tightened session and retires merged.
        let freshPreview = try passController.preview().get()
        XCTAssertNotEqual(freshPreview.revision, stalePreview.revision)
        _ = try passController.use(previewRevision: freshPreview.revision, operationID: "pass-fresh-1").get()
        XCTAssertNil(realStore.loadActiveSession())
        XCTAssertNil(realStore.loadSessionSelection(sessionID: activeB.id))
    }

    // MARK: - AT-U18: .installing generation, crash-between-save-and-shield, rollback double-fault

    func testATU18_InstallingGenerationCrashBeforeShieldAndRollbackDoubleFault() throws {
        // (a) Interrupted .installing generation resolves cleanly before tightening.
        enum Crash: Error { case interrupted }
        let interrupted = makeController(afterStartCommit: { throw Crash.interrupted })
        XCTAssertThrowsError(try interrupted.startBlockNow(
            selection: try selection(apps: ["AppA"]),
            duration: 1800,
            breakLevel: .hardcore,
            origin: .appUI,
            requestID: "installing-crash",
            confirmed: true
        ))
        let installingID = try XCTUnwrap(ledger().peek().get().sessionAuthority?.latest?.session.id)
        XCTAssertEqual(try ledger().peek().get().sessionAuthority?.latest?.phase, .installing)

        let recovered = makeController()
        let outcomeA = recovered.tightenBlockList(expectedSessionID: installingID, additions: try selection(apps: ["AppB"]))
        guard case let .applied(mergedA, _, _) = outcomeA else {
            return XCTFail("Expected installing generation to resolve and tighten, got \(outcomeA)")
        }
        XCTAssertEqual(mergedA, try selection(apps: ["AppA", "AppB"]))
        XCTAssertEqual(try ledger().peek().get().sessionAuthority?.latest?.phase, .applied)

        // (b) Simulated crash after saveSessionSelection(merged) before applyShield(merged):
        // reconcile() and subsequent rearm() converge forward to merged.
        tearDown()
        setUp()
        let cB = makeController()
        let activeB = try startSession(cB, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        let mergedB = try selection(apps: ["AppA", "AppB"])
        store.saveSessionSelection(mergedB, sessionID: activeB.id)
        XCTAssertEqual(cB.reconcile().outcome, .running)
        XCTAssertEqual(shield.appliedBlockLists.last, mergedB)

        // Trigger a rearm by dropping the registration and reconciling again -> preserves mergedB.
        registrar.registered.removeAll()
        clock.advance(120)
        let rearmReport = cB.reconcile()
        XCTAssertTrue(rearmReport.rearmed)
        XCTAssertEqual(store.loadSessionSelection(sessionID: activeB.id), mergedB)
        XCTAssertEqual(shield.appliedBlockLists.last, mergedB)

        // (c) Double-fault: applyShield throws AND rollback readback fails.
        tearDown()
        setUp()
        let cC = makeController()
        let activeC = try startSession(cC, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        shield.throwOnNextBlockList = true
        store.dropSecondSessionSelectionWrite = true // forward write succeeds, rollback write is dropped

        let doubleFault = cC.tightenBlockList(expectedSessionID: activeC.id, additions: try selection(apps: ["AppB"]))
        XCTAssertEqual(doubleFault, .unavailable)
        XCTAssertEqual(store.clearSessionSelectionCalls, 0, "double-fault must NEVER call clearSessionSelection()")
        let failure = try XCTUnwrap(FlintSessionHealth.load(from: defaults).lastArmFailure)
        XCTAssertTrue(failure.reason.contains("tighten_rollback_readback_failed"))
        XCTAssertNotNil(store.loadSessionSelection(sessionID: activeC.id))
    }

    // MARK: - AT-U19: Pending Harder break wait invalidated on tighten (INV-7)

    func testATU19_PendingHarderBreakWaitInvalidatedOnTighten() throws {
        let c = makeController()
        let frozen = try selection(apps: ["AppA"])
        let active = try startSession(c, selection: frozen, minutes: 30, level: .harder)
        let now = FlintLedgerInstant(clock: clock.flintClock)

        // Seed a pending Harder break wait (grants.pending + harder[active.id].pending with kind == "break").
        let appATarget = FlintBreakScope.Target(kind: .application, token: try JSONEncoder().encode(try token("AppA") as ApplicationToken))
        let scope = FlintBreakScope(targets: [appATarget])
        var grants = FlintOrdinaryGrantState()
        let opID = try grants.newOperationID()
        let pendingReq = FlintBreakAuthorization.Request(operationID: opID, scope: scope)
        grants.pending = pendingReq
        try ledger().transaction { state in
            state.ordinaryGrants = grants
            state.harder[active.id] = FlintLedgerState.Harder(
                committedCount: 1,
                pending: FlintLedgerState.PendingWait(
                    operationID: opID,
                    kind: "break",
                    scope: ["stale-scope"],
                    requestedAt: now,
                    wait: 300
                )
            )
        }.get()

        let outcome = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"]))
        guard case .applied = outcome else { return XCTFail("Expected .applied, got \(outcome)") }

        let updated = try ledger().peek().get()
        XCTAssertNil(updated.ordinaryGrants?.pending, "grants.pending must be cleared on tighten")
        XCTAssertNil(updated.harder[active.id]?.pending, "pending break wait must be cancelled on tighten")
        XCTAssertEqual(updated.harder[active.id]?.committedCount, 1, "committed Harder count must be preserved")
    }

    // MARK: - AT-U20: Dual >50 cap, legacy nil fallback refusal, Today default isolation, Open Credit coverage

    func testATU20_DualOverflowLegacyNilFallbackRefusalTodayDefaultIsolationOpenCreditCoverage() throws {
        // (a) Simultaneous apps > 50 and webDomains > 50
        let c = makeController()
        let frozenBoth = try selection(
            apps: (1...48).map { "a-\($0)" },
            webs: (1...49).map { "w-\($0)" }
        )
        let active = try startSession(c, selection: frozenBoth, minutes: 30, level: .hardcore)
        let dualAdd = try selection(apps: ["a-49", "a-50", "a-51", "a-52"], webs: ["w-50", "w-51"])
        let dualOutcome = c.tightenBlockList(expectedSessionID: active.id, additions: dualAdd)
        XCTAssertEqual(
            dualOutcome,
            .tokenCapExceeded(FlintSessionTightenCapOverflow(applicationsCount: 52, webDomainsCount: 51, cap: 50))
        )
        if case let .tokenCapExceeded(overflow) = dualOutcome {
            XCTAssertTrue(overflow.exceedsApplications)
            XCTAssertTrue(overflow.exceedsWebDomains)
            XCTAssertEqual(
                overflow.message,
                "Adding these would reach 52 apps and 51 websites. Apple's limit is 50 each — pick fewer items or use a category for apps."
            )
        }

        // (b) Legacy session with loadSessionSelection == nil and non-empty store.loadSelection() fails closed.
        tearDown()
        setUp()
        let cLegacy = makeController()
        let legacyActive = try startSession(cLegacy, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        store.selection = try selection(apps: ["TodayDefaultApp"])
        store.sessionSelections.removeAll()
        XCTAssertEqual(
            cLegacy.tightenBlockList(expectedSessionID: legacyActive.id, additions: try selection(apps: ["AppB"])),
            .unavailable
        )

        // (c) Successful tighten leaves flint.selection (Today default) untouched.
        tearDown()
        setUp()
        let cToday = makeController()
        let activeToday = try startSession(cToday, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        let todayDefault = try selection(apps: ["TodayPickerApp"])
        store.selection = todayDefault
        guard case .applied = cToday.tightenBlockList(expectedSessionID: activeToday.id, additions: try selection(apps: ["AppB"])) else {
            return XCTFail("Expected .applied")
        }
        XCTAssertEqual(store.selection, todayDefault, "Today picker default must remain untouched")

        // (d) Adding a category flips FlintProtectionStatus.coverageScopes for the session to .unknown.
        guard case let .applied(mergedWithCat, _, _) = cToday.tightenBlockList(
            expectedSessionID: activeToday.id,
            additions: try selection(categories: ["SocialCat"])
        ) else {
            return XCTFail("Expected .applied when adding category")
        }
        let inputs = FlintProtectionStatus.CoverageInputs(
            protection: FlintProtectionStatusBuilder.Inputs(
                now: clock.now,
                activeSession: .init(activeToday, armed: true, logicalEnd: activeToday.stableLogicalEnd(clock: clock.flintClock)),
                authorized: true,
                pass: .init(eligibility: .available),
                timeIntegrity: .consistent
            ),
            sessionSelection: mergedWithCat,
            sessionAllowListMode: false
        )
        let scopes = FlintProtectionStatus.coverageScopes(for: inputs)
        XCTAssertEqual(scopes[activeToday.id], FlintProtectionStatus.TargetScope.unknown, "adding a category must fail Open Credit coverage closed (.unknown)")
    }

    // MARK: - AT-U21: App Deletion Guard ownership unchanged & monitor intervalDidStart applies merged

    func testATU21_RemovalGuardOwnershipUnchangedAndMonitorIntervalDidStartAppliesMerged() throws {
        let c = makeController(captureRemovalGuard: { true })
        let active = try startSession(c, selection: try selection(apps: ["AppA"]), minutes: 30, level: .hardcore)
        XCTAssertEqual(active.removalGuard, true)

        let stateBefore = try ledger().peek().get()
        let ownersBefore = try XCTUnwrap(FlintRemovalGuardInventory.project(
            session: active,
            recordPresent: true,
            state: stateBefore,
            schedules: [],
            limits: [],
            openLimits: [],
            activities: registrar.registered,
            clock: clock.flintClock
        ))

        let expectedMerged = try selection(apps: ["AppA", "AppB"])
        guard case .applied = c.tightenBlockList(expectedSessionID: active.id, additions: try selection(apps: ["AppB"])) else {
            return XCTFail("Expected .applied")
        }

        let stateAfter = try ledger().peek().get()
        let ownersAfter = try XCTUnwrap(FlintRemovalGuardInventory.project(
            session: try XCTUnwrap(store.active),
            recordPresent: true,
            state: stateAfter,
            schedules: [],
            limits: [],
            openLimits: [],
            activities: registrar.registered,
            clock: clock.flintClock
        ))
        XCTAssertEqual(ownersBefore, ownersAfter, "FlintRemovalGuardReconciler ownership must remain identical")

        // Monitor intervalDidStart applies merged selection.
        let appliesBefore = shield.appliedBlockLists.count
        c.handleMonitorEvent(.intervalDidStart, activity: active.monitorName)
        XCTAssertEqual(shield.appliedBlockLists.count, appliesBefore + 1)
        XCTAssertEqual(shield.appliedBlockLists.last, expectedMerged)
    }
}

// MARK: - Local test fakes

private struct TightenNoWebRestrictions: FlintSessionWebRestricting {
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class TightenFakeShield: FlintSessionShielding {
    var appliedBlockLists: [FamilyActivitySelection] = []
    var appliedAllowLists: [FamilyActivitySelection] = []
    var clearCount = 0
    var throwOnNextBlockList = false
    var retainsSettings = false

    struct InjectedFailure: Error {}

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
        func encoded<T: Encodable>(_ tokens: Set<T>, _ tag: String) -> [String] {
            tokens.map { tag + ((try? encoder.encode($0))?.base64EncodedString() ?? "?") }
        }
        let parts = (encoded(selection.applicationTokens, "a:")
                     + encoded(selection.categoryTokens, "c:")
                     + encoded(selection.webDomainTokens, "w:")
                     + ["entire:\(selection.includeEntireCategory)"]).sorted()
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func applyBlockList(_ selection: FamilyActivitySelection) throws {
        if throwOnNextBlockList {
            throwOnNextBlockList = false
            throw InjectedFailure()
        }
        appliedBlockLists.append(selection)
        retainsSettings = true
    }

    func applyAllowList(_ selection: FamilyActivitySelection) throws {
        appliedAllowLists.append(selection)
        retainsSettings = true
    }

    func clear() {
        clearCount += 1
        retainsSettings = false
    }

    func retainsAppliedSettings() -> Bool { retainsSettings }
}

private final class TightenFakeRegistrar: FlintSessionActivityRegistering {
    var started: [(String, FlintSessionAutoClearPlan)] = []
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

private final class TightenFakeStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var selection: FamilyActivitySelection?
    var sessionSelections: [String: FamilyActivitySelection] = [:]
    var readable = true
    var saveSelectionCalls = 0
    var clearSessionSelectionCalls = 0
    var dropNextSessionSelectionWrite = false
    var dropSecondSessionSelectionWrite = false
    private var writesSinceDoubleFaultArm = 0

    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) { active = session }
    func clearActiveSession() { active = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }

    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        saveSelectionCalls += 1
        if dropNextSessionSelectionWrite {
            dropNextSessionSelectionWrite = false
            return
        }
        if dropSecondSessionSelectionWrite {
            writesSinceDoubleFaultArm += 1
            if writesSinceDoubleFaultArm == 2 {
                dropSecondSessionSelectionWrite = false
                writesSinceDoubleFaultArm = 0
                return
            }
        }
        sessionSelections[sessionID] = selection
    }

    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { sessionSelections[sessionID] }

    func clearSessionSelection() {
        clearSessionSelectionCalls += 1
        sessionSelections.removeAll()
    }

    func sessionSelectionOwner() -> String? { sessionSelections.keys.first }
    func isProtectionStateReadable() -> Bool { readable }
}

private final class TightenFakeClock {
    var now = Date(timeIntervalSince1970: 1_793_206_800)
    var monotonic: TimeInterval = 50_000
    var boot: String? = "boot-tighten-1"
    var timeZone = TimeZone(identifier: "America/Los_Angeles")!

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        monotonic += seconds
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
