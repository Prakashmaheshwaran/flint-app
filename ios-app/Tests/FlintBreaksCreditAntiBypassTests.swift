import XCTest
import Darwin
@testable import FlintCore

/// Regression tests for Batch 4 anti-bypass fixes (Ordinary Breaks, Open Credit, Emergency Pass):
///  - P1-A: iOS 27 `boottime:` handling in `FlintLedgerInstant` and Pass / Breaks / OpenCredits callers
///  - P1-B: Ordinary Break fail-closed handling when `FlintPassRecoveryGate` is `.unavailable`
///  - P1-C: Ordinary Break context includes Hardcore ledger timers (`instagram`, `usageCooldowns`, `delayedBlock`)
///  - P2-A: Open Credit contributor stores include `delayedBlock` (`finished && needsRepair`),
///          disabled/retired `usageCooldowns` (`pending || needsRepair`), and `FlintRetainedProtection`
///  - P2-B: Open Credit `applyCommitted` avoids `flint-sleep-pair.lock` `LOCK_NB` contention / redundant reads
final class FlintBreaksCreditAntiBypassTests: XCTestCase {
    private typealias Target = FlintBreakScope.Target
    private let appA = Target(kind: .application, token: Data(#""app-A""#.utf8))
    private let appB = Target(kind: .application, token: Data(#""app-B""#.utf8))
    private let catC = Target(kind: .category, token: Data(#""cat-C""#.utf8))
    private let openPayload = Data(#"["open-app-A"]"#.utf8)
    private var openKey: String {
        FlintOpenCreditRestoration(kind: .application, encodedToken: openPayload, storeNames: []).targetKey
    }

    private var directory: URL!
    private var marker: Date?
    private var wall = Date(timeIntervalSince1970: 1_800_000_000)
    private var mono: TimeInterval = 10_000
    private var boot: String? = "boottime:1799990000"

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-batch4-\(UUID().uuidString)", isDirectory: true)
        marker = nil
        wall = Date(timeIntervalSince1970: 1_800_000_000)
        mono = 10_000
        boot = "boottime:1799990000"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    private var clock: FlintClock {
        FlintClock(
            now: { self.wall },
            monotonic: { self.mono },
            bootSessionID: { self.boot },
            calendar: { self.utcCalendar }
        )
    }

    private var now: FlintLedgerInstant { FlintLedgerInstant(clock: clock) }

    private func makeLedger() -> FlintProtectionLedger {
        FlintProtectionLedger(
            directory: directory,
            clock: clock,
            lockTimeout: 5,
            initializedMarker: { self.marker },
            setInitializedMarker: { self.marker = $0 },
            migrate: { state, at in
                state.importLegacyPass(.absent, at: at)
                state.importLegacyOpenCredits(.absent, targetKeys: [self.openKey], established: false, at: at, calendar: self.utcCalendar)
            }
        )
    }

    private func makeOpenGrant(at instant: FlintLedgerInstant) -> FlintOpenCreditGrant {
        let restoration = FlintOpenCreditRestoration(
            kind: .application,
            encodedToken: openPayload,
            storeNames: ["flintO.open-1"]
        )
        return FlintOpenCreditGrant(
            targetKey: openKey,
            operationID: "op-\(UUID().uuidString)",
            grantedAt: instant,
            deadline: instant.wall.addingTimeInterval(300),
            duration: 300,
            coveredCauses: ["open-1"],
            coveredFingerprints: ["open-1": "fp-1"],
            coveredScopes: ["open-1": "scope-1"],
            coveredCaps: ["open-1": 3],
            coveredActivities: ["open-1": "flint.openLimit.open-1.r1"],
            restoration: restoration
        )
    }

    private func makeBreakGrant(at instant: FlintLedgerInstant) -> FlintBreakGrant {
        let cause = FlintCauseState(causeID: "session-1", kind: .session, tier: .easy, isActive: true)
        return FlintBreakGrant(
            id: "grant-1",
            operationID: "op-1",
            scope: FlintBreakScope(targets: [appA]),
            causes: [FlintBreakGrant.Cause(cause)],
            acceptedAt: instant,
            deadline: FlintLedgerInstant(
                wall: instant.wall.addingTimeInterval(300),
                monotonic: instant.monotonic + 300,
                bootID: instant.bootID
            )
        )
    }

    private func encodeScope(_ targets: Set<Target>) throws -> Data {
        try FlintProtectionLedger.makeEncoder().encode(FlintBreakScope(targets: targets))
    }

    private func decodeScope(_ data: Data) -> FlintBreakScope? {
        try? FlintProtectionLedger.makeDecoder().decode(FlintBreakScope.self, from: data)
    }

    // MARK: - P1-A: iOS 27 `boottime:` handling

    func testP1A_ForgedSameBootTimeWithWallRollbackCannotExtendPassCreditOrBreak() throws {
        let start = now
        var state = try makeLedger().read().get()
        _ = try state.consumePass(operationID: "pass-1", hasActiveCommitment: true, at: start).get()
        let creditGrant = makeOpenGrant(at: start)
        let breakGrant = makeBreakGrant(at: start)

        // Forged/replayed identical `boottime:` while wall clock moved backward by 30 minutes
        // and monotonic advanced 60s. Must fail closed (never extend any release interval).
        let rolledBack = FlintLedgerInstant(
            wall: start.wall.addingTimeInterval(-1_800),
            monotonic: start.monotonic + 60,
            bootID: start.bootID
        )
        XCTAssertNil(start.elapsedForRelease(until: rolledBack),
                     "boottime: is wall-derived and must fail closed on wall rollback")
        XCTAssertEqual(state.pass.status(at: rolledBack, hasActiveCommitment: true).recoveryRemaining, 0,
                       "Emergency Pass 60m recovery must end on wall rollback under boottime:")
        XCTAssertEqual(creditGrant.remaining(at: rolledBack), 0,
                       "Open Credit 5m grant must end on wall rollback under boottime:")
        XCTAssertEqual(breakGrant.remaining(at: rolledBack), 0,
                       "Ordinary Break 5m grant must end on wall rollback under boottime:")
    }

    func testP1A_ForgedSameBootTimeWithForwardWallJumpCannotExtendRelease() throws {
        let start = now
        var state = try makeLedger().read().get()
        _ = try state.consumePass(operationID: "pass-fwd", hasActiveCommitment: true, at: start).get()
        let creditGrant = makeOpenGrant(at: start)
        let breakGrant = makeBreakGrant(at: start)

        // Post-reboot/forged matching `boottime:` where wall jumped 2 hours ahead while mono only +60s.
        let jumped = FlintLedgerInstant(
            wall: start.wall.addingTimeInterval(7_200),
            monotonic: start.monotonic + 60,
            bootID: start.bootID
        )
        XCTAssertEqual(start.elapsedForRelease(until: jumped), 7_200,
                       "boottime: release must use at least wallDelta so releases never extend")
        XCTAssertEqual(state.pass.status(at: jumped, hasActiveCommitment: true).recoveryRemaining, 0)
        XCTAssertEqual(creditGrant.remaining(at: jumped), 0)
        XCTAssertEqual(breakGrant.remaining(at: jumped), 0)
    }

    func testP1A_PostRebootShiftedBootTimeWithHigherUptimeEndsAllReleases() throws {
        let start = now
        var state = try makeLedger().read().get()
        _ = try state.consumePass(operationID: "pass-reboot", hasActiveCommitment: true, at: start).get()
        let creditGrant = makeOpenGrant(at: start)
        let breakGrant = makeBreakGrant(at: start)

        // Reboot occurred: new uptime grew past old mono (+10s), boottime shifted +300s (even
        // if wall delta is small or forged). All finite release intervals must end immediately.
        let postReboot = FlintLedgerInstant(
            wall: start.wall.addingTimeInterval(310),
            monotonic: start.monotonic + 10,
            bootID: "boottime:1799990300"
        )
        XCTAssertNil(start.elapsedForRelease(until: postReboot))
        XCTAssertEqual(state.pass.status(at: postReboot, hasActiveCommitment: true).recoveryRemaining, 0)
        XCTAssertEqual(creditGrant.remaining(at: postReboot), 0)
        XCTAssertEqual(breakGrant.remaining(at: postReboot), 0)
    }

    func testP1A_NTPJitterOneSecondPreservesPassCooldownRecoveryCreditsAndHarderWait() throws {
        let start = now
        var state = try makeLedger().read().get()
        _ = try state.consumePass(operationID: "pass-ntp", hasActiveCommitment: true, at: start).get()
        let creditGrant = makeOpenGrant(at: start)
        let breakGrant = makeBreakGrant(at: start)
        XCTAssertEqual(state.requestHarderWait(cause: "cause-1", kind: "break", scope: ["s"], operationID: "w1", at: start),
                       .waiting(remaining: 60))

        // +60s monotonic, +61s wall, +1s NTP shift in boottime:
        let ntpPlus1 = FlintLedgerInstant(
            wall: start.wall.addingTimeInterval(61),
            monotonic: start.monotonic + 60,
            bootID: "boottime:1799990001"
        )
        XCTAssertEqual(start.elapsed(until: ntpPlus1), 60, "NTP +1s jitter must not break cooldown elapsed")
        XCTAssertEqual(start.elapsedForRelease(until: ntpPlus1), 61, "NTP +1s jitter must preserve release")

        let passStatus = state.pass.status(at: ntpPlus1, hasActiveCommitment: true)
        XCTAssertEqual(passStatus.recoveryRemaining, FlintProtectionConstants.passRecovery - 61,
                       "NTP +1s jitter must not zero 60m Emergency Pass recovery")
        state.pass.checkpoint(at: ntpPlus1)
        XCTAssertEqual(state.pass.cooldownRemaining, FlintProtectionConstants.passPeriod - 60,
                       "NTP +1s jitter must still advance pass cooldown")
        XCTAssertEqual(state.pass.timeUncertain, false,
                       "NTP +1s jitter within tolerance must not spuriously flag timeUncertain")

        XCTAssertEqual(creditGrant.remaining(at: ntpPlus1), 239,
                       "NTP +1s jitter must not zero 5m Open Credit grant")
        XCTAssertEqual(breakGrant.remaining(at: ntpPlus1), 239,
                       "NTP +1s jitter must not zero 5m Ordinary Break grant")
        XCTAssertNotNil(state.openCredits.observedUsage(for: openKey, at: ntpPlus1),
                        "NTP +1s jitter must not hide observed Open Credit usage")
        XCTAssertEqual(state.harderWaitStatus(cause: "cause-1", at: ntpPlus1), .matured,
                       "NTP +1s jitter must not cancel a Harder wait")

        // Also verify -1s NTP jitter on release and cooldown
        let ntpMinus1 = FlintLedgerInstant(
            wall: start.wall.addingTimeInterval(59),
            monotonic: start.monotonic + 60,
            bootID: "boottime:1799989999"
        )
        XCTAssertEqual(start.elapsed(until: ntpMinus1), 60)
        XCTAssertEqual(start.elapsedForRelease(until: ntpMinus1), 60)
        XCTAssertEqual(creditGrant.remaining(at: ntpMinus1), 240)
        XCTAssertEqual(breakGrant.remaining(at: ntpMinus1), 240)
    }

    func testP1A_SameBootForwardWallJumpDoesNotShortenCooldownWaitOrQuota() throws {
        let start = now
        var state = try makeLedger().read().get()
        _ = try state.consumePass(operationID: "pass-jump", hasActiveCommitment: true, at: start).get()
        let resetBefore = state.openCredits.resetRemaining
        XCTAssertEqual(state.requestHarderWait(cause: "cause-jump", kind: "break", scope: ["s"], operationID: "w1", at: start),
                       .waiting(remaining: 60))

        // Forward wall jump +2h on iOS 27 shifts boottime: +2h while monotonic advances only +30s.
        let jumped = FlintLedgerInstant(
            wall: start.wall.addingTimeInterval(7_230),
            monotonic: start.monotonic + 30,
            bootID: "boottime:1799997200"
        )
        state.pass.checkpoint(at: jumped)
        XCTAssertEqual(state.pass.cooldownRemaining, FlintProtectionConstants.passPeriod - 30,
                       "forward wall jump must credit only monotonic elapsed time to pass cooldown")
        XCTAssertEqual(state.pass.recoveryRemaining, 0,
                       "ambiguous boottime: jump > tolerance must fail closed on recovery release")
        XCTAssertEqual(state.harderWaitStatus(cause: "cause-jump", at: jumped), .waiting(remaining: 30),
                       "forward wall jump must advance Harder wait by monotonic time only")
        XCTAssertTrue(state.reconcileOpenCredits(at: jumped, targetKeys: [openKey], reshield: { _ in }))
        XCTAssertEqual(state.openCredits.resetRemaining, resetBefore - 30,
                       "forward wall jump must not reset Open Credit daily quota")
    }

    func testP1A_MalformedBootTimeFailsClosedAndCodableBackwardCompatible() throws {
        let start = now
        for bad in ["boottime:", "boottime:abc", "boottime:0", "boottime:-5", "boottime: 100", ""] {
            let forged = FlintLedgerInstant(wall: start.wall.addingTimeInterval(10), monotonic: start.monotonic + 10, bootID: bad)
            XCTAssertFalse(forged.hasValidBootID, "malformed bootID \(bad) must be rejected")
            XCTAssertNil(start.elapsed(until: forged))
            XCTAssertNil(start.elapsedForRelease(until: forged))
            XCTAssertNil(forged.elapsed(until: start))
        }

        // Mixed real boot UUID vs boottime: fallback cannot assume same boot.
        let realBoot = FlintLedgerInstant(wall: start.wall.addingTimeInterval(10), monotonic: start.monotonic + 10, bootID: "real-uuid-1")
        XCTAssertNil(start.elapsed(until: realBoot))
        XCTAssertNil(start.elapsedForRelease(until: realBoot))

        // Codable backward compatibility: exact 3-field wire format unchanged.
        let legacyJSON = Data(#"{"bootID":"boottime:1799990000","monotonic":10000,"wall":1800000000}"#.utf8)
        let decoded = try FlintProtectionLedger.makeDecoder().decode(FlintLedgerInstant.self, from: legacyJSON)
        XCTAssertEqual(decoded, start)
        let reencoded = try FlintProtectionLedger.makeEncoder().encode(decoded)
        XCTAssertEqual(reencoded, legacyJSON)
    }

    func testP1A_RestoreUnavailableAuthoritiesSurvivesNTPJitterAndSkipsExpiredOrRebooted() {
        let ownerEnd = FlintLedgerInstant(
            wall: wall.addingTimeInterval(600),
            monotonic: mono + 600,
            bootID: "boottime:1799990000"
        )
        let ntpShifted = FlintLedgerInstant(
            wall: wall.addingTimeInterval(301),
            monotonic: mono + 300,
            bootID: "boottime:1799990001"
        )
        XCTAssertTrue(FlintOrdinaryBreakService.shouldRestoreUnavailableAuthority(logicalEnd: ownerEnd, at: ntpShifted),
                      "1s NTP boottime: jitter must not skip shield restoration")
        let expired = FlintLedgerInstant(
            wall: wall.addingTimeInterval(601),
            monotonic: mono + 601,
            bootID: "boottime:1799990001"
        )
        XCTAssertFalse(FlintOrdinaryBreakService.shouldRestoreUnavailableAuthority(logicalEnd: ownerEnd, at: expired),
                       "expired finite owner must never be restored")
        let realReboot = FlintLedgerInstant(
            wall: wall.addingTimeInterval(300),
            monotonic: mono + 300,
            bootID: "real-boot-2"
        )
        let realOwnerEnd = FlintLedgerInstant(wall: wall.addingTimeInterval(600), monotonic: mono + 600, bootID: "real-boot-1")
        XCTAssertFalse(FlintOrdinaryBreakService.shouldRestoreUnavailableAuthority(logicalEnd: realOwnerEnd, at: realReboot),
                       "changed real boot UUID must not restore an old boot's finite owner")
        XCTAssertTrue(FlintOrdinaryBreakService.shouldRestoreUnavailableAuthority(logicalEnd: nil, at: ntpShifted),
                      "untimed Easy owner always restores")
    }

    func testP1A_OrdinaryBreakServiceSurvivesNTPJitterDuringHarderWaitAndActiveGrant() throws {
        let ledger = makeLedger()
        var carriers: Set<String> = []
        var applied: Set<Target> = []
        let endMono = mono + 3_600
        let service = FlintOrdinaryBreakService(
            ledger: ledger,
            clock: clock,
            transition: { body in body(); return true },
            context: { state, at in
                FlintBreakContext(owners: [
                    .init(
                        FlintBreakContributor(
                            cause: FlintCauseState(causeID: "session-ntp", occurrenceID: "occ-1", revision: 0,
                                                   kind: .session, tier: .harder, isActive: true),
                            selection: .blockList(FlintBreakScope(targets: [self.appA, self.appB])),
                            logicalEnd: FlintLedgerInstant(
                                wall: at.wall.addingTimeInterval(endMono - at.monotonic),
                                monotonic: endMono,
                                bootID: at.bootID
                            ),
                            timeKnown: true,
                            harder: state.harder["session-ntp"] ?? .init()
                        ),
                        storeName: "flint"
                    )
                ])
            },
            register: { record, _ in carriers.insert(record.activityName) },
            registered: { carriers.contains($0) },
            stop: { carriers.remove($0) },
            apply: { records, ctx, at in
                applied = records.reduce(into: []) { $0.formUnion(ctx?.authorizedTargets(for: $1, at: at) ?? []) }
            }
        )

        guard case let .waiting(req, _, _) = service.request(scope: FlintBreakScope(targets: [appA])) else {
            return XCTFail("Expected Harder wait")
        }

        // NTP +1s jitter during Harder wait
        mono += 60
        wall = wall.addingTimeInterval(61)
        boot = "boottime:1799990001"
        guard case let .active(record, _) = service.confirm(req) else {
            return XCTFail("NTP +1s jitter must not invalidate matured Harder wait")
        }
        XCTAssertEqual(applied, [appA])

        // NTP -1s jitter during active Ordinary Break
        mono += 60
        wall = wall.addingTimeInterval(59)
        boot = "boottime:1799990000"
        XCTAssertTrue(service.reconcile())
        XCTAssertEqual(applied, [appA], "NTP jitter must not end active Ordinary Break as reboot/supersession")
        XCTAssertNil(try ledger.peek().get().ordinaryGrants?.records.first?.endReason)
        XCTAssertEqual(try ledger.peek().get().ordinaryGrants?.records.first?.grant.id, record.grant.id)
    }

    // MARK: - P1-B: Ordinary Break fail-closed on .unavailable pass gate vs .suspended

    func testP1B_UnavailablePassGateFailsClosedAndRecoversWhenEnforcingReturns() throws {
        let ledger = makeLedger()
        var carriers: Set<String> = []
        var stopped: [String] = []
        var applyCalls = 0
        var recoveryCalls = 0
        var passGate: FlintPassRecoveryGate = .enforcing
        let endMono = mono + 3_600

        let service = FlintOrdinaryBreakService(
            ledger: ledger,
            clock: clock,
            transition: { body in body(); return true },
            context: { state, at in
                FlintBreakContext(owners: [
                    .init(
                        FlintBreakContributor(
                            cause: FlintCauseState(causeID: "session-gate", occurrenceID: "occ-1", revision: 0,
                                                   kind: .session, tier: .easy, isActive: true),
                            selection: .blockList(FlintBreakScope(targets: [self.appA])),
                            logicalEnd: FlintLedgerInstant(
                                wall: at.wall.addingTimeInterval(endMono - at.monotonic),
                                monotonic: endMono,
                                bootID: at.bootID
                            ),
                            timeKnown: true,
                            harder: state.harder["session-gate"] ?? .init()
                        ),
                        storeName: "flint"
                    )
                ])
            },
            register: { record, _ in carriers.insert(record.activityName) },
            registered: { carriers.contains($0) },
            stop: { carriers.remove($0); stopped.append($0) },
            apply: { _, _, _ in applyCalls += 1 },
            gate: { passGate },
            reportRecovery: { _ in recoveryCalls += 1 }
        )

        guard case let .confirmation(req) = service.request(scope: FlintBreakScope(targets: [appA])),
              case let .active(record, _) = service.confirm(req) else {
            return XCTFail("Expected active break")
        }
        let applyBefore = applyCalls
        let recoveryBefore = recoveryCalls

        // Break expires while pass gate is `.unavailable`.
        mono += 300
        wall = wall.addingTimeInterval(300)
        passGate = .unavailable

        XCTAssertFalse(service.reconcile(), "reconcile must fail closed when pass gate is .unavailable")
        XCTAssertEqual(applyCalls, applyBefore)
        XCTAssertTrue(stopped.isEmpty, "carrier must not be stopped while pass gate is .unavailable")
        let pendingRecord = try XCTUnwrap(ledger.peek().get().ordinaryGrants?.records.first)
        XCTAssertEqual(pendingRecord.grant.id, record.grant.id)
        XCTAssertEqual(pendingRecord.endReason, .deadline)
        XCTAssertTrue(pendingRecord.applicationPending, "applicationPending must remain true until shields reapply")
        XCTAssertEqual(recoveryCalls, recoveryBefore, "arming health must not be cleared while pass gate is .unavailable")

        // Once pass gate recovers to `.enforcing`, reconcile reapplies shields, stops carrier, and archives.
        passGate = .enforcing
        XCTAssertTrue(service.reconcile())
        XCTAssertEqual(applyCalls, applyBefore + 1)
        XCTAssertEqual(stopped, [record.activityName])
        XCTAssertTrue(try ledger.peek().get().ordinaryGrants?.records.isEmpty == true)
        XCTAssertEqual(recoveryCalls, recoveryBefore + 1)

        // Even with no active records, `.unavailable` must not clear arming health.
        passGate = .unavailable
        let recoveryAfterClean = recoveryCalls
        XCTAssertFalse(service.reconcile())
        XCTAssertEqual(recoveryCalls, recoveryAfterClean)
    }

    func testP1B_SuspendedPassGateSkipsShieldApplyWithoutFailingArchive() throws {
        let ledger = makeLedger()
        var carriers: Set<String> = []
        var stopped: [String] = []
        var applyCalls = 0
        var passGate: FlintPassRecoveryGate = .enforcing
        let endMono = mono + 3_600

        let service = FlintOrdinaryBreakService(
            ledger: ledger,
            clock: clock,
            transition: { body in body(); return true },
            context: { state, at in
                FlintBreakContext(owners: [
                    .init(
                        FlintBreakContributor(
                            cause: FlintCauseState(causeID: "session-susp", occurrenceID: "occ-1", revision: 0,
                                                   kind: .session, tier: .easy, isActive: true),
                            selection: .blockList(FlintBreakScope(targets: [self.appA])),
                            logicalEnd: FlintLedgerInstant(
                                wall: at.wall.addingTimeInterval(endMono - at.monotonic),
                                monotonic: endMono,
                                bootID: at.bootID
                            ),
                            timeKnown: true,
                            harder: state.harder["session-susp"] ?? .init()
                        ),
                        storeName: "flint"
                    )
                ])
            },
            register: { record, _ in carriers.insert(record.activityName) },
            registered: { carriers.contains($0) },
            stop: { carriers.remove($0); stopped.append($0) },
            apply: { _, _, _ in applyCalls += 1 },
            gate: { passGate }
        )

        guard case let .confirmation(req) = service.request(scope: FlintBreakScope(targets: [appA])),
              case let .active(record, _) = service.confirm(req) else {
            return XCTFail("Expected active break")
        }
        let applyBefore = applyCalls

        // Emergency Pass recovery suspends enforcement and ends the break.
        mono += 300
        wall = wall.addingTimeInterval(300)
        passGate = .suspended(until: wall.addingTimeInterval(3_600))

        XCTAssertEqual(service.request(scope: FlintBreakScope(targets: [appA])), .refused(.unavailable))
        XCTAssertTrue(service.reconcile(), ".suspended skips shield apply and finishes archiving cleanly")
        XCTAssertEqual(applyCalls, applyBefore, "shields must not be re-applied during Emergency Pass recovery")
        XCTAssertEqual(stopped, [record.activityName])
        XCTAssertTrue(try ledger.peek().get().ordinaryGrants?.records.isEmpty == true)
    }

    // MARK: - P1-C: Ordinary Breaks include Hardcore ledger timers

    func testP1C_ActiveInstagramCycleDeniesOverlappingBreakAndInvalidStateFailsClosed() throws {
        // Set daytime UTC (14:00) so night is inactive, then test active cooldown vs idle vs night.
        wall = ISO8601DateFormatter().date(from: "2026-10-28T14:00:00Z")!
        var state = try makeLedger().read().get()
        var cycle = InstagramCycle(token: appA.token, now: now, calendar: utcCalendar)
        cycle.installing = false
        cycle.cooling = true
        state.instagram = cycle

        let owners = try XCTUnwrap(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        XCTAssertEqual(owners.count, 1)
        XCTAssertEqual(owners[0].contributor.cause?.tier, .hardcore)
        XCTAssertEqual(owners[0].contributor.cause?.isActive, true)

        let easySession = FlintBreakContext.Owner(
            FlintBreakContributor(
                cause: FlintCauseState(causeID: "easy-sess", occurrenceID: "occ", revision: 0,
                                       kind: .session, tier: .easy, isActive: true),
                selection: .blockList(FlintBreakScope(targets: [appA, appB])),
                logicalEnd: FlintLedgerInstant(wall: wall.addingTimeInterval(3_600), monotonic: mono + 3_600, bootID: boot),
                timeKnown: true,
                harder: .init()
            ),
            storeName: "flint"
        )
        let context = FlintBreakContext(owners: [easySession] + owners)
        // Overlapping target appA is denied as Hardcore.
        XCTAssertEqual(
            FlintBreakAuthorization.decide(
                contributors: context.contributors, existingGrants: [],
                request: .init(operationID: "op-a", scope: .init(targets: [appA])), clock: clock
            ),
            .deny(.hardcore)
        )
        // Whole-category request may overlap appA -> denied as Hardcore.
        XCTAssertEqual(
            FlintBreakAuthorization.decide(
                contributors: context.contributors, existingGrants: [],
                request: .init(operationID: "op-cat", scope: .init(targets: [catC])), clock: clock
            ),
            .deny(.hardcore)
        )
        // Disjoint target appB remains releasable.
        XCTAssertEqual(
            FlintBreakAuthorization.decide(
                contributors: context.contributors, existingGrants: [],
                request: .init(operationID: "op-b", scope: .init(targets: [appB])), clock: clock
            ),
            .confirmEasy
        )

        // Daytime non-cooling Instagram cycle is inactive and does not block breaks.
        cycle.cooling = false
        state.instagram = cycle
        let idleOwners = try XCTUnwrap(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        XCTAssertEqual(idleOwners[0].contributor.cause?.isActive, false)

        // Installing or undecodable token fails closed (nil).
        cycle.installing = true
        state.instagram = cycle
        XCTAssertNil(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        cycle.installing = false
        state.instagram = cycle
        XCTAssertNil(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { _ in nil }
        ))
    }

    func testP1C_ActiveUsageCooldownAndDelayedBlockDenyOrRevokeBreaksAndValidateStructure() throws {
        var state = try makeLedger().read().get()
        let selectionA = try encodeScope([appA])

        // 1. Active cooling Usage Cooldown denies overlapping break.
        var cdRule = FlintUsageCooldownRule(
            id: "cd1", name: "Social", selectionData: selectionA,
            usageMinutes: 15, cooldownMinutes: 20, enabled: true, now: now
        )
        cdRule.cooling = true
        cdRule.cooldownEnd = wall.addingTimeInterval(20 * 60)
        state.usageCooldowns = FlintUsageCooldownState(rules: [cdRule])

        let cdOwners = try XCTUnwrap(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        let easySession = FlintBreakContext.Owner(
            FlintBreakContributor(
                cause: FlintCauseState(causeID: "easy-sess", occurrenceID: "occ", revision: 0,
                                       kind: .session, tier: .easy, isActive: true),
                selection: .blockList(FlintBreakScope(targets: [appA, appB])),
                logicalEnd: FlintLedgerInstant(wall: wall.addingTimeInterval(3_600), monotonic: mono + 3_600, bootID: boot),
                timeKnown: true,
                harder: .init()
            ),
            storeName: "flint"
        )
        let cdContext = FlintBreakContext(owners: [easySession] + cdOwners)
        XCTAssertEqual(
            FlintBreakAuthorization.decide(
                contributors: cdContext.contributors, existingGrants: [],
                request: .init(operationID: "op-cd", scope: .init(targets: [appA])), clock: clock
            ),
            .deny(.hardcore)
        )

        // An active break on [appA, appB] has appA revoked when Usage Cooldown starts enforcing.
        let grant = FlintBreakGrant(
            id: "g-cd", operationID: "op-g", scope: .init(targets: [appA, appB]),
            causes: [.init(easySession.contributor.cause!)],
            acceptedAt: now,
            deadline: FlintLedgerInstant(wall: wall.addingTimeInterval(300), monotonic: mono + 300, bootID: boot)
        )
        let record = FlintOrdinaryGrantState.Record(
            grant: grant,
            authorities: [try .init(contributor: easySession.contributor, storeName: "flint")]
        )
        XCTAssertEqual(cdContext.authorizedTargets(for: record, at: now), [appB],
                       "enforcing Hardcore usage cooldown must revoke overlapping appA from active break")

        // Corrupt usageCooldowns structure (invalid duration) or retiredStores fails closed (nil).
        var badCooldowns = FlintUsageCooldownState(rules: [cdRule])
        badCooldowns.rules[0].usageMinutes = 0
        state.usageCooldowns = badCooldowns
        XCTAssertNil(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        state.usageCooldowns = FlintUsageCooldownState(rules: [], retiredStores: ["flint.cd.orphan"])
        XCTAssertNil(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        state.usageCooldowns = nil

        // 2. Active blocking Delayed Block (and finished && needsRepair) denies overlapping break.
        var block = FlintDelayedBlock(
            scopeName: "Quick lock", selectionData: selectionA,
            graceMinutes: 0, blockMinutes: 15, now: now, calendar: utcCalendar
        )
        state.delayedBlock = block
        let dbOwners = try XCTUnwrap(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        XCTAssertEqual(
            FlintBreakAuthorization.decide(
                contributors: ([easySession] + dbOwners).map(\.contributor), existingGrants: [],
                request: .init(operationID: "op-db", scope: .init(targets: [appA])), clock: clock
            ),
            .deny(.hardcore)
        )

        // finished && needsRepair still enforces Hardcore until clear is verified.
        block.finished = true
        block.needsRepair = true
        state.delayedBlock = block
        let repairOwners = try XCTUnwrap(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
        XCTAssertEqual(repairOwners.count, 1)
        XCTAssertEqual(repairOwners[0].contributor.cause?.isActive, true)

        // finished && !needsRepair is cleared and emits no owners.
        block.needsRepair = false
        state.delayedBlock = block
        XCTAssertTrue(try XCTUnwrap(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        )).isEmpty)

        // Invalid delayedBlock structure fails closed (nil).
        var badBlock = FlintDelayedBlock(
            scopeName: "Bad", selectionData: selectionA,
            graceMinutes: 0, blockMinutes: 15, now: now, calendar: utcCalendar
        )
        badBlock.blockSeconds = -10
        state.delayedBlock = badBlock
        XCTAssertNil(FlintBreakContext.ledgerTimerOwners(
            from: state, at: now, calendar: utcCalendar,
            decodeSelection: decodeScope,
            decodeAppToken: { Target(kind: .application, token: $0) }
        ))
    }

    // MARK: - P2-A: Open Credit contributor blind spots

    func testP2A_OpenCreditContributorStoresCoverDelayedBlockRepairDisabledCooldownsAndRetainedProtection() throws {
        var state = try makeLedger().read().get()
        let base: [(kind: FlintOpenCreditContributorKind, storeName: String)] = [
            (.session, "flint"),
            (.safariRestriction, "flint.web")
        ]

        // 1. delayedBlock with finished == true && needsRepair == true must remain a contributor.
        var block = FlintDelayedBlock(
            scopeName: "Lock", selectionData: Data("sel".utf8),
            graceMinutes: 0, blockMinutes: 15, now: now, calendar: utcCalendar
        )
        block.finished = true
        block.needsRepair = true
        state.delayedBlock = block

        // 2. Disabled/retired usageCooldowns rules with pending || needsRepair + retiredStores.
        var disabledPending = FlintUsageCooldownRule(
            id: "cdPending", name: "DP", selectionData: Data("sel".utf8),
            usageMinutes: 10, cooldownMinutes: 10, enabled: false, now: now
        )
        disabledPending.pending = true
        disabledPending.needsRepair = false

        var retiredRepair = FlintUsageCooldownRule(
            id: "cdRepair", name: "RR", selectionData: Data("sel".utf8),
            usageMinutes: 10, cooldownMinutes: 10, enabled: false, now: now
        )
        retiredRepair.retired = true
        retiredRepair.pending = false
        retiredRepair.needsRepair = true

        var cleanDisabled = FlintUsageCooldownRule(
            id: "cdClean", name: "Clean", selectionData: Data("sel".utf8),
            usageMinutes: 10, cooldownMinutes: 10, enabled: false, now: now
        )
        cleanDisabled.pending = false
        cleanDisabled.needsRepair = false

        state.usageCooldowns = FlintUsageCooldownState(
            rules: [disabledPending, retiredRepair, cleanDisabled],
            retiredStores: ["flint.cd.deleted1"]
        )

        // 3. FlintRetainedProtection receipts for schedule, limit, and non-active uncleared openLimit.
        let retained: [String: FlintRetainedProtection.Receipt] = [
            "flint.rule.schedRetained.r1": .init(endsAt: wall.addingTimeInterval(600), cleared: false),
            "flint.limit.limitRetained.r2": .init(endsAt: wall.addingTimeInterval(600), cleared: false),
            "flint.openLimit.openOld.r1": .init(endsAt: wall.addingTimeInterval(600), cleared: false),
            "flint.openLimit.openActive.r1": .init(endsAt: wall.addingTimeInterval(600), cleared: false)
        ]

        let resolved = try XCTUnwrap(FlintOpenCreditContributorStores.resolve(
            base: base,
            ledgerState: state,
            retained: .available(retained),
            activeOpenRuleIDs: ["openActive"]
        ))
        let names = Set(resolved.map(\.storeName))
        XCTAssertTrue(names.contains(FlintDelayedBlock.storeName), "finished && needsRepair delayedBlock must be included")
        XCTAssertTrue(names.contains("flint.cd.cdPending"), "disabled pending cooldown must be included")
        XCTAssertTrue(names.contains("flint.cd.cdRepair"), "retired needsRepair cooldown must be included")
        XCTAssertTrue(names.contains("flint.cd.deleted1"), "retired cooldown store must be included")
        XCTAssertFalse(names.contains("flint.cd.cdClean"), "clean disabled cooldown should not be included")
        XCTAssertTrue(names.contains("flint.schedRetained"), "retained schedule store must be included")
        XCTAssertTrue(names.contains("flintL.limitRetained"), "retained limit store must be included")
        XCTAssertTrue(names.contains("flintO.openOld"), "uncleared retired openLimit store must be included")
        XCTAssertFalse(names.contains("flintO.openActive"), "active covering openLimit must not self-block")

        // 4. FlintRetainedProtection.unavailable fails closed (nil -> .unavailable).
        XCTAssertNil(FlintOpenCreditContributorStores.resolve(
            base: base, ledgerState: state, retained: .unavailable
        ))
        XCTAssertEqual(FlintOpenCreditBlocking.query(target: openKey, kind: .application, stores: nil).reason, .unavailable)

        // 5. Unknown retained receipt key fails closed (nil).
        XCTAssertNil(FlintOpenCreditContributorStores.resolve(
            base: base,
            ledgerState: state,
            retained: .available(["unknown.activity.key": .init(endsAt: wall, cleared: false)])
        ))

        // 6. Clean finished delayedBlock (!needsRepair) is excluded; invalid delayedBlock fails closed.
        state.delayedBlock?.needsRepair = false
        let resolvedAfterClear = try XCTUnwrap(FlintOpenCreditContributorStores.resolve(
            base: base, ledgerState: state, retained: .available([:])
        ))
        XCTAssertFalse(resolvedAfterClear.map(\.storeName).contains(FlintDelayedBlock.storeName))

        var damagedBlock = FlintDelayedBlock(
            scopeName: "Bad", selectionData: Data("sel".utf8),
            graceMinutes: 0, blockMinutes: 15, now: now, calendar: utcCalendar
        )
        damagedBlock.blockSeconds = -1
        state.delayedBlock = damagedBlock
        XCTAssertNil(FlintOpenCreditContributorStores.resolve(
            base: base, ledgerState: state, retained: .available([:])
        ))
    }

    // MARK: - P2-B: Open Credit applyCommitted avoids LOCK_NB contention / redundant reads

    private final class PairTestDefaults: UserDefaults, FlintPairFixture {
        let pairDirectory: URL
        init?(suiteName: String, pairDirectory: URL) {
            self.pairDirectory = pairDirectory
            super.init(suiteName: suiteName)
        }
        func permits(_ step: FlintSleepPair.Step) -> Bool { true }
    }

    func testP2B_ReadOnlySleepPairAccessSucceedsUnderContendedLockWithoutStrandingOpenCredit() throws {
        let pairDir = directory.appendingPathComponent("sleep-pair", isDirectory: true)
        try FileManager.default.createDirectory(at: pairDir, withIntermediateDirectories: true)
        let suite = "flint.tests.p2b.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(PairTestDefaults(suiteName: suite, pairDirectory: pairDir))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Establish a committed flint-sleep-pair.v2 generation.
        let committed = FlintSleepPair.access(defaults, recover: true) {
            FlintSleepPair.commit(rules: Data("[]".utf8), in: defaults)
        }
        XCTAssertEqual(committed, true)

        // Hold an external exclusive lock on flint-sleep-pair.lock (simulating a concurrent
        // Sleep/Schedule editor or Emergency Pass scope read holding the pair lock).
        let lockPath = pairDir.appendingPathComponent("flint-sleep-pair.lock").path
        let holderFD = open(lockPath, O_RDWR)
        XCTAssertGreaterThanOrEqual(holderFD, 0)
        XCTAssertEqual(flock(holderFD, LOCK_EX | LOCK_NB), 0)
        defer { flock(holderFD, LOCK_UN); close(holderFD) }

        // Sanity check: the old readOnlyScope: false path fails immediately on EWOULDBLOCK.
        let blockedWriteAccess: Data? = FlintSleepPair.access(defaults, recover: false, readOnlyScope: false) {
            FlintSleepPair.object(FlintRuleStoreKey.schedules.rawValue, in: defaults) as? Data
        } ?? nil
        XCTAssertNil(blockedWriteAccess, "non-readonly pair access fails with EWOULDBLOCK when contended")

        // The fixed readOnlyScope: true path succeeds under ledger.lock even while
        // flint-sleep-pair.lock is held, so accept() + applyCommitted() never strand a credit!
        let ledger = makeLedger()
        var registrations: [String: TimeInterval] = [:]
        var released: [String] = []
        var contextCalls = 0
        let restoration = FlintOpenCreditRestoration(
            kind: .application,
            encodedToken: openPayload,
            storeNames: ["flintO.open-1"]
        )
        let service = FlintOpenCreditService(
            ledger: ledger,
            clock: clock,
            context: {
                contextCalls += 1
                guard let scheduleBytes = FlintSleepPair.access(defaults, recover: false, readOnlyScope: true, {
                    FlintSleepPair.object(FlintRuleStoreKey.schedules.rawValue, in: defaults) as? Data
                }) ?? nil, scheduleBytes == Data("[]".utf8) else { return nil }
                return FlintOpenCreditContext(
                    coveringCaps: ["open-1": 3],
                    targetKeys: [self.openKey],
                    restoration: restoration,
                    fingerprints: ["open-1": "fp-1"],
                    scopes: ["open-1": "scope-1"],
                    activities: ["open-1": "flint.openLimit.open-1.r1"]
                )
            },
            register: { grant, remaining in registrations[grant.activityName] = remaining },
            registered: { registrations[$0] != nil },
            release: { grant in released.append(grant.targetKey) },
            reshield: { _ in },
            stop: { registrations[$0] = nil }
        )

        let receipt = try service.accept(target: openKey, operationID: "op-p2b-contended").get()
        XCTAssertEqual(released, [receipt.grant.targetKey],
                       "spent Open Credit must apply cleanly under contended flint-sleep-pair.lock")
        XCTAssertEqual(contextCalls, 2,
                       "applyCommitted must not perform a redundant second context read when carrier is already registered")
        XCTAssertEqual(try ledger.peek().get().openCredits.counters[openKey]?.used, 1)
    }

    func testP2B_ReverseLockOrderConcurrencyBetweenSleepPairAndOpenCreditDoesNotDeadlockOrStrand() throws {
        let pairDir = directory.appendingPathComponent("sleep-pair-race", isDirectory: true)
        try FileManager.default.createDirectory(at: pairDir, withIntermediateDirectories: true)
        let suite = "flint.tests.p2b.race.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(PairTestDefaults(suiteName: suite, pairDirectory: pairDir))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(FlintSleepPair.access(defaults, recover: true) {
            FlintSleepPair.commit(rules: Data("[]".utf8), in: defaults)
        }, true)

        let ledger = makeLedger()
        _ = try ledger.read().get()

        let pairHeld = DispatchSemaphore(value: 0)
        let bothDone = DispatchGroup()
        var pairThreadResult: Result<Int, FlintLedgerError>?
        var creditResult: Result<FlintOpenCreditReceipt, FlintOpenCreditRefusal>?

        // Thread 1: acquires flint-sleep-pair.lock FIRST, then acquires ledger.lock.
        bothDone.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { bothDone.leave() }
            let locked: Void? = FlintSleepPair.access(defaults, recover: false, readOnlyScope: false) {
                pairHeld.signal()
                usleep(20_000)
                pairThreadResult = ledger.transaction { state in
                    state.harder["race-probe", default: .init()].committedCount += 1
                    return state.harder["race-probe"]?.committedCount ?? 0
                }
            }
            XCTAssertNotNil(locked)
        }

        XCTAssertEqual(pairHeld.wait(timeout: .now() + 2), .success)

        // Thread 2: runs OpenCredit accept -> applyCommitted (acquires ledger.lock, reads
        // schedules via readOnlyScope: true while Thread 1 holds flint-sleep-pair.lock).
        let restoration = FlintOpenCreditRestoration(
            kind: .application, encodedToken: openPayload, storeNames: ["flintO.open-1"]
        )
        var registrations: [String: TimeInterval] = [:]
        var released: [String] = []
        let service = FlintOpenCreditService(
            ledger: ledger,
            clock: clock,
            context: {
                guard let bytes = FlintSleepPair.access(defaults, recover: false, readOnlyScope: true, {
                    FlintSleepPair.object(FlintRuleStoreKey.schedules.rawValue, in: defaults) as? Data
                }) ?? nil, bytes == Data("[]".utf8) else { return nil }
                return FlintOpenCreditContext(
                    coveringCaps: ["open-1": 3],
                    targetKeys: [self.openKey],
                    restoration: restoration,
                    fingerprints: ["open-1": "fp-1"],
                    scopes: ["open-1": "scope-1"],
                    activities: ["open-1": "flint.openLimit.open-1.r1"]
                )
            },
            register: { grant, remaining in registrations[grant.activityName] = remaining },
            registered: { registrations[$0] != nil },
            release: { grant in released.append(grant.targetKey) },
            reshield: { _ in },
            stop: { registrations[$0] = nil }
        )

        bothDone.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { bothDone.leave() }
            creditResult = service.accept(target: self.openKey, operationID: "op-race")
        }

        XCTAssertEqual(bothDone.wait(timeout: .now() + 5), .success, "must finish without deadlock")
        XCTAssertEqual(try pairThreadResult?.get(), 1)
        XCTAssertEqual(try creditResult?.get().grant.targetKey, openKey)
        XCTAssertEqual(released, [openKey])
    }
}
