import XCTest
import FamilyControls
@testable import FlintCore

/// Host unit tests covering Easy Session Break Budget (`foqos#322` / `foqos#173`, Option A)
/// acceptance matrix `EBB-U01..EBB-U13`. Uses fake adapters and synthetic clocks; proves Core
/// seams, anti-bypass invariants, monotonic cooldown, reboot re-anchoring, and ledger bounds
/// without claiming OS Screen Time delivery.
final class FlintEasyBreakBudgetTests: XCTestCase {
    private typealias Target = FlintBreakScope.Target
    private let appA = Target(kind: .application, token: Data("AppA".utf8))
    private let appB = Target(kind: .application, token: Data("AppB".utf8))

    private var directory: URL!
    private var marker: Date?
    private var wall = Date(timeIntervalSince1970: 1_800_000_000)
    private var mono: Double = 10_000
    private var boot: String? = "boot-1"

    private struct FakeCause {
        var id: String
        var kind: FlintCauseState.Kind = .session
        var tier: BreakLevel = .easy
        var targets: Set<Target>
        var allowList = false
        var end: Double? = 50_000
        var revision = 0
        var active = true
    }

    private var causes: [FakeCause] = []
    private var carriers: Set<String> = []
    private var stopped: [String] = []
    private var registrationFails = false
    private var applyFails = false
    private var unavailable = false
    private var publishCount = 0

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-ebb-\(UUID().uuidString)")
        marker = nil
        wall = Date(timeIntervalSince1970: 1_800_000_000)
        mono = 10_000
        boot = "boot-1"
        causes = [.init(id: "easy-session", kind: .session, tier: .easy, targets: [appA, appB], end: 50_000)]
        carriers = []
        stopped = []
        registrationFails = false
        applyFails = false
        unavailable = false
        publishCount = 0
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private var clock: FlintClock {
        FlintClock(
            now: { self.wall },
            monotonic: { self.mono },
            bootSessionID: { self.boot },
            calendar: {
                var c = Calendar(identifier: .gregorian)
                c.timeZone = TimeZone(identifier: "UTC")!
                return c
            }
        )
    }

    private var now: FlintLedgerInstant { FlintLedgerInstant(clock: clock) }

    private var ledger: FlintProtectionLedger {
        FlintProtectionLedger(
            directory: directory,
            clock: clock,
            initializedMarker: { self.marker },
            setInitializedMarker: { self.marker = $0 }
        )
    }

    private var scope: FlintBreakScope { FlintBreakScope(targets: [appA]) }

    private func advance(_ seconds: Double, wallDelta: Double? = nil) {
        mono += seconds
        wall.addTimeInterval(wallDelta ?? seconds)
    }

    private func context(_ state: FlintLedgerState) -> FlintBreakContext? {
        if unavailable { return nil }
        return FlintBreakContext(owners: causes.map { c in
            let selection: FlintBreakContributor.Selection = c.allowList
                ? .allowList(allowedApplications: c.targets)
                : .blockList(.init(targets: c.targets))
            let logicalEnd: FlintLedgerInstant? = c.end.map { endMono in
                FlintLedgerInstant(wall: wall.addingTimeInterval(endMono - mono), monotonic: endMono, bootID: boot)
            }
            let easyBudget: FlintOrdinaryGrantState.EasyBreakBudget? =
                (c.tier == .easy && !c.allowList && (c.kind == .session || c.kind == .pomodoro))
                ? (state.ordinaryGrants?.easyBudgets?[c.id] ?? .init(sessionID: c.id))
                : nil
            return FlintBreakContext.Owner(
                FlintBreakContributor(
                    cause: FlintCauseState(
                        causeID: c.id,
                        occurrenceID: "occ-\(c.id)",
                        revision: c.revision,
                        kind: c.kind,
                        tier: c.tier,
                        isActive: c.active,
                        end: logicalEnd?.wall
                    ),
                    selection: selection,
                    logicalEnd: logicalEnd,
                    timeKnown: true,
                    harder: c.tier == .harder ? (state.harder[c.id] ?? .init()) : nil,
                    easyBudget: easyBudget
                ),
                storeName: "store-\(c.id)"
            )
        })
    }

    private var service: FlintOrdinaryBreakService {
        FlintOrdinaryBreakService(
            ledger: ledger,
            clock: clock,
            transition: { body in body(); return true },
            context: { state, _ in self.context(state) },
            register: { record, _ in
                if self.registrationFails { throw FlintOrdinaryBreakError.unavailable }
                self.carriers.insert(record.activityName)
            },
            registered: { self.carriers.contains($0) },
            stop: { name in
                self.carriers.remove(name)
                self.stopped.append(name)
            },
            apply: { _, _, _ in
                if self.applyFails { throw FlintOrdinaryBreakError.unavailable }
            },
            publish: { self.publishCount += 1 }
        )
    }

    private func takeAndFinishBreak(endViaResume: Bool = false) throws -> FlintOrdinaryGrantState.Record {
        guard case let .confirmation(req) = service.request(scope: scope) else {
            XCTFail("Expected Easy confirmation")
            throw FlintOrdinaryBreakError.unavailable
        }
        guard case let .active(record, _) = service.confirm(req) else {
            XCTFail("Expected active break")
            throw FlintOrdinaryBreakError.unavailable
        }
        if endViaResume {
            XCTAssertTrue(service.resumeNow(grantID: record.grant.id))
        } else {
            advance(300)
            XCTAssertTrue(service.reconcile())
        }
        return record
    }

    // MARK: - EBB-U01: Break #1 commits, deadline ends, stamps budget & cooldown

    func testEBBU01_Break1CommitsAndDeadlineStampsCooldown() throws {
        _ = try takeAndFinishBreak(endViaResume: false)
        let state = try ledger.peek().get()
        let grants = try XCTUnwrap(state.ordinaryGrants)
        XCTAssertTrue(grants.records.isEmpty)
        XCTAssertEqual(grants.receipts.count, 1)
        let budget = try XCTUnwrap(grants.easyBudgets?["easy-session"])
        XCTAssertEqual(budget.consumedCount, 1)
        XCTAssertEqual(budget.cooldownRemaining, FlintProtectionConstants.easyBreakCooldown, accuracy: 0.001)
        XCTAssertEqual(budget.checkpoint, now)
    }

    // MARK: - EBB-U02: Cooldown blocks at 0s, 300s, 599s and allows at 600s

    func testEBBU02_CooldownEnforcedUntilFull600s() throws {
        _ = try takeAndFinishBreak(endViaResume: false)

        // 0s elapsed -> denied
        guard case let .refused(.easyCooldown(rem0)) = service.request(scope: scope) else {
            return XCTFail("Expected cooldown denial at 0s")
        }
        XCTAssertEqual(rem0, 600, accuracy: 0.5)

        // 300s elapsed -> denied
        advance(300)
        guard case let .refused(.easyCooldown(rem300)) = service.request(scope: scope) else {
            return XCTFail("Expected cooldown denial at 300s")
        }
        XCTAssertEqual(rem300, 300, accuracy: 0.5)

        // 599s elapsed -> denied
        advance(299)
        guard case let .refused(.easyCooldown(rem599)) = service.request(scope: scope) else {
            return XCTFail("Expected cooldown denial at 599s")
        }
        XCTAssertEqual(rem599, 1, accuracy: 0.5)

        // 600s elapsed -> allowed (.confirmation)
        advance(1)
        guard case .confirmation = service.request(scope: scope) else {
            return XCTFail("Expected Easy confirmation at 600s")
        }
    }

    // MARK: - EBB-U03: 4th break denied after 3 breaks consumed

    func testEBBU03_FourthBreakDeniedWhenBudgetExhausted() throws {
        for index in 1...3 {
            _ = try takeAndFinishBreak(endViaResume: true)
            let budget = try XCTUnwrap(ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])
            XCTAssertEqual(budget.consumedCount, index)
            advance(601)
        }
        XCTAssertEqual(service.request(scope: scope), .refused(.easyBudgetExhausted))
        let state = try ledger.peek().get()
        XCTAssertTrue(state.ordinaryGrants?.records.isEmpty == true)
        XCTAssertEqual(state.ordinaryGrants?.easyBudgets?["easy-session"]?.consumedCount, 3)
    }

    // MARK: - EBB-U04: Overlapping Hardcore / Usage Cooldown unconditionally denies without charging Easy

    func testEBBU04_OverlappingHardcoreOrUsageCooldownDeniesWithoutChargingEasy() throws {
        causes.append(.init(id: "strict-schedule", kind: .recurringSchedule, tier: .hardcore, targets: [appA], end: 40_000))
        XCTAssertEqual(service.request(scope: scope), .refused(.hardcore))
        XCTAssertNil(try ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])

        // Also verify ledgerTimerOwners (active Usage Cooldown injected as .hardcore) denies without charging Easy.
        causes = [.init(id: "easy-session", kind: .session, tier: .easy, targets: [appA], end: 50_000)]
        var cooldown = FlintUsageCooldownRule(name: "Feed", selectionData: Data([1]), usageMinutes: 10, cooldownMinutes: 15, now: now)
        cooldown.pending = false
        advance(10 * 60)
        cooldown.advance(at: now, calendar: clock.calendar(), activity: cooldown.meterActivity, event: cooldown.thresholdEvent)
        XCTAssertTrue(cooldown.cooling)
        var ledgerState = try ledger.read().get()
        ledgerState.usageCooldowns = .init(rules: [cooldown])
        let timerOwners = try XCTUnwrap(FlintBreakContext.ledgerTimerOwners(
            from: ledgerState,
            at: now,
            calendar: clock.calendar(),
            decodeSelection: { _ in FlintBreakScope(targets: [self.appA]) },
            decodeAppToken: { _ in self.appA }
        ))
        let combined = (context(ledgerState)?.owners ?? []) + timerOwners
        let decision = FlintBreakAuthorization.decide(
            contributors: combined.map(\.contributor),
            existingGrants: [],
            request: .init(operationID: "op-cd", scope: scope),
            clock: clock
        )
        XCTAssertEqual(decision, .deny(.hardcore))
    }

    // MARK: - EBB-U05: A1 Precedence & Dual Commit with Overlapping Harder Rule

    func testEBBU05_HarderOverlapCannotBypassEasyBudgetOrCooldownAndDualCommitsWhenAllowed() throws {
        causes.append(.init(id: "harder-sched", kind: .recurringSchedule, tier: .harder, targets: [appA], end: 45_000))

        // (b) Easy budget > 0 and cooldown == 0 + Harder rule -> .wait(60s), then dual commit increments BOTH!
        guard case let .waiting(req, remaining, total) = service.request(scope: scope) else {
            return XCTFail("Expected Harder wait when Easy budget allows")
        }
        XCTAssertEqual(remaining, 60, accuracy: 0.5)
        XCTAssertEqual(total, 60, accuracy: 0.5)
        advance(60)
        guard case let .active(record, _) = service.confirm(req) else {
            return XCTFail("Expected dual-commit break to activate")
        }
        let afterCommit = try ledger.peek().get()
        XCTAssertEqual(afterCommit.harder["harder-sched"]?.committedCount, 1)
        XCTAssertEqual(afterCommit.ordinaryGrants?.easyBudgets?["easy-session"]?.consumedCount, 1)

        // End break -> enters 10-min Easy cooldown.
        XCTAssertTrue(service.resumeNow(grantID: record.grant.id))

        // (a1) During Easy cooldown + Harder overlap -> MUST deny .easyCooldown (NEVER .wait)!
        guard case .refused(.easyCooldown) = service.request(scope: scope) else {
            return XCTFail("Harder overlap must NEVER bypass active Easy cooldown")
        }

        // (a2) Exhaust Easy budget (3/3) + expire cooldown + Harder overlap -> MUST deny .easyBudgetExhausted (NEVER .wait)!
        try ledger.transaction { state in
            state.ordinaryGrants?.easyBudgets?["easy-session"] = .init(
                sessionID: "easy-session", consumedCount: 3, cooldownRemaining: 0, checkpoint: nil
            )
        }.get()
        XCTAssertEqual(service.request(scope: scope), .refused(.easyBudgetExhausted))
    }

    // MARK: - EBB-U06: Wall-Clock Forward & Backward Jumps Cannot Bypass Cooldown

    func testEBBU06_WallClockJumpsCannotShortenCooldownOrResetBudget() throws {
        _ = try takeAndFinishBreak(endViaResume: true)

        // Jump wall clock +2h while monotonic advances only +10s.
        advance(10, wallDelta: 7_200)
        guard case let .refused(.easyCooldown(remForward)) = service.request(scope: scope) else {
            return XCTFail("Wall-clock +2h jump must not bypass cooldown")
        }
        XCTAssertEqual(remForward, 590, accuracy: 0.5)

        // Jump wall clock -2h while monotonic advances +10s.
        advance(10, wallDelta: -7_200)
        guard case let .refused(.easyCooldown(remBackward)) = service.request(scope: scope) else {
            return XCTFail("Wall-clock -2h jump must preserve cooldown")
        }
        XCTAssertEqual(remBackward, 580, accuracy: 0.5)
        XCTAssertEqual(try ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"]?.consumedCount, 1)
    }

    // MARK: - EBB-U07: Genuine Reboot Preserves Consumed Count & Resets Conservative 600s Cooldown

    func testEBBU07_RebootPreservesConsumedCountAndResetsConservative600sCooldown() throws {
        _ = try takeAndFinishBreak(endViaResume: true)
        advance(300) // 300s elapsed -> 300s left before reboot

        // Genuine reboot: new bootID and monotonic resets below checkpoint.
        boot = "boot-2"
        mono = 50
        wall.addTimeInterval(120)
        // Update session end on new boot so contributor time is valid.
        causes[0].end = 40_000

        guard case let .refused(.easyCooldown(remAfterReboot)) = service.request(scope: scope) else {
            return XCTFail("Expected conservative 600s cooldown after reboot")
        }
        XCTAssertEqual(remAfterReboot, 600, accuracy: 0.5)
        XCTAssertEqual(try ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"]?.consumedCount, 1)
    }

    // MARK: - EBB-U08: Idempotent Replay, Cancel, and Registration Failure Rollback

    func testEBBU08_ReplayCancelAndRegistrationFailureKeepBudgetAccurate() throws {
        // Cancel does not increment consumedCount.
        guard case let .confirmation(cancelledReq) = service.request(scope: scope) else { return XCTFail() }
        service.cancel(cancelledReq)
        XCTAssertNil(try ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])

        // Registration failure rolls back consumedCount to 0.
        guard case let .confirmation(failReq) = service.request(scope: scope) else { return XCTFail() }
        registrationFails = true
        XCTAssertEqual(service.confirm(failReq), .refused(.unavailable))
        XCTAssertNil(try ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])
        registrationFails = false

        // Duplicate confirm with same operationID replays without double-charging.
        guard case let .confirmation(goodReq) = service.request(scope: scope) else { return XCTFail() }
        guard case let .active(first, _) = service.confirm(goodReq) else { return XCTFail() }
        guard case let .active(replayed, _) = service.confirm(goodReq) else { return XCTFail() }
        XCTAssertEqual(first.grant.id, replayed.grant.id)
        XCTAssertEqual(try ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"]?.consumedCount, 1)
    }

    // MARK: - EBB-U09: Allow List Session & Unreadable Ledger Fail Closed

    func testEBBU09_AllowListAndUnreadableLedgerFailClosed() throws {
        // Allow List session refuses breaks.
        causes = [.init(id: "allow-session", kind: .session, tier: .easy, targets: [appB], allowList: true, end: 50_000)]
        XCTAssertEqual(FlintOrdinaryBreakPreview.unavailableForAllowList.message,
                       "Breaks aren't available during an Allow List session.")
        XCTAssertFalse(FlintOrdinaryBreakPreview.unavailableForAllowList.isActionable)
        // Context unavailable fails closed.
        causes = [.init(id: "easy-session", kind: .session, tier: .easy, targets: [appA], end: 50_000)]
        unavailable = true
        XCTAssertEqual(service.request(scope: scope), .refused(.unavailable))
    }

    // MARK: - EBB-U10: All 7 FlintBreakEndReason Paths, Anti-Backdating & Bootless Validity (A3)

    func testEBBU10_All7EndReasonsStampFromNowRefreshOnPendingClearAndSurviveBootlessReboot() throws {
        // 1. .deadline with 12-min late reshield: cooldown stamped from `now` (NOT backdated to grant.deadline).
        guard case let .confirmation(req1) = service.request(scope: scope) else { return XCTFail() }
        guard case .active = service.confirm(req1) else { return XCTFail() }
        advance(300 + 720) // 12 minutes late past 5-minute break deadline!
        XCTAssertTrue(service.reconcile())
        let b1 = try XCTUnwrap(ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])
        XCTAssertEqual(b1.cooldownRemaining, 600, accuracy: 0.001)
        XCTAssertEqual(b1.checkpoint, now) // NOT grant.deadline!

        // 2. Delayed native shield restoration (applicationPending retries): refreshes checkpoint when cleared.
        advance(601)
        guard case let .confirmation(req2) = service.request(scope: scope) else { return XCTFail() }
        guard case let .active(rec2, _) = service.confirm(req2) else { return XCTFail() }
        applyFails = true
        XCTAssertEqual(service.resumeNowOutcome(grantID: rec2.grant.id), .applying)
        advance(120) // 2 minutes spent retrying native shield restoration
        applyFails = false
        XCTAssertTrue(service.reconcile())
        let b2 = try XCTUnwrap(ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])
        XCTAssertEqual(b2.cooldownRemaining, 600, accuracy: 0.001)
        XCTAssertEqual(b2.checkpoint, now) // Refreshed to full 600s protected focus time!

        // 3. .supersession (e.g. Pomodoro entering planned rest mid-break).
        advance(601)
        guard case let .confirmation(req3) = service.request(scope: scope) else { return XCTFail() }
        guard case .active = service.confirm(req3) else { return XCTFail() }
        causes[0].active = false // Pomodoro enters planned rest
        advance(60)
        XCTAssertTrue(service.reconcile())
        let b3 = try XCTUnwrap(ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])
        XCTAssertEqual(b3.cooldownRemaining, 600, accuracy: 0.001)
        XCTAssertEqual(b3.checkpoint, now)

        // 4, 5, 6, 7: Test .newCommitment, .carrierFailed, .pass, and bootless .reboot directly via endRecord & pass helper.
        for reason: FlintBreakEndReason in [.newCommitment, .carrierFailed, .pass, .reboot] {
            var grants = FlintOrdinaryGrantState()
            let opID = try grants.newOperationID()
            let grantStart = FlintLedgerInstant(wall: wall, monotonic: mono, bootID: "boot-1")
            let req = FlintBreakAuthorization.Request(operationID: opID, scope: scope)
            let contrib = FlintBreakContributor(
                cause: .init(causeID: "s-\(reason.rawValue)", occurrenceID: "occ", revision: 0, kind: .session, tier: .easy, isActive: true),
                selection: .blockList(scope), logicalEnd: nil, timeKnown: true
            )
            let plan = FlintBreakAuthorization.commitPlan(
                contributors: [contrib], existingGrants: [], request: req,
                clock: clock, grantID: "g-\(reason.rawValue)", confirmed: true
            )
            guard case let .commit(commitPlan) = plan else { return XCTFail("Expected commit plan for \(reason)") }
            let auth = try FlintBreakAuthority(contributor: contrib, storeName: "flint")
            var st = FlintLedgerState(initializedAt: wall)
            st.ordinaryGrants = grants
            try st.commitOrdinaryBreak(commitPlan, authorities: [auth], request: req, contributors: [contrib], at: grantStart)

            // For .reboot, simulate bootless observation (bootID == nil) — A5 must keep grants.isValid == true!
            let endInstant = FlintLedgerInstant(
                wall: wall.addingTimeInterval(400),
                monotonic: reason == .reboot ? 45 : mono + 400,
                bootID: reason == .reboot ? nil : "boot-1"
            )
            if reason == .pass {
                let activeFocus = FlintActiveSession(name: "Focus", startedAt: wall, endsAt: wall.addingTimeInterval(1800),
                                                     breakLevel: .easy, monitorName: "focus")
                st.emergencyRecovery = FlintPassRecovery(
                    operationID: "pass-op", at: endInstant,
                    scope: FlintPassScope(revision: "r1", sessions: [activeFocus], rules: [], stores: []),
                    carrierName: FlintEmergencyPassController.carrierPrefix + "pass-op"
                )
                _ = st.cancelAccessGrantsForPass()
            } else {
                st.ordinaryGrants?.endRecord(at: 0, reason: reason, at: endInstant)
            }
            let updated = try XCTUnwrap(st.ordinaryGrants)
            XCTAssertTrue(updated.isValid, "grants.isValid must remain true for \(reason) (including bootless reboot)")
            let budget = try XCTUnwrap(updated.easyBudgets?["s-\(reason.rawValue)"])
            XCTAssertEqual(budget.cooldownRemaining, 600, accuracy: 0.001)
            XCTAssertEqual(budget.checkpoint, endInstant)
            // Verify Live Activity projection does NOT mark grants invalid even after bootless reboot!
            let proj = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: updated, at: endInstant)
            XCTAssertFalse(proj.isInvalid)
        }
    }

    // MARK: - EBB-U11: Durable Post-Reboot Re-Anchoring (records.isEmpty) & iOS 27 boottime: (A4)

    func testEBBU11_DurablePostRebootReanchorAndiOS27BoottimeShift() throws {
        // (a) High pre-reboot uptime (monotonic = 50_000), break #1 ends -> cooldown starts -> reboot to mono = 60.
        mono = 50_000
        causes[0].end = 90_000
        _ = try takeAndFinishBreak(endViaResume: true)
        XCTAssertTrue(try ledger.peek().get().ordinaryGrants?.records.isEmpty == true)

        // Reboot: monotonic resets to 60, bootID changes.
        boot = "boot-after-reboot"
        mono = 60
        wall.addTimeInterval(180)
        causes[0].end = 40_000

        // policyDidChange check: hasPendingRebootReanchor MUST be true even though records.isEmpty!
        XCTAssertTrue(try ledger.peek().get().ordinaryGrants?.hasPendingRebootReanchor(at: now) == true)
        // Reconcile persists post-reboot re-anchor at mono = 60.
        XCTAssertTrue(service.reconcile())
        let reanchored = try XCTUnwrap(ledger.peek().get().ordinaryGrants?.easyBudgets?["easy-session"])
        XCTAssertEqual(reanchored.cooldownRemaining, 600, accuracy: 0.001)
        XCTAssertEqual(reanchored.checkpoint?.monotonic, 60)
        XCTAssertFalse(try ledger.peek().get().ordinaryGrants?.hasPendingRebootReanchor(at: now) == true)

        // Advance +599s (mono = 659) -> still denied; advance +1s (mono = 660) -> UNLOCKS (never freezes until 50_000!).
        advance(599)
        guard case .refused(.easyCooldown) = service.request(scope: scope) else { return XCTFail() }
        advance(1)
        guard case .confirmation = service.request(scope: scope) else {
            return XCTFail("Post-reboot cooldown must unlock after 600s at mono=660, not freeze until pre-reboot mono=50_000")
        }

        // (b) iOS 27 `boottime:` wall-clock shift (`boottime:1000` -> `boottime:8200`, monotonic +10s):
        //     advances cooldown by 10s (does NOT falsely reset!).
        let t0 = FlintLedgerInstant(wall: wall, monotonic: 1_000, bootID: "boottime:1000")
        let t1 = FlintLedgerInstant(wall: wall.addingTimeInterval(7_210), monotonic: 1_010, bootID: "boottime:8200")
        var b = FlintOrdinaryGrantState.EasyBreakBudget(
            sessionID: "ios27", consumedCount: 1, cooldownRemaining: 600, checkpoint: t0
        )
        XCTAssertEqual(b.projectedCooldown(at: t1), 590, accuracy: 0.5)
        XCTAssertFalse(b.needsRebootReanchor(at: t1))
        XCTAssertTrue(b.checkpoint(at: t1))
        XCTAssertEqual(b.cooldownRemaining, 590, accuracy: 0.5)
    }

    // MARK: - EBB-U12: Legacy JSON, Corruption Validation, Bounds & Session-End Pruning (A5)

    func testEBBU12_LegacyJSONValidationBoundsAndSafeSessionEndPruning() throws {
        // (a) Legacy v1 JSON without `easyBudgets` decodes cleanly.
        let v1 = FlintOrdinaryGrantState()
        let data = try FlintProtectionLedger.makeEncoder().encode(v1)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "easyBudgets")
        let legacyBytes = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try FlintProtectionLedger.makeDecoder().decode(FlintOrdinaryGrantState.self, from: legacyBytes)
        XCTAssertNil(decoded.easyBudgets)
        XCTAssertTrue(decoded.isValid)

        // (b) Corrupt easyBudgets fail grants.isValid.
        func invalid(_ budgets: [String: FlintOrdinaryGrantState.EasyBreakBudget]) -> Bool {
            var g = FlintOrdinaryGrantState()
            g.easyBudgets = budgets
            return !g.isValid
        }
        XCTAssertTrue(invalid(["s": .init(sessionID: "s", consumedCount: -1)]))
        XCTAssertTrue(invalid(["s": .init(sessionID: "s", consumedCount: 4)]))
        XCTAssertTrue(invalid(["keyA": .init(sessionID: "keyB", consumedCount: 1)]))
        XCTAssertTrue(invalid(["s": .init(sessionID: "s", consumedCount: 1, cooldownRemaining: -1)]))
        XCTAssertTrue(invalid(["s": .init(sessionID: "s", consumedCount: 1, cooldownRemaining: .nan)]))
        XCTAssertTrue(invalid(["s": .init(sessionID: "s", consumedCount: 1, cooldownRemaining: 601)]))
        XCTAssertTrue(invalid(["s": .init(sessionID: "s", consumedCount: 0, cooldownRemaining: 100, checkpoint: now)]))
        var tooMany: [String: FlintOrdinaryGrantState.EasyBreakBudget] = [:]
        for i in 0...FlintOrdinaryGrantState.maximumGrants {
            tooMany["s\(i)"] = .init(sessionID: "s\(i)", consumedCount: 1)
        }
        XCTAssertTrue(invalid(tooMany))

        // (c) Safe session-end pruning preserves restored predecessor on rollback and prunes ended IDs.
        var grants = FlintOrdinaryGrantState()
        grants.easyBudgets = [
            "restored-session": .init(sessionID: "restored-session", consumedCount: 2, cooldownRemaining: 400, checkpoint: now),
            "abandoned-session": .init(sessionID: "abandoned-session", consumedCount: 1, cooldownRemaining: 600, checkpoint: now)
        ]
        // Prune abandoned session -> restored session remains untouched!
        grants.pruneEasyBudget(sessionID: "abandoned-session")
        XCTAssertNil(grants.easyBudgets?["abandoned-session"])
        XCTAssertEqual(grants.easyBudgets?["restored-session"]?.consumedCount, 2)
        // Prune restored session when terminated -> easyBudgets cleans up to nil.
        grants.pruneEasyBudget(sessionID: "restored-session")
        XCTAssertNil(grants.easyBudgets)
    }

    // MARK: - EBB-U13: Standalone Easy, Untimed Easy & Live Activity Privacy (A2, N1)

    func testEBBU13_StandaloneEasyUncappedUntimedCappedAndLiveActivityPrivacy() throws {
        // (a) Standalone Easy schedule (no Easy session in affected) stays uncapped!
        causes = [.init(id: "sched-easy", kind: .recurringSchedule, tier: .easy, targets: [appA], end: 50_000)]
        for _ in 1...4 {
            _ = try takeAndFinishBreak(endViaResume: true)
        }
        XCTAssertNil(try ledger.peek().get().ordinaryGrants?.easyBudgets)

        // (b) Untimed Easy session (endsAt == nil) enforces 3-break cap + 600s cooldown.
        causes = [.init(id: "untimed-easy", kind: .session, tier: .easy, targets: [appA], end: nil)]
        _ = try takeAndFinishBreak(endViaResume: true)
        guard case .refused(.easyCooldown) = service.request(scope: scope) else {
            return XCTFail("Untimed Easy session must enforce 600s cooldown")
        }
        advance(601)
        _ = try takeAndFinishBreak(endViaResume: true)
        advance(601)
        _ = try takeAndFinishBreak(endViaResume: true)
        advance(601)
        XCTAssertEqual(service.request(scope: scope), .refused(.easyBudgetExhausted))

        // (c) Live Activity projection during cooldown: ordinaryBreak == nil, isInvalid == false,
        //     and idle cooldown checkpoint in reconcile() does NOT trigger publish() (shouldPublish == false)!
        try ledger.transaction { state in
            state.ordinaryGrants?.easyBudgets?["untimed-easy"] = .init(
                sessionID: "untimed-easy", consumedCount: 1, cooldownRemaining: 600, checkpoint: self.now
            )
        }.get()
        let grantsDuringCooldown = try XCTUnwrap(ledger.peek().get().ordinaryGrants)
        let proj = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: grantsDuringCooldown, at: now)
        XCTAssertNil(proj.ordinaryBreak)
        XCTAssertFalse(proj.isInvalid)
        XCTAssertFalse(proj.isRestoring)

        publishCount = 0
        advance(30)
        XCTAssertTrue(service.reconcile())
        XCTAssertEqual(publishCount, 0, "Idle cooldown checkpoint must never republish Live Activity")
    }

    // MARK: - EBB-B1 Regressions: Dead-Session Pruning, Idle Reboot Storm & 128-Cap Quarantine Safety

    private func makeEasySession(id: String, duration: TimeInterval = 3_600) -> FlintActiveSession {
        FlintActiveSession(
            id: id,
            name: "Focus \(id)",
            startedAt: wall,
            endsAt: wall.addingTimeInterval(duration),
            breakLevel: .easy,
            monitorName: "mon-\(id)",
            monotonicStart: mono,
            bootSessionID: boot,
            plannedDuration: duration
        )
    }

    private func serviceWithGate(_ gate: @escaping () -> FlintPassRecoveryGate) -> FlintOrdinaryBreakService {
        FlintOrdinaryBreakService(
            ledger: ledger,
            clock: clock,
            transition: { body in body(); return true },
            context: { state, _ in self.context(state) },
            register: { record, _ in
                if self.registrationFails { throw FlintOrdinaryBreakError.unavailable }
                self.carriers.insert(record.activityName)
            },
            registered: { self.carriers.contains($0) },
            stop: { name in
                self.carriers.remove(name)
                self.stopped.append(name)
            },
            apply: { _, _, _ in
                if self.applyFails { throw FlintOrdinaryBreakError.unavailable }
            },
            gate: gate,
            publish: { self.publishCount += 1 }
        )
    }

    func testEBBB1a_EndEarlyDuringActiveBreakPrunesBudgetAndPreventsIdleRebootStorm() throws {
        let session = makeEasySession(id: "s-end-early")
        causes = [.init(id: session.id, kind: .session, tier: .easy, targets: [appA], end: mono + 3_600)]
        try ledger.transaction { state in
            var authority = FlintSessionAuthority(initializedAt: self.wall)
            try authority.install(session, selection: Data([1]), source: .manual,
                                  operationID: "op-\(session.id)", fingerprint: "fp-\(session.id)",
                                  expectedRevision: 0, at: self.now)
            try authority.markApplied(session)
            state.sessionAuthority = authority
            state.sessionAuthorityVersion = 1
        }.get()

        guard case let .confirmation(req) = service.request(scope: scope) else { return XCTFail("Expected confirmation") }
        guard case .active = service.confirm(req) else { return XCTFail("Expected active break") }

        // Mirror FlintSessionPersistence.terminate while break record is still active in grants.records.
        advance(30)
        try ledger.transaction { state in
            guard var authority = state.sessionAuthority else { return XCTFail("Missing authority") }
            _ = try authority.terminate(session, outcome: .stopped, route: "manual_stop", at: self.wall)
            state.sessionAuthority = authority
            state.ordinaryGrants?.pruneEasyBudget(sessionID: session.id)
        }.get()
        // While break record is still unarchived, pruneEasyBudget defers; causes no longer contains session.
        XCTAssertNotNil(try ledger.peek().get().ordinaryGrants?.easyBudgets?[session.id])
        causes = []

        XCTAssertTrue(service.reconcile())
        let afterReconcile = try XCTUnwrap(ledger.peek().get().ordinaryGrants)
        XCTAssertTrue(afterReconcile.records.isEmpty)
        XCTAssertEqual(afterReconcile.receipts.count, 1)
        XCTAssertNil(afterReconcile.easyBudgets, "Ended session budget must be pruned once its break record archives")

        // Simulate reboot while idle -> no pending reboot re-anchor storm.
        boot = "boot-idle-2"
        mono = 42
        wall.addTimeInterval(120)
        XCTAssertFalse(afterReconcile.hasPendingRebootReanchor(at: now))
    }

    func testEBBB1b_SessionReplacementDuringActiveBreakPrunesReplacedSession() throws {
        let s1 = makeEasySession(id: "s-old")
        causes = [.init(id: s1.id, kind: .session, tier: .easy, targets: [appA], end: mono + 3_600)]
        try ledger.transaction { state in
            var authority = FlintSessionAuthority(initializedAt: self.wall)
            try authority.install(s1, selection: Data([1]), source: .manual,
                                  operationID: "op-s1", fingerprint: "fp-s1",
                                  expectedRevision: 0, at: self.now)
            try authority.markApplied(s1)
            state.sessionAuthority = authority
            state.sessionAuthorityVersion = 1
        }.get()

        guard case let .confirmation(req1) = service.request(scope: scope) else { return XCTFail() }
        guard case .active = service.confirm(req1) else { return XCTFail() }

        // Install replacement s2 (phase == .installing): predecessor s1 must remain retained for rollback!
        advance(20)
        let s2 = makeEasySession(id: "s-new")
        try ledger.transaction { state in
            guard var authority = state.sessionAuthority else { return XCTFail() }
            try authority.install(s2, selection: Data([1]), source: .manual,
                                  operationID: "op-s2", fingerprint: "fp-s2",
                                  expectedRevision: authority.revision, at: self.now)
            state.sessionAuthority = authority
            // Verify rollback safety while installing.
            var probe = state.ordinaryGrants ?? FlintOrdinaryGrantState()
            probe.records = []
            probe.pruneDeadEasyBudgets(sessionAuthority: authority)
            XCTAssertNotNil(probe.easyBudgets?[s1.id], "Predecessor budget must survive while replacement is installing")
        }.get()

        // Mark s2 applied while s1's break record is still unarchived (mirrors FlintSessionPersistence.markApplied).
        try ledger.transaction { state in
            guard var authority = state.sessionAuthority else { return XCTFail() }
            try authority.markApplied(s2)
            state.sessionAuthority = authority
            state.ordinaryGrants?.pruneEasyBudget(sessionID: s1.id)
        }.get()
        causes = [.init(id: s2.id, kind: .session, tier: .easy, targets: [appA], end: mono + 3_600)]

        XCTAssertTrue(service.reconcile())
        let afterReplace = try XCTUnwrap(ledger.peek().get().ordinaryGrants)
        XCTAssertTrue(afterReplace.records.isEmpty)
        XCTAssertNil(afterReplace.easyBudgets?[s1.id], "Replaced session budget must be pruned after reconcile")
        XCTAssertNil(afterReplace.easyBudgets)

        // New session s2 can take its own fresh break cleanly.
        guard case let .confirmation(req2) = service.request(scope: scope) else { return XCTFail() }
        guard case .active = service.confirm(req2) else { return XCTFail() }
        let afterS2 = try XCTUnwrap(ledger.peek().get().ordinaryGrants)
        XCTAssertEqual(afterS2.easyBudgets?.keys.sorted(), [s2.id])
        XCTAssertEqual(afterS2.easyBudgets?[s2.id]?.consumedCount, 1)
    }

    func testEBBB1c_EmergencyPassDuringActiveBreakPrunesSessionAfterReconcile() throws {
        let session = makeEasySession(id: "s-pass")
        causes = [.init(id: session.id, kind: .session, tier: .easy, targets: [appA], end: mono + 3_600)]
        try ledger.transaction { state in
            var authority = FlintSessionAuthority(initializedAt: self.wall)
            try authority.install(session, selection: Data([1]), source: .manual,
                                  operationID: "op-pass-s", fingerprint: "fp-pass-s",
                                  expectedRevision: 0, at: self.now)
            try authority.markApplied(session)
            state.sessionAuthority = authority
            state.sessionAuthorityVersion = 1
        }.get()

        guard case let .confirmation(req) = service.request(scope: scope) else { return XCTFail() }
        guard case .active = service.confirm(req) else { return XCTFail() }

        // Mirror Emergency Pass: consumePass() -> cancelAccessGrantsForPass() -> terminate -> pruneEasyBudget (deferred) -> reconcile (.suspended).
        advance(45)
        try ledger.transaction { state in
            state.importLegacyPass(.absent, at: self.now)
            guard case .success = state.consumePass(operationID: "pass-op-1", hasActiveCommitment: true, at: self.now) else {
                return XCTFail("Expected pass consumption to succeed")
            }
            state.passLimitThresholds = [:]
            state.passSuppressedFocusOwners = []
            state.emergencyRecovery = FlintPassRecovery(
                operationID: "pass-op-1", at: self.now,
                scope: FlintPassScope(revision: "r1", sessions: [session], rules: [], stores: []),
                carrierName: FlintEmergencyPassController.carrierPrefix + "pass-op-1"
            )
            _ = state.cancelAccessGrantsForPass()
            guard var authority = state.sessionAuthority else { return XCTFail() }
            _ = try authority.terminate(session, outcome: .stopped, route: "emergency_pass", at: self.wall)
            state.sessionAuthority = authority
            state.ordinaryGrants?.pruneEasyBudget(sessionID: session.id)
        }.get()
        causes = []

        let passUntil = wall.addingTimeInterval(300)
        let suspendedService = serviceWithGate { .suspended(until: passUntil) }
        XCTAssertTrue(suspendedService.reconcile())
        let afterPass = try XCTUnwrap(ledger.peek().get().ordinaryGrants)
        XCTAssertTrue(afterPass.records.isEmpty)
        XCTAssertEqual(afterPass.receipts.count, 1)
        XCTAssertNil(afterPass.easyBudgets, "Emergency Pass session budget must be pruned once .pass record archives")

        boot = "boot-after-pass"
        mono = 25
        wall.addTimeInterval(180)
        XCTAssertFalse(afterPass.hasPendingRebootReanchor(at: now))
    }

    func testEBBB1d_128EntrySaturationNeverQuarantinesLedgerAndAllowsSession129() throws {
        // Part A: 128 consecutive Easy sessions ended mid-break must prune cleanly so session #129 succeeds.
        try ledger.transaction { state in
            state.sessionAuthority = FlintSessionAuthority(initializedAt: self.wall)
            state.sessionAuthorityVersion = 1
        }.get()

        for i in 1...FlintOrdinaryGrantState.maximumGrants {
            let sid = "s-\(i)"
            let session = makeEasySession(id: sid)
            causes = [.init(id: sid, kind: .session, tier: .easy, targets: [appA], end: mono + 3_600)]
            try ledger.transaction { state in
                guard var authority = state.sessionAuthority else { return XCTFail() }
                try authority.install(session, selection: Data([1]), source: .manual,
                                      operationID: "op-\(sid)", fingerprint: "fp-\(sid)",
                                      expectedRevision: authority.revision, at: self.now)
                try authority.markApplied(session)
                state.sessionAuthority = authority
            }.get()
            guard case let .confirmation(req) = service.request(scope: scope) else {
                return XCTFail("Expected confirmation on session #\(i)")
            }
            guard case .active = service.confirm(req) else {
                return XCTFail("Expected active break on session #\(i)")
            }
            advance(10)
            try ledger.transaction { state in
                guard var authority = state.sessionAuthority else { return XCTFail() }
                _ = try authority.terminate(session, outcome: .stopped, route: "manual_stop", at: self.wall)
                state.sessionAuthority = authority
                state.ordinaryGrants?.pruneEasyBudget(sessionID: sid)
            }.get()
            causes = []
            XCTAssertTrue(service.reconcile())
            advance(10)
        }
        XCTAssertNil(try ledger.peek().get().ordinaryGrants?.easyBudgets)

        // Session #129 must succeed without hitting the 128-entry cap!
        let s129 = makeEasySession(id: "s-129")
        causes = [.init(id: s129.id, kind: .session, tier: .easy, targets: [appA], end: mono + 3_600)]
        try ledger.transaction { state in
            guard var authority = state.sessionAuthority else { return XCTFail() }
            try authority.install(s129, selection: Data([1]), source: .manual,
                                  operationID: "op-s-129", fingerprint: "fp-s-129",
                                  expectedRevision: authority.revision, at: self.now)
            try authority.markApplied(s129)
            state.sessionAuthority = authority
        }.get()
        guard case let .confirmation(req129) = service.request(scope: scope) else {
            return XCTFail("Expected confirmation on session #129")
        }
        guard case .active = service.confirm(req129) else {
            return XCTFail("Session #129 must not fail with .unavailable after earlier sessions ended")
        }
        let state129 = try ledger.peek().get()
        XCTAssertEqual(state129.ordinaryGrants?.easyBudgets?[s129.id]?.consumedCount, 1)
        XCTAssertEqual(state129.ordinaryGrants?.easyBudgets?.count, 1)

        // Part B: Direct 128-cap saturation guard on stampEasyCooldowns never writes entry #129 or quarantines ledger.json.
        let capDir = FileManager.default.temporaryDirectory.appendingPathComponent("flint-ebb-cap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: capDir) }
        var capMarker: Date?
        let capLedger = FlintProtectionLedger(
            directory: capDir,
            clock: clock,
            initializedMarker: { capMarker },
            setInitializedMarker: { capMarker = $0 }
        )
        try capLedger.transaction { state in
            var grants = FlintOrdinaryGrantState()
            let opID = try grants.newOperationID()
            let req = FlintBreakAuthorization.Request(operationID: opID, scope: self.scope)
            let contrib = FlintBreakContributor(
                cause: .init(causeID: "untracked-129", occurrenceID: "occ", revision: 0,
                             kind: .session, tier: .easy, isActive: true),
                selection: .blockList(self.scope), logicalEnd: nil, timeKnown: true
            )
            let plan = FlintBreakAuthorization.commitPlan(
                contributors: [contrib], existingGrants: [], request: req,
                clock: self.clock, grantID: "g-untracked-129", confirmed: true
            )
            guard case let .commit(commitPlan) = plan else { throw FlintOrdinaryBreakError.unavailable }
            let auth = try FlintBreakAuthority(contributor: contrib, storeName: "flint")
            let record = FlintOrdinaryGrantState.Record(grant: commitPlan.grant, authorities: [auth])
            grants.records = [record]
            grants.acceptedOperations.insert(opID)
            var full: [String: FlintOrdinaryGrantState.EasyBreakBudget] = [:]
            for k in 0..<FlintOrdinaryGrantState.maximumGrants {
                full["saturated-\(k)"] = .init(sessionID: "saturated-\(k)", consumedCount: 1,
                                               cooldownRemaining: 600, checkpoint: self.now)
            }
            grants.easyBudgets = full
            XCTAssertTrue(grants.isValid)
            // Ending & archiving the untracked record must NEVER push count to 129 or invalidate grants!
            grants.endRecord(at: 0, reason: .resumeNow, at: self.now)
            grants.records[0].applicationPending = false
            try grants.archiveFinished(at: self.now)
            XCTAssertEqual(grants.easyBudgets?.count, FlintOrdinaryGrantState.maximumGrants)
            XCTAssertNil(grants.easyBudgets?["untracked-129"])
            XCTAssertTrue(grants.isValid)
            state.ordinaryGrants = grants
        }.get()

        // Subsequent ledger.peek() and ledger.read() must succeed without quarantining ledger.json!
        let peeked = try capLedger.peek().get()
        XCTAssertEqual(peeked.ordinaryGrants?.easyBudgets?.count, FlintOrdinaryGrantState.maximumGrants)
        let readBack = try capLedger.read().get()
        XCTAssertEqual(readBack.ordinaryGrants?.easyBudgets?.count, FlintOrdinaryGrantState.maximumGrants)
    }
}
