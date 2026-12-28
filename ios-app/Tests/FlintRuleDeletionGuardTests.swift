import XCTest
import DeviceActivity
import FamilyControls
@testable import FlintCore

final class FlintRuleDeletionGuardTests: XCTestCase {
    private typealias Snapshot = FlintRuleDeletionGuard.Snapshot

    func testCrossDomainUnspentOpenLimitVetoesMixedBatchAndNilProposal() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var draft = h.schedule(tier: .easy); draft.enabled = false
        let old = h.install(draft)
        h.install(FlintOpenLimitRule(id: "daily", name: "Daily", opensAllowed: 10,
            protection: .init(timeZoneID: "UTC")))
        let controller = FlintSchedulesController(environment: h.environment)
        var other = draft; other.id = "other"
        guard case let .deletionBlocked(items, _, _) = controller.applyBatch([other], deleting: [old]) else { return XCTFail() }
        XCTAssertEqual(items.map(\.name), ["Daily"])
        let nilEdit = FlintRuleArbiter.Mutation<FlintScheduleRule>(id: old.id, proposed: nil,
            action: .edit, expectedRevision: old.revision)
        guard case .deletionBlocked = FlintRuleArbiter(environment: h.environment).mutate([nilEdit],
            confirmation: nil) else { return XCTFail() }
        XCTAssertEqual(h.load(FlintScheduleRule.self), [old])
        XCTAssertTrue(h.center.stops.isEmpty)
        XCTAssertTrue(try h.ledger.peek().get().harder.isEmpty)
    }

    func testDelayedStartDuringAcceptanceWinsBeforePublication() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var draft = h.schedule(tier: .easy); draft.enabled = false
        let old = h.install(draft)
        var injectDuringCommit = false
        var env = h.environment
        env.acceptSave = {
            guard injectDuringCommit else { return true }
            let block = FlintDelayedBlock(scopeName: "Later", selectionData: Data(), graceMinutes: 2,
                blockMinutes: 5, now: .init(clock: h.clock), calendar: h.clock.calendar())
            return (try? h.ledger.transaction { $0.delayedBlock = block; return true }.get()) == true
        }
        let arbiter = FlintRuleArbiter(environment: env)
        guard case let .confirmationRequired(ticket, _) = arbiter.delete(FlintScheduleRule.self,
            id: old.id, revision: old.revision, confirmation: nil) else { return XCTFail() }
        injectDuringCommit = true
        guard case let .deletionBlocked(items, end, _) = arbiter.delete(FlintScheduleRule.self,
            id: old.id, revision: old.revision, confirmation: ticket) else { return XCTFail() }
        XCTAssertEqual(items.map(\.phase), ["Grace period"])
        XCTAssertEqual(end, h.now.addingTimeInterval(420))
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [old.id])
    }

    func testAnUnconfirmedDelayedReleaseCannotAuthorizeDeletion() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var state = try h.ledger.read().get()
        var block = FlintDelayedBlock(scopeName: "Reading", selectionData: Data(), graceMinutes: 0,
                                      blockMinutes: 5, now: .init(clock: h.clock), calendar: h.clock.calendar())
        h.advance(300)
        state.delayedBlock = block
        XCTAssertTrue(Snapshot().project(state, at: .init(clock: h.clock), calendar: h.clock.calendar()).isUnavailable)
        h.advance(1)
        block.advance(at: .init(clock: h.clock), calendar: h.clock.calendar())
        state.delayedBlock = block
        XCTAssertTrue(Snapshot().project(state, at: .init(clock: h.clock), calendar: h.clock.calendar()).isUnavailable)
        state.delayedBlock?.needsRepair = false
        XCTAssertTrue(Snapshot().project(state, at: .init(clock: h.clock), calendar: h.clock.calendar()).isAllowed)
    }

    func testEasyIndefiniteAndPlannedRestAreCommitments() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let state = try h.ledger.read().get()
        let indefinite = FlintActiveSession(name: "Focus", startedAt: h.now, endsAt: nil,
            breakLevel: .easy, monitorName: "focus")
        let input = Snapshot(session: indefinite, present: true)
        guard case .blocked(_, nil, true) = input.project(state, at: .init(clock: h.clock),
            calendar: h.clock.calendar()) else { return XCTFail() }
        let plan = FlintPomodoroPlan.standard
        let session = FlintActiveSession(name: "Chain", startedAt: h.now, endsAt: h.now.addingTimeInterval(plan.totalDuration),
            breakLevel: .easy, monitorName: "chain", monotonicStart: h.monotonic, bootSessionID: h.boot, pomodoro: plan)
        h.advance(25 * 60)
        let rest = Snapshot(session: session, present: true)
        guard case let .blocked(items, end, false) = rest.project(state, at: .init(clock: h.clock),
            calendar: h.clock.calendar()) else { return XCTFail() }
        XCTAssertEqual(items.map(\.phase), ["Planned rest"])
        XCTAssertEqual(end, session.endsAt)
        h.boot = "changed"
        XCTAssertTrue(rest.project(state, at: .init(clock: h.clock), calendar: h.clock.calendar()).isUnavailable)
    }

    func testIndependentMeterCooldownExpiryAndDisabledInstagram() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var state = try h.ledger.read().get()
        var rule = FlintUsageCooldownRule(name: "Meter", selectionData: Data(), usageMinutes: 1,
            cooldownMinutes: 3, now: .init(clock: h.clock))
        state.usageCooldowns = .init(rules: [rule])
        func read() -> FlintDeletionGuardState {
            Snapshot().project(state, at: .init(clock: h.clock), calendar: h.clock.calendar())
        }
        XCTAssertTrue(read().isAllowed)
        h.advance(60)
        rule.advance(at: .init(clock: h.clock), calendar: h.clock.calendar(),
            activity: rule.meterActivity, event: rule.thresholdEvent)
        state.usageCooldowns = .init(rules: [rule])
        XCTAssertTrue(read().isBlocked)
        h.advance(180)
        XCTAssertTrue(read().isAllowed)
        var cycle = InstagramCycle(token: Data([1]), now: .init(clock: h.clock), calendar: h.clock.calendar())
        cycle.installing = false
        state.instagram = cycle
        XCTAssertTrue(read().isBlocked)
        cycle.disableAt = InstagramCycle.occurrence(h.now, calendar: h.clock.calendar())?.end
        cycle.disableAnchor = .init(clock: h.clock)
        h.advance(to: try XCTUnwrap(cycle.disableAt))
        cycle.advance(.init(clock: h.clock), calendar: h.clock.calendar())
        state.instagram = cycle
        XCTAssertEqual(cycle.disabled, true)
        XCTAssertFalse(cycle.retired)
        XCTAssertTrue(read().isAllowed)
    }

    func testGroupCorruptionStaleRevisionAndProtectedReference() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let first = FlintAppGroupsController(environment: h.environment)
        let second = FlintAppGroupsController(environment: h.environment)
        XCTAssertEqual(first.loadGroupsIfAvailable(), [])
        let draft = FlintAppGroup(name: "Saved", selection: FamilyActivitySelection())
        var saved = try XCTUnwrap(first.saveGroup(draft).get().first)
        XCTAssertEqual(second.loadGroupsIfAvailable(), [saved])
        saved.name = "Changed"
        _ = try first.saveGroup(saved).get()
        XCTAssertEqual(second.deleteGroup(id: saved.id), .failure(.staleState))
        FlintFocusFilterConfig(appGroupID: saved.id).save(to: h.defaults)
        guard case .failure(.protectedGroup) = first.deleteGroup(id: saved.id) else { return XCTFail() }
        h.defaults.set(Data("broken".utf8), forKey: "flint.appGroups")
        XCTAssertNil(first.loadGroupsIfAvailable())
        XCTAssertEqual(first.deleteGroup(id: saved.id), .failure(.unavailable))
    }

    func testDelayedGraceNeedsExactPaddedWarningAndDatedEnd() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let instant = FlintLedgerInstant(clock: h.clock)
        var state = try h.ledger.read().get()
        var block = FlintDelayedBlock(scopeName: "Grace", selectionData: Data(), graceMinutes: 2,
            blockMinutes: 5, now: instant, calendar: h.clock.calendar())
        block.allFiniteGuard = UUID()
        state.delayedBlock = block
        let spec = try XCTUnwrap(FlintUsageCooldownRegistration.delayedBlockSpec(for: block, at: instant))
        let real = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: h.clock.calendar())
        let wrong = DeviceActivitySchedule(intervalStart: real.intervalStart, intervalEnd: real.intervalEnd, repeats: false)
        func decision(_ wake: DeviceActivitySchedule) -> FlintRemovalGuard.Decision {
            let owners = FlintRemovalGuardInventory.independentOwners(state, schedules: [block.activityName: wake], clock: h.clock)
            return FlintRemovalGuard.decide(owners: owners, clock: h.clock)
        }
        XCTAssertEqual(decision(wrong), .release)
        XCTAssertEqual(decision(real), .deny)
        h.advance(120)
        XCTAssertEqual(decision(real), .deny)
        h.advance(300)
        XCTAssertEqual(decision(real), .release)
    }

    func testExpiredInterruptedStartTombstoneAllowsDeletionWhileNonIdleAndCorruptReject() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var draft = h.schedule(tier: .easy); draft.enabled = false
        let old = h.install(draft)
        let interrupted = FlintActiveSession(
            id: "interrupted-start", name: "Focus", startedAt: h.now,
            endsAt: h.now.addingTimeInterval(300), breakLevel: .hardcore,
            monitorName: "flint.session.interrupted",
            monotonicStart: h.monotonic, bootSessionID: h.boot
        )
        // Non-idle installing generation must fail closed as .unavailable.
        try h.ledger.transaction { state in
            try state.sessionAuthority?.install(
                interrupted, selection: Data(), source: .manual,
                operationID: "op-interrupted", fingerprint: "fp-interrupted",
                expectedRevision: nil, at: .init(clock: h.clock)
            )
        }.get()
        XCTAssertEqual(FlintRuleDeletionGuard.locked(h.environment), .unavailable)

        // Terminating the expired unapplied installing generation writes a matching tombstone
        // while keeping latest.phase == .installing; deletion must now be allowed.
        h.advance(360)
        try h.ledger.transaction { state in
            _ = try state.sessionAuthority?.terminate(
                interrupted, outcome: .unconfirmed, route: "start_expired_unapplied", at: h.now
            )
        }.get()
        let authority = try XCTUnwrap(h.ledger.peek().get().sessionAuthority)
        XCTAssertEqual(authority.latest?.phase, .installing)
        XCTAssertTrue(authority.provesIdle)
        XCTAssertTrue(authority.isValid)
        XCTAssertEqual(FlintRuleDeletionGuard.locked(h.environment), .allowed)

        let arbiter = FlintRuleArbiter(environment: h.environment)
        guard case let .confirmationRequired(ticket, _) = arbiter.delete(
            FlintScheduleRule.self, id: old.id, revision: old.revision, confirmation: nil
        ) else { return XCTFail("Expected confirmation required") }
        XCTAssertEqual(arbiter.delete(FlintScheduleRule.self, id: old.id, revision: old.revision, confirmation: ticket), .applied)
        XCTAssertTrue(h.load(FlintScheduleRule.self).isEmpty)

        // Corrupt authority (invalid tombstone revision) must still fail closed.
        var corruptState = try h.ledger.peek().get()
        corruptState.sessionAuthority?.tombstone?.generationRevision = 999
        XCTAssertEqual(
            Snapshot().project(corruptState, at: .init(clock: h.clock), calendar: h.clock.calendar()),
            .unavailable
        )
    }

    func testDeletionGuardSamplesTimeInsideLedgerTransactionUnderContention() throws {
        final class ContentionClock {
            private let lock = NSLock()
            private var now: Date
            private var monotonic: TimeInterval
            private var nowReads = 0
            private var signalAtRead: Int?
            private var onSignal: (() -> Void)?
            let boot: String

            init(now: Date, monotonic: TimeInterval, boot: String) {
                self.now = now; self.monotonic = monotonic; self.boot = boot
            }

            func reset(now: Date, monotonic: TimeInterval, signalAtRead: Int, onSignal: @escaping () -> Void) {
                lock.lock(); defer { lock.unlock() }
                self.now = now; self.monotonic = monotonic; self.nowReads = 0
                self.signalAtRead = signalAtRead; self.onSignal = onSignal
            }

            func advance(_ seconds: TimeInterval) {
                lock.lock(); defer { lock.unlock() }
                now = now.addingTimeInterval(seconds)
                monotonic += seconds
            }

            var flintClock: FlintClock {
                FlintClock(
                    now: {
                        self.lock.lock()
                        self.nowReads += 1
                        let count = self.nowReads
                        let current = self.now
                        let callback = (self.signalAtRead == count) ? self.onSignal : nil
                        self.lock.unlock()
                        callback?()
                        return current
                    },
                    monotonic: {
                        self.lock.lock(); defer { self.lock.unlock() }
                        return self.monotonic
                    },
                    bootSessionID: { self.boot },
                    calendar: {
                        var cal = Calendar(identifier: .gregorian)
                        cal.timeZone = TimeZone(secondsFromGMT: 0)!
                        return cal
                    }
                )
            }
        }

        let h = try RuleHarness(); defer { h.clean() }
        let t0 = h.now
        let m0 = h.monotonic
        let sharedClock = ContentionClock(now: t0, monotonic: m0, boot: h.boot)

        // Upcoming schedule starts 10s after t0: idle at t0, active at t0 + 15s.
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        var upcoming = h.schedule(tier: .easy)
        upcoming.id = "upcoming"
        upcoming.name = "Upcoming Block"
        upcoming.oneShot = .init(start: t0.addingTimeInterval(10), end: t0.addingTimeInterval(910))
        upcoming.protection?.occurrence = nil
        FlintRuleOccurrenceClock.observe(&upcoming, clock: h.clock)
        h.center.held[.init(upcoming.activityName)] = upcoming.registration()

        var idleTarget = h.schedule(tier: .easy)
        idleTarget.id = "idle-target"
        idleTarget.name = "Idle Target"
        idleTarget.enabled = false
        FlintRuleOccurrenceClock.observe(&idleTarget, clock: h.clock)

        XCTAssertTrue(FlintDesiredRules.save([upcoming, idleTarget], key: .schedules, to: h.defaults))

        var env = h.environment
        env.clock = sharedClock.flintClock

        // 1. FlintRuleDeletionGuard.locked must sample time inside ledger.transaction, catching upcoming start.
        do {
            let lockHeld = DispatchSemaphore(value: 0)
            let snapshotLoaded = DispatchSemaphore(value: 0)
            let bgDone = DispatchSemaphore(value: 0)
            sharedClock.reset(now: t0, monotonic: m0, signalAtRead: 3) { snapshotLoaded.signal() }

            DispatchQueue.global(qos: .userInitiated).async {
                _ = h.ledger.transaction { _ in
                    lockHeld.signal()
                    _ = snapshotLoaded.wait(timeout: .now() + 5)
                    Thread.sleep(forTimeInterval: 0.05)
                    sharedClock.advance(15)
                }
                bgDone.signal()
            }

            XCTAssertEqual(lockHeld.wait(timeout: .now() + 5), .success)
            let result = FlintRuleDeletionGuard.locked(env, publishing: .schedules([upcoming], nil))
            XCTAssertEqual(bgDone.wait(timeout: .now() + 5), .success)
            guard case let .blocked(items, _, _) = result else {
                return XCTFail("Expected schedule starting during ledger contention to veto deletion, got \(result)")
            }
            XCTAssertEqual(items.map(\.name), ["Upcoming Block"])
            XCTAssertEqual(Set(h.load(FlintScheduleRule.self).map(\.id)), Set([upcoming.id, idleTarget.id]))
        }

        // 2. FlintUsageCooldownController.deleteRule must also sample time inside ledger.transaction.
        do {
            let cooldownRule = FlintUsageCooldownRule(
                name: "Idle Cooldown", selectionData: Data(), usageMinutes: 15,
                cooldownMinutes: 10, now: .init(wall: t0, monotonic: m0, bootID: h.boot)
            )
            try h.ledger.transaction { state in
                state.usageCooldowns = .init(rules: [cooldownRule])
            }.get()

            let usageEnv = FlintUsageEngineEnvironment(
                ledger: { h.ledger },
                clock: sharedClock.flintClock,
                rulesEnvironment: env,
                isAuthorizedForSetup: { true },
                isAuthorizedForEnforcement: { true },
                registeredActivities: { [] },
                hasMonitorEvent: { _, _ in false },
                ensureMonitor: { _, _ in true },
                stopMonitors: { _ in },
                applyShield: { _, _ in true },
                publishStatus: {},
                recordHealth: { _, _ in }
            )
            let controller = FlintUsageCooldownController(environment: usageEnv)

            let lockHeld = DispatchSemaphore(value: 0)
            let snapshotLoaded = DispatchSemaphore(value: 0)
            let bgDone = DispatchSemaphore(value: 0)
            sharedClock.reset(now: t0, monotonic: m0, signalAtRead: 3) { snapshotLoaded.signal() }

            DispatchQueue.global(qos: .userInitiated).async {
                _ = h.ledger.transaction { _ in
                    lockHeld.signal()
                    _ = snapshotLoaded.wait(timeout: .now() + 5)
                    Thread.sleep(forTimeInterval: 0.05)
                    sharedClock.advance(15)
                }
                bgDone.signal()
            }

            XCTAssertEqual(lockHeld.wait(timeout: .now() + 5), .success)
            let deleteResult = controller.deleteRule(id: cooldownRule.id)
            XCTAssertEqual(bgDone.wait(timeout: .now() + 5), .success)
            guard case let .failure(.deletionBlocked(items, _, _)) = deleteResult else {
                return XCTFail("Expected schedule starting during ledger contention to veto cooldown deletion, got \(deleteResult)")
            }
            XCTAssertEqual(items.map(\.name), ["Upcoming Block"])
            XCTAssertEqual(try h.ledger.peek().get().usageCooldowns?.rules.map(\.id), [cooldownRule.id])
        }
    }
}
