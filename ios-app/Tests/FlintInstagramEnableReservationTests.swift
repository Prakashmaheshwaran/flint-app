import XCTest
@testable import FlintCore

#if canImport(DeviceActivity) && canImport(FamilyControls) && canImport(ManagedSettings)
import DeviceActivity
import FamilyControls
import ManagedSettings
/// Synthetic reservation tests exercising the production `FlintInstagram.enable`
/// and `FlintInstagram.matchesEnableExpectation` guards against a temp-directory
/// `FlintProtectionLedger` (no live App Group store or OS services).
final class FlintInstagramEnableReservationTests: XCTestCase {
    private var directory: URL!
    private var now: Date!
    private var monotonic: TimeInterval = 10_000
    private var boot: String? = "boot-enable-test"
    private let tokenA = Data([0x01, 0x02, 0x03])
    private let tokenB = Data([0x09, 0x08, 0x07])

    private var zone = TimeZone(identifier: "America/New_York")!

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal
    }

    private var clock: FlintClock {
        FlintClock(
            now: { [unowned self] in self.now },
            monotonic: { [unowned self] in self.monotonic },
            bootSessionID: { [unowned self] in self.boot },
            calendar: { [unowned self] in self.calendar }
        )
    }

    private var instant: FlintLedgerInstant { FlintLedgerInstant(clock: clock) }

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-instagram-enable-\(UUID().uuidString)", isDirectory: true)
        now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12, minute: 0))!
        monotonic = 10_000
        boot = "boot-enable-test"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeLedger() -> FlintProtectionLedger {
        let sub = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var subMarker: Date?
        return FlintProtectionLedger(
            directory: sub,
            clock: clock,
            lockTimeout: 5,
            initializedMarker: { subMarker },
            setInitializedMarker: { subMarker = $0 },
            migrate: { state, at in state.importLegacyPass(.absent, at: at) }
        )
    }

    private func initializedLedger() throws -> FlintProtectionLedger {
        let ledger = makeLedger()
        _ = try ledger.read().get()
        return ledger
    }

    private func settledDisabledCycle(token: Data? = nil) -> InstagramCycle {
        var cycle = InstagramCycle(token: token ?? tokenA, now: instant, calendar: calendar)
        cycle.installing = false
        cycle.disabled = true
        cycle.disableAt = nil
        cycle.disableAnchor = nil
        cycle.pending = false
        cycle.retired = false
        return cycle
    }

    private func activeCycle(token: Data? = nil) -> InstagramCycle {
        var cycle = InstagramCycle(token: token ?? tokenA, now: instant, calendar: calendar)
        cycle.installing = false
        cycle.disabled = nil
        cycle.pending = false
        cycle.retired = false
        return cycle
    }

    private func currentBoundary() throws -> Date {
        try XCTUnwrap(InstagramCycle.occurrence(now, calendar: calendar)?.end)
    }

    private final class InstallerSpy {
        var activities = Set<String>()
        var inventoryCalls = 0
        var ensureCalls = 0
        var stopCalls: [Set<String>] = []
        var reconcileCalls = 0
        var ensureShouldSucceed = true
        var ensurePredicate: ((InstagramRegistration.Monitor) -> Bool)?
        var stopShouldSucceed = true
        var failedStops = Set<String>()
        var onStop: ((Set<String>) -> Void)?
        var reconcileShouldSucceed = true
        var onReconcile: (() -> Void)?
        var consentID: UUID? = UUID()

        func inventory() -> Set<String> {
            inventoryCalls += 1
            return activities
        }

        func ensure(_ monitor: InstagramRegistration.Monitor) -> Bool {
            ensureCalls += 1
            guard ensureShouldSucceed else { return false }
            if let predicate = ensurePredicate, !predicate(monitor) { return false }
            activities.insert(monitor.name)
            return true
        }

        func stop(_ names: Set<String>) {
            stopCalls.append(names)
            onStop?(names)
            guard stopShouldSucceed else { return }
            activities.subtract(names.subtracting(failedStops))
        }

        func reconcile() -> Bool {
            reconcileCalls += 1
            onReconcile?()
            return reconcileShouldSucceed
        }

        var hadSideEffects: Bool {
            ensureCalls > 0 || !stopCalls.isEmpty || reconcileCalls > 0
        }
    }

    @available(iOS 17.4, *)
    private func runEnable(
        ledger: FlintProtectionLedger,
        token: Data? = nil,
        confirmedEnd: Date,
        expected: FlintInstagramEnableExpectation,
        spy: InstallerSpy,
        authorized: @escaping () -> Bool = { true },
        peekOverride: (() -> Result<FlintLedgerState, FlintLedgerError>)? = nil,
        transactionOverride: (((inout FlintLedgerState) -> Bool) -> Result<Bool, FlintLedgerError>)? = nil
    ) -> Bool {
        FlintInstagram.enable(
            encodedToken: token ?? tokenA,
            confirmedEnd: confirmedEnd,
            expected: expected,
            currentCalendar: { self.calendar },
            now: { self.instant },
            authorized: authorized,
            peek: peekOverride ?? { ledger.peek() },
            transaction: transactionOverride ?? { body in ledger.transaction(body) },
            inventory: spy.inventory,
            ensure: spy.ensure,
            withFiniteConsent: { body in body(spy.consentID) },
            stop: spy.stop,
            reconcile: spy.reconcile
        )
    }

    func testZoneChangeBeforeReservationOrCommitInvalidatesReviewedEnd() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let original = zone
        defer { zone = original }
        for changeAt in [1, 2] {
            zone = original
            let ledger = try initializedLedger()
            let previous = settledDisabledCycle()
            try ledger.transaction { $0.instagram = previous }.get()
            let end = try currentBoundary()
            let spy = InstallerSpy()
            var writes = 0
            let success = runEnable(
                ledger: ledger, confirmedEnd: end, expected: .disabledPreset(id: previous.id), spy: spy,
                transactionOverride: { body in
                    writes += 1
                    if writes == changeAt { self.zone = TimeZone(identifier: "America/Los_Angeles")! }
                    return ledger.transaction(body)
                }
            )
            XCTAssertNotEqual(try currentBoundary(), end)
            XCTAssertFalse(success)
            XCTAssertEqual(try ledger.peek().get().instagram, previous)
            XCTAssertTrue(spy.activities.isEmpty)
            XCTAssertEqual(spy.ensureCalls > 0, changeAt == 2)
        }
    }

    func testStableControlsFreshAbsentAndSettledDisabledPresetSucceed() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let end = try currentBoundary()

        // 1. Stable fresh setup: expected .absent with nil ledger slot succeeds.
        let freshLedger = try initializedLedger()
        let freshSpy = InstallerSpy()
        XCTAssertTrue(runEnable(ledger: freshLedger, confirmedEnd: end, expected: .absent, spy: freshSpy))
        let installedFresh = try XCTUnwrap(freshLedger.peek().get().instagram)
        XCTAssertFalse(installedFresh.installing)
        XCTAssertNil(installedFresh.disabled)
        XCTAssertNil(installedFresh.restoringDisabledPreset)
        XCTAssertTrue(installedFresh.usageRegistered)
        XCTAssertEqual(installedFresh.allFiniteGuard, freshSpy.consentID)
        XCTAssertEqual(installedFresh.token, tokenA)
        XCTAssertGreaterThan(freshSpy.ensureCalls, 0)
        XCTAssertEqual(freshSpy.reconcileCalls, 1)

        // 2. Stable re-enable: expected .disabledPreset(id: A) with settled disabled A succeeds.
        let restoreLedger = try initializedLedger()
        let presetA = settledDisabledCycle(token: tokenA)
        _ = try restoreLedger.transaction { $0.instagram = presetA }.get()
        let restoreSpy = InstallerSpy()
        XCTAssertTrue(runEnable(ledger: restoreLedger, confirmedEnd: end, expected: .disabledPreset(id: presetA.id), spy: restoreSpy))
        let installedRestore = try XCTUnwrap(restoreLedger.peek().get().instagram)
        XCTAssertNotEqual(installedRestore.id, presetA.id)
        XCTAssertFalse(installedRestore.installing)
        XCTAssertNil(installedRestore.disabled)
        XCTAssertNil(installedRestore.restoringDisabledPreset)
        XCTAssertTrue(installedRestore.usageRegistered)
        XCTAssertEqual(installedRestore.allFiniteGuard, restoreSpy.consentID)
        XCTAssertEqual(restoreSpy.reconcileCalls, 1)

        // 3. Rollback on registration failure restores exact disabled A (not nil or retired).
        let rollbackLedger = try initializedLedger()
        let disabledA = settledDisabledCycle(token: tokenA)
        _ = try rollbackLedger.transaction { $0.instagram = disabledA }.get()
        let failingSpy = InstallerSpy()
        failingSpy.ensureShouldSucceed = false
        XCTAssertFalse(runEnable(ledger: rollbackLedger, confirmedEnd: end, expected: .disabledPreset(id: disabledA.id), spy: failingSpy))
        XCTAssertEqual(try rollbackLedger.peek().get().instagram, disabledA)
        XCTAssertEqual(failingSpy.reconcileCalls, 0)

        // 4. Rollback on fresh registration failure retires candidate rather than leaving it active.
        let freshFailLedger = try initializedLedger()
        let freshFailSpy = InstallerSpy()
        freshFailSpy.ensureShouldSucceed = false
        XCTAssertFalse(runEnable(ledger: freshFailLedger, confirmedEnd: end, expected: .absent, spy: freshFailSpy))
        let rolledBack = try XCTUnwrap(freshFailLedger.peek().get().instagram)
        XCTAssertTrue(rolledBack.retired)
        XCTAssertFalse(rolledBack.installing)
    }

    func testSwapsBeforeFirstReadRejectWithoutInstallerSideEffects() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let end = try currentBoundary()
        let presetA = settledDisabledCycle(token: tokenA)
        let presetB = settledDisabledCycle(token: tokenA)
        let activeA = activeCycle(token: tokenA)

        // Reviewed disabled A, deleted to nil before enable() peeks -> must NOT treat as fresh setup.
        let deletedLedger = try initializedLedger()
        let deletedSpy = InstallerSpy()
        XCTAssertFalse(runEnable(ledger: deletedLedger, confirmedEnd: end, expected: .disabledPreset(id: presetA.id), spy: deletedSpy))
        XCTAssertNil(try deletedLedger.peek().get().instagram)
        XCTAssertEqual(deletedSpy.inventoryCalls, 0)
        XCTAssertFalse(deletedSpy.hadSideEffects)

        // Reviewed disabled A, replaced by different disabled B with same token before peek.
        let swappedLedger = try initializedLedger()
        _ = try swappedLedger.transaction { $0.instagram = presetB }.get()
        let swappedSpy = InstallerSpy()
        XCTAssertFalse(runEnable(ledger: swappedLedger, confirmedEnd: end, expected: .disabledPreset(id: presetA.id), spy: swappedSpy))
        XCTAssertEqual(try swappedLedger.peek().get().instagram, presetB)
        XCTAssertEqual(swappedSpy.inventoryCalls, 0)
        XCTAssertFalse(swappedSpy.hadSideEffects)

        // Reviewed fresh .absent, disabled B with same token appeared before peek.
        let appearedDisabledLedger = try initializedLedger()
        _ = try appearedDisabledLedger.transaction { $0.instagram = presetB }.get()
        let appearedDisabledSpy = InstallerSpy()
        XCTAssertFalse(runEnable(ledger: appearedDisabledLedger, confirmedEnd: end, expected: .absent, spy: appearedDisabledSpy))
        XCTAssertEqual(try appearedDisabledLedger.peek().get().instagram, presetB)
        XCTAssertEqual(appearedDisabledSpy.inventoryCalls, 0)
        XCTAssertFalse(appearedDisabledSpy.hadSideEffects)

        // Reviewed fresh .absent, active A appeared before peek.
        let appearedActiveLedger = try initializedLedger()
        _ = try appearedActiveLedger.transaction { $0.instagram = activeA }.get()
        let appearedActiveSpy = InstallerSpy()
        XCTAssertFalse(runEnable(ledger: appearedActiveLedger, confirmedEnd: end, expected: .absent, spy: appearedActiveSpy))
        XCTAssertEqual(try appearedActiveLedger.peek().get().instagram, activeA)
        XCTAssertEqual(appearedActiveSpy.inventoryCalls, 0)
        XCTAssertFalse(appearedActiveSpy.hadSideEffects)
    }

    func testSwapsAfterPeekBeforeAtomicReserveRejectWithoutInstallerSideEffects() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let end = try currentBoundary()
        let presetA = settledDisabledCycle(token: tokenA)
        let presetB = settledDisabledCycle(token: tokenA)
        let activeA = activeCycle(token: tokenA)

        struct CaseSpec {
            let label: String
            let initial: InstagramCycle?
            let expected: FlintInstagramEnableExpectation
            let swappedTo: InstagramCycle?
        }

        let cases: [CaseSpec] = [
            .init(label: "disabled A deleted to nil after peek", initial: presetA, expected: .disabledPreset(id: presetA.id), swappedTo: nil),
            .init(label: "disabled A swapped to disabled B (same token) after peek", initial: presetA, expected: .disabledPreset(id: presetA.id), swappedTo: presetB),
            .init(label: "fresh nil swapped to disabled A (same token) after peek", initial: nil, expected: .absent, swappedTo: presetA),
            .init(label: "fresh nil swapped to disabled B (same token) after peek", initial: nil, expected: .absent, swappedTo: presetB),
            .init(label: "fresh nil swapped to active A after peek", initial: nil, expected: .absent, swappedTo: activeA),
        ]

        for spec in cases {
            let ledger = try initializedLedger()
            _ = try ledger.transaction { $0.instagram = spec.initial }.get()
            let spy = InstallerSpy()
            var didSwapAfterPeek = false

            let ok = runEnable(
                ledger: ledger,
                confirmedEnd: end,
                expected: spec.expected,
                spy: spy,
                peekOverride: {
                    let snapshot = ledger.peek()
                    if !didSwapAfterPeek {
                        didSwapAfterPeek = true
                        _ = ledger.transaction { $0.instagram = spec.swappedTo }
                    }
                    return snapshot
                }
            )

            XCTAssertFalse(ok, spec.label)
            XCTAssertTrue(didSwapAfterPeek, spec.label)
            XCTAssertEqual(try ledger.peek().get().instagram, spec.swappedTo, spec.label)
            XCTAssertFalse(spy.hadSideEffects, "Rejected reservation must not trigger installer side effects: \(spec.label)")
        }
    }

    func testTransientReadAndTransactionErrorsAreDistinctFromExpectedAbsence() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let end = try currentBoundary()
        let presetA = settledDisabledCycle(token: tokenA)

        // 1. Uninitialized ledger fails peek() -> must NOT collapse into expected .absent (nil).
        let uninitialized = makeLedger()
        let uninitSpy = InstallerSpy()
        var txCalls = 0
        XCTAssertFalse(
            runEnable(
                ledger: uninitialized,
                confirmedEnd: end,
                expected: .absent,
                spy: uninitSpy,
                transactionOverride: { body in
                    txCalls += 1
                    return uninitialized.transaction(body)
                }
            )
        )
        XCTAssertEqual(txCalls, 0)
        XCTAssertEqual(uninitSpy.inventoryCalls, 0)
        XCTAssertFalse(uninitSpy.hadSideEffects)

        // 2. Transient peek errors (.unavailable and .busy) reject even for expected .absent.
        let ledger = try initializedLedger()
        for error in [FlintLedgerError.unavailable("injected-io"), FlintLedgerError.busy] {
            for expectation in [FlintInstagramEnableExpectation.absent, .disabledPreset(id: presetA.id)] {
                let spy = InstallerSpy()
                var reserveTxCalls = 0
                let ok = runEnable(
                    ledger: ledger,
                    confirmedEnd: end,
                    expected: expectation,
                    spy: spy,
                    peekOverride: { .failure(error) },
                    transactionOverride: { body in
                        reserveTxCalls += 1
                        return ledger.transaction(body)
                    }
                )
                XCTAssertFalse(ok)
                XCTAssertEqual(reserveTxCalls, 0)
                XCTAssertEqual(spy.inventoryCalls, 0)
                XCTAssertFalse(spy.hadSideEffects)
            }
        }

        // 3. Transient transaction errors during atomic reserve reject with zero installer side effects.
        for error in [FlintLedgerError.busy, FlintLedgerError.unavailable("disk-full")] {
            let freshSpy = InstallerSpy()
            let freshOk = runEnable(
                ledger: ledger,
                confirmedEnd: end,
                expected: .absent,
                spy: freshSpy,
                transactionOverride: { _ in .failure(error) }
            )
            XCTAssertFalse(freshOk)
            XCTAssertNil(try ledger.peek().get().instagram)
            XCTAssertFalse(freshSpy.hadSideEffects)

            _ = try ledger.transaction { $0.instagram = presetA }.get()
            let restoreSpy = InstallerSpy()
            let restoreOk = runEnable(
                ledger: ledger,
                confirmedEnd: end,
                expected: .disabledPreset(id: presetA.id),
                spy: restoreSpy,
                transactionOverride: { _ in .failure(error) }
            )
            XCTAssertFalse(restoreOk)
            XCTAssertEqual(try ledger.peek().get().instagram, presetA)
            XCTAssertFalse(restoreSpy.hadSideEffects)
            _ = try ledger.transaction { $0.instagram = nil }.get()
        }
    }

    func testProductionGuardPreservesDisabledPendingQueuedTokenAuthPassAndBoundarySafety() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let end = try currentBoundary()
        let baseDisabled = settledDisabledCycle(token: tokenA)

        // Direct production guard checks.
        XCTAssertTrue(FlintInstagram.matchesEnableExpectation(nil, expected: .absent, token: tokenA))
        XCTAssertFalse(FlintInstagram.matchesEnableExpectation(baseDisabled, expected: .absent, token: tokenA))
        XCTAssertTrue(FlintInstagram.matchesEnableExpectation(baseDisabled, expected: .disabledPreset(id: baseDisabled.id), token: tokenA))
        XCTAssertFalse(FlintInstagram.matchesEnableExpectation(nil, expected: .disabledPreset(id: baseDisabled.id), token: tokenA))
        XCTAssertFalse(FlintInstagram.matchesEnableExpectation(baseDisabled, expected: .disabledPreset(id: UUID()), token: tokenA))
        XCTAssertFalse(FlintInstagram.matchesEnableExpectation(baseDisabled, expected: .disabledPreset(id: baseDisabled.id), token: tokenB))

        // Unsettled disabled states must all reject before installer runs.
        var pendingCycle = baseDisabled
        pendingCycle.pending = true
        var queuedCycle = baseDisabled
        queuedCycle.disableAt = end
        var installingCycle = baseDisabled
        installingCycle.installing = true
        var retiredCycle = baseDisabled
        retiredCycle.retired = true
        var activeSameID = baseDisabled
        activeSameID.disabled = false

        for invalid in [pendingCycle, queuedCycle, installingCycle, retiredCycle, activeSameID] {
            XCTAssertFalse(FlintInstagram.matchesEnableExpectation(invalid, expected: .disabledPreset(id: invalid.id), token: tokenA))
            let ledger = try initializedLedger()
            _ = try ledger.transaction { $0.instagram = invalid }.get()
            let spy = InstallerSpy()
            XCTAssertFalse(runEnable(ledger: ledger, confirmedEnd: end, expected: .disabledPreset(id: invalid.id), spy: spy))
            XCTAssertEqual(try ledger.peek().get().instagram, invalid)
            XCTAssertEqual(spy.inventoryCalls, 0)
            XCTAssertFalse(spy.hadSideEffects)
        }

        // Authorization denied at entry or revoked before reserve rejects without installer side effects.
        let authLedger = try initializedLedger()
        let entryAuthSpy = InstallerSpy()
        XCTAssertFalse(runEnable(ledger: authLedger, confirmedEnd: end, expected: .absent, spy: entryAuthSpy, authorized: { false }))
        XCTAssertFalse(entryAuthSpy.hadSideEffects)

        var authChecks = 0
        let midAuthSpy = InstallerSpy()
        XCTAssertFalse(
            runEnable(
                ledger: authLedger,
                confirmedEnd: end,
                expected: .absent,
                spy: midAuthSpy,
                authorized: {
                    authChecks += 1
                    return authChecks == 1
                }
            )
        )
        XCTAssertNil(try authLedger.peek().get().instagram)
        XCTAssertFalse(midAuthSpy.hadSideEffects)

        // Emergency Pass unavailable/suspended gate blocks atomic reservation with zero side effects.
        let passUnavailableLedger = try initializedLedger()
        _ = try passUnavailableLedger.transaction { $0.pass.usage = .unknown }.get()
        let passUnavailableSpy = InstallerSpy()
        XCTAssertFalse(runEnable(ledger: passUnavailableLedger, confirmedEnd: end, expected: .absent, spy: passUnavailableSpy))
        XCTAssertNil(try passUnavailableLedger.peek().get().instagram)
        XCTAssertFalse(passUnavailableSpy.hadSideEffects)

        let passSuspendedLedger = try initializedLedger()
        let scope = FlintPassScope(
            revision: "rev-1",
            sessions: [],
            rules: [
                .init(
                    id: InstagramCycle.ruleID,
                    name: "Instagram",
                    kind: .instagram,
                    naturalStart: now.addingTimeInterval(-3600),
                    naturalEnd: end,
                    storeName: InstagramCycle.nightStore,
                    activityName: InstagramCycle.prefix + "night." + UUID().uuidString,
                    tier: .hardcore
                )
            ],
            stores: [InstagramCycle.nightStore]
        )
        let recovery = FlintPassRecovery(
            operationID: "op-pass-1",
            at: instant,
            scope: scope,
            carrierName: FlintEmergencyPassController.carrierPrefix + "test"
        )
        _ = try passSuspendedLedger.transaction { state in
            _ = try state.consumePass(operationID: recovery.operationID, hasActiveCommitment: true, at: instant).get()
            state.emergencyRecovery = recovery
            state.passLimitThresholds = [:]
            state.passSuppressedFocusOwners = []
        }.get()
        XCTAssertEqual(
            FlintPassRecoveryGate.evaluate(try passSuspendedLedger.peek().get(), at: instant),
            .suspended(until: now.addingTimeInterval(FlintProtectionConstants.passRecovery))
        )
        let passSuspendedSpy = InstallerSpy()
        XCTAssertFalse(runEnable(ledger: passSuspendedLedger, confirmedEnd: end, expected: .absent, spy: passSuspendedSpy))
        XCTAssertNil(try passSuspendedLedger.peek().get().instagram)
        XCTAssertFalse(passSuspendedSpy.hadSideEffects)

        // Boundary mismatch blocks atomic reservation with zero side effects.
        let boundaryLedger = try initializedLedger()
        let boundarySpy = InstallerSpy()
        XCTAssertFalse(
            runEnable(
                ledger: boundaryLedger,
                confirmedEnd: end.addingTimeInterval(86_400),
                expected: .absent,
                spy: boundarySpy
            )
        )
        XCTAssertNil(try boundaryLedger.peek().get().instagram)
        XCTAssertFalse(boundarySpy.hadSideEffects)
    }

    // MARK: - Recovery & Anti-Bypass Hardening Batch 1 (F1, F2, F8)

    func testF1_FailedReenableOfDisabledPresetNeverRevertsBeforeCandidateMonitorsAreVerifiedStopped() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let end = try currentBoundary()

        // (a) Monitor 7 (`reserve.1`) fails and `stop` fails (no-op) -> ledger MUST retain `candidate`
        // disabled with `pending = true` so subsequent reconcile drains all 6 leaked monitors before clearing `pending`.
        let noOpLedger = try initializedLedger()
        let previousA = settledDisabledCycle(token: tokenA)
        _ = try noOpLedger.transaction { $0.instagram = previousA }.get()

        let noOpSpy = InstallerSpy()
        noOpSpy.ensurePredicate = { !$0.name.hasSuffix(".reserve.1") }
        noOpSpy.stopShouldSucceed = false
        var ledgerDuringStop: InstagramCycle?
        noOpSpy.onStop = { _ in
            ledgerDuringStop = try? noOpLedger.peek().get().instagram
        }

        XCTAssertFalse(
            runEnable(
                ledger: noOpLedger,
                confirmedEnd: end,
                expected: .disabledPreset(id: previousA.id),
                spy: noOpSpy
            )
        )
        // Even before `stop` executes (simulating crash between finish(false) and stop), disk state
        // MUST already be `candidate` disabled + pending (never reverted to `previousA`).
        let duringStop = try XCTUnwrap(ledgerDuringStop)
        XCTAssertNotEqual(duringStop.id, previousA.id)
        XCTAssertEqual(duringStop.disabled, true)
        XCTAssertEqual(duringStop.pending, true)
        XCTAssertFalse(duringStop.installing)

        // After no-op stop, all 6 monitors remain in OS inventory and ledger MUST NOT have reverted to `previousA`.
        let persisted = try XCTUnwrap(noOpLedger.peek().get().instagram)
        XCTAssertEqual(persisted.id, duringStop.id)
        XCTAssertNotEqual(persisted.id, previousA.id)
        XCTAssertEqual(persisted.disabled, true)
        XCTAssertEqual(persisted.pending, true)
        XCTAssertFalse(persisted.installing)
        XCTAssertFalse(persisted.retired)
        XCTAssertEqual(noOpSpy.activities.count, 6)
        XCTAssertTrue(noOpSpy.activities.isSubset(of: persisted.owned),
                      "Every registered candidate monitor must remain in persisted.owned for cleanup")
        for leaked in noOpSpy.activities {
            XCTAssertTrue(persisted.admitsCallback(leaked))
        }
        XCTAssertFalse(
            FlintInstagram.matchesEnableExpectation(persisted, expected: .disabledPreset(id: persisted.id), token: tokenA),
            "Unsettled pending cleanup must block re-enable until monitors drain"
        )
        XCTAssertEqual(noOpSpy.reconcileCalls, 1)

        // Simulate subsequent reconcile teardown draining all candidate.owned monitors before clearing pending = false.
        let drained = noOpSpy.activities.intersection(persisted.owned)
        XCTAssertEqual(drained.count, 6)
        noOpSpy.activities.subtract(drained)
        XCTAssertTrue(persisted.owned.isDisjoint(with: noOpSpy.activities))
        XCTAssertTrue(noOpSpy.activities.isEmpty)

        // (b) Partial stop failure (some candidate monitors remain in OS inventory) also retains `candidate` pending.
        let partialLedger = try initializedLedger()
        let previousB = settledDisabledCycle(token: tokenA)
        _ = try partialLedger.transaction { $0.instagram = previousB }.get()
        let partialSpy = InstallerSpy()
        partialSpy.ensurePredicate = { !$0.name.hasSuffix(".reserve.1") }
        partialSpy.onStop = { names in
            if let linger = names.first {
                partialSpy.failedStops = [linger]
            }
        }
        XCTAssertFalse(
            runEnable(
                ledger: partialLedger,
                confirmedEnd: end,
                expected: .disabledPreset(id: previousB.id),
                spy: partialSpy
            )
        )
        let partialAfter = try XCTUnwrap(partialLedger.peek().get().instagram)
        XCTAssertNotEqual(partialAfter.id, previousB.id)
        XCTAssertEqual(partialAfter.disabled, true)
        XCTAssertEqual(partialAfter.pending, true)
        XCTAssertEqual(partialSpy.activities.count, 1)
        XCTAssertTrue(partialSpy.activities.isSubset(of: partialAfter.owned))
    }

    func testF2_SuccessfulEnableStaysPendingUntilVerifiedReconcileAndSurfacesReconcileFailure() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        // Run inside the 22:30-11:00 night block (23:00 local).
        now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 23, minute: 0))!
        let end = try currentBoundary()
        let token: ApplicationToken = try fictionalRuleToken("instagram-f2-night")
        let encoded = try JSONEncoder().encode(token)

        let suite = "FlintInstagramF2Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        XCTAssertTrue(store.saveRules([]))
        XCTAssertTrue(store.saveLimits([]))
        XCTAssertTrue(FlintOpenLimitRule.saveAll([], to: defaults))
        defer { defaults.removePersistentDomain(forName: suite) }

        // (a) Before reconcile completes (or when reconcile fails), `pending == true`, `status()` reports
        // incomplete monitoring, `FlintProtectionStatus` marks `armed == false` / `.degraded`, and `enable()` returns `false`.
        let failingLedger = try initializedLedger()
        let failingSpy = InstallerSpy()
        failingSpy.reconcileShouldSucceed = false
        var stateBeforeReconcile: FlintLedgerState?
        failingSpy.onReconcile = {
            stateBeforeReconcile = try? failingLedger.peek().get()
        }

        let failedEnable = runEnable(
            ledger: failingLedger,
            token: encoded,
            confirmedEnd: end,
            expected: .absent,
            spy: failingSpy
        )
        XCTAssertFalse(failedEnable, "enable() must not discard a failed reconcile() result")
        XCTAssertEqual(failingSpy.reconcileCalls, 1)

        let unverifiedState = try XCTUnwrap(stateBeforeReconcile)
        let unverifiedCycle = try XCTUnwrap(unverifiedState.instagram)
        XCTAssertFalse(unverifiedCycle.installing)
        XCTAssertEqual(unverifiedCycle.pending, true, "finish(true) must commit pending = true until reconcile verifies")

        let unverifiedStatus = FlintInstagram.status(
            checked: true,
            authorized: true,
            state: unverifiedState,
            now: instant,
            calendar: calendar
        )
        XCTAssertTrue(unverifiedStatus.message.contains("Monitoring is incomplete"),
                      "Unverified post-finish preset must not claim block scheduled, got: \(unverifiedStatus.message)")

        let required = InstagramRegistration(unverifiedCycle, calendar: calendar, now: now).required
        var statusState = unverifiedState
        statusState.version = 2
        statusState.sessionAuthority = nil
        statusState.sessionAuthorityVersion = nil
        let unverifiedEnv = FlintProtectionStatus.ObservationEnvironment(
            authorized: { true },
            registeredActivities: { required },
            clock: clock,
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            loadArmingHealth: { store.loadArmingHealth() },
            loadLedgerState: { statusState }
        )
        let unverifiedInputs = FlintProtectionStatus.currentInputs(
            now: now, defaults: defaults, quotaCalendar: calendar, environment: unverifiedEnv
        )
        let unverifiedRule = try XCTUnwrap(unverifiedInputs.rules.first { $0.id == InstagramCycle.ruleID })
        XCTAssertFalse(unverifiedRule.armed, "Unverified pending preset must report armed == false")
        let unverifiedSnapshot = FlintProtectionStatusBuilder.make(unverifiedInputs)
        XCTAssertEqual(unverifiedSnapshot.state, .degraded)
        XCTAssertEqual(unverifiedSnapshot.causes.first { $0.id == InstagramCycle.ruleID }?.enforcing, false)

        // (b) `commitRegistration` must keep `pending == true` while reservation slots remain observed,
        // clearing `pending = false` only once `pruneAbsent` observes reservations gone.
        var reservingCycle = unverifiedCycle
        let regPlan = InstagramRegistration(reservingCycle, calendar: calendar, now: now)
        let baseline = Set(regPlan.meters.map(\.name)).union([regPlan.night.name, regPlan.daytime.name])
        let regResult = InstagramRegistration.Result(
            night: true, meter: true, wake: true, ready: true, keep: baseline, canRetire: true
        )
        reservingCycle.commitRegistration(regResult, plan: regPlan, observed: baseline.union(reservingCycle.reservations))
        XCTAssertEqual(reservingCycle.pending, true, "pending must stay true while reservation slots remain live")
        reservingCycle.pruneAbsent(from: baseline)
        XCTAssertEqual(reservingCycle.pending, false)
        XCTAssertNil(reservingCycle.cleanup)

        // (c) Once reconcile verifies and clears `pending = false`, `enable()` returns `true` and status reports armed/protected.
        let verifiedLedger = try initializedLedger()
        let verifiedSpy = InstallerSpy()
        verifiedSpy.reconcileShouldSucceed = true
        verifiedSpy.onReconcile = {
            _ = verifiedLedger.transaction { state in
                state.instagram?.pending = false
            }
        }
        XCTAssertTrue(
            runEnable(
                ledger: verifiedLedger,
                token: encoded,
                confirmedEnd: end,
                expected: .absent,
                spy: verifiedSpy
            )
        )
        let verifiedState = try verifiedLedger.peek().get()
        XCTAssertEqual(verifiedState.instagram?.pending, false)
        let verifiedStatus = FlintInstagram.status(
            checked: true,
            authorized: true,
            state: verifiedState,
            now: instant,
            calendar: calendar
        )
        XCTAssertTrue(verifiedStatus.message.contains("Block scheduled until"),
                      "Verified night preset should report scheduled block, got: \(verifiedStatus.message)")
    }

    func testF8_AdvanceStateImmediatelyRetiresDeadInstallerOnConfirmedRebootWithBackwardWallShift() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        let startWall = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 15, minute: 0))!
        let startInstant = FlintLedgerInstant(wall: startWall, monotonic: 5_000, bootID: "boot-f8-1")

        // (a) Fresh setup (`restoringDisabledPreset == nil`) + confirmed reboot + 1h backward wall shift.
        var freshState = FlintLedgerState(initializedAt: startWall)
        freshState.instagram = InstagramCycle(token: tokenA, now: startInstant, calendar: calendar)
        XCTAssertEqual(freshState.instagram?.installing, true)

        let rebootBackWall = FlintLedgerInstant(
            wall: startWall.addingTimeInterval(-3_600),
            monotonic: 30,
            bootID: "boot-f8-2"
        )
        FlintInstagram.advanceState(
            &freshState,
            now: rebootBackWall,
            calendar: calendar,
            consent: .init()
        )
        XCTAssertEqual(freshState.instagram?.installing, false, "Confirmed reboot must immediately retire dead installer")
        XCTAssertEqual(freshState.instagram?.retired, true)
        XCTAssertEqual(freshState.instagram?.pending, true)

        // (b) Disabled preset re-enable (`restoringDisabledPreset == true`) + confirmed reboot + backward wall shift.
        var restoreState = FlintLedgerState(initializedAt: startWall)
        var restoreCycle = InstagramCycle(token: tokenA, now: startInstant, calendar: calendar)
        restoreCycle.restoringDisabledPreset = true
        restoreState.instagram = restoreCycle

        FlintInstagram.advanceState(
            &restoreState,
            now: rebootBackWall,
            calendar: calendar,
            consent: .init()
        )
        XCTAssertEqual(restoreState.instagram?.installing, false)
        XCTAssertEqual(restoreState.instagram?.disabled, true)
        XCTAssertEqual(restoreState.instagram?.retired, false)
        XCTAssertNil(restoreState.instagram?.restoringDisabledPreset)
        XCTAssertEqual(restoreState.instagram?.pending, true)

        // (c) iOS 27 `boottime:` fallback: same-boot wall shift with monotonic +30s (< 120s) must NOT kill live installer,
        // while a genuine reboot (`monotonic` drops from 5000 -> 20 with backward wall shift) MUST retire it immediately.
        let boottimeStart = FlintLedgerInstant(wall: startWall, monotonic: 5_000, bootID: "boottime:1700000000")
        var boottimeState = FlintLedgerState(initializedAt: startWall)
        boottimeState.instagram = InstagramCycle(token: tokenA, now: boottimeStart, calendar: calendar)

        let sameBootWallShift = FlintLedgerInstant(
            wall: startWall.addingTimeInterval(-3_600),
            monotonic: 5_030,
            bootID: "boottime:1699996400"
        )
        FlintInstagram.advanceState(&boottimeState, now: sameBootWallShift, calendar: calendar, consent: .init())
        XCTAssertEqual(boottimeState.instagram?.installing, true, "Same-boot installer under 120s must stay alive")

        let boottimeReboot = FlintLedgerInstant(
            wall: startWall.addingTimeInterval(-3_600),
            monotonic: 20,
            bootID: "boottime:1699999000"
        )
        FlintInstagram.advanceState(&boottimeState, now: boottimeReboot, calendar: calendar, consent: .init())
        XCTAssertEqual(boottimeState.instagram?.installing, false, "Confirmed boottime reboot must immediately retire installer")
        XCTAssertEqual(boottimeState.instagram?.retired, true)
    }
}
#endif
