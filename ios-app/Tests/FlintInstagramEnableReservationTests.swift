import XCTest
@testable import FlintCore

#if canImport(DeviceActivity) && canImport(FamilyControls) && canImport(ManagedSettings)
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
        var consentID: UUID? = UUID()

        func inventory() -> Set<String> {
            inventoryCalls += 1
            return activities
        }

        func ensure(_ monitor: InstagramRegistration.Monitor) -> Bool {
            ensureCalls += 1
            guard ensureShouldSucceed else { return false }
            activities.insert(monitor.name)
            return true
        }

        func stop(_ names: Set<String>) {
            stopCalls.append(names)
            activities.subtract(names)
        }

        func reconcile() {
            reconcileCalls += 1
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
}
#endif
