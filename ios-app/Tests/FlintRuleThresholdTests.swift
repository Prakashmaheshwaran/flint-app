import XCTest
import FamilyControls
@testable import FlintCore

final class FlintRuleThresholdTests: XCTestCase {
    func testSavedQuotaZoneControlsMarkAcrossDisplayMidnightAndSavedMidnight() throws {
        for zone in ["UTC", "America/New_York"] {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T23:45:00Z")!
            let rule = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
                protection: .init(timeZoneID: zone)))
            FlintLimitThresholds.markReached(rule, at: h.now, in: h.defaults, clock: h.clock)
            h.advance(1800)
            var display = Calendar(identifier: .gregorian)
            display.timeZone = TimeZone(identifier: zone == "UTC" ? "America/Los_Angeles" : "UTC")!
            XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, calendar: display, in: h.defaults, clock: h.clock),
                zone == "UTC" ? [:] : [rule.id: true], "saved zone controls the period, not the display calendar")
        }
    }

    func testMarkDoesNotCrossNativeRevisionOrChangedSelectionEvenAtSameQuota() throws {
        for changeRevision in [true, false] {
            let h = try RuleHarness(); defer { h.clean() }
            var rule = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
                protection: .init(timeZoneID: "UTC")))
            FlintLimitThresholds.markReached(rule, at: h.now, in: h.defaults, clock: h.clock)
            XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [rule.id: true])
            if changeRevision { rule.protection?.revision = 2; rule.protection?.activityRevision = 2 }
            else { rule.selection.applicationTokens = [try fictionalRuleToken("new-threshold-target")] }
            XCTAssertTrue(FlintDesiredRules.save([rule], key: .limits, to: h.defaults))
            XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [:])
        }
    }

    func testRenameAndFutureOnlyQueuePreserveCurrentObservation() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let old = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")))
        FlintLimitThresholds.markReached(old, at: h.now, in: h.defaults, clock: h.clock)
        let arbiter = FlintRuleArbiter(environment: h.environment)
        var renamed = old; renamed.name = "Renamed"
        XCTAssertEqual(arbiter.upsert(renamed), .applied)
        var future = try XCTUnwrap(h.load(FlintLimitRule.self).first); future.thresholdMinutes = 60
        guard case let .deferRequired(ticket, end) = arbiter.upsert(future) else { return XCTFail() }
        XCTAssertEqual(arbiter.upsert(future, confirmation: ticket), .queued(until: end))
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [old.id: true])
        let current = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        FlintLimitThresholds.prune(keeping: [current], in: h.defaults)
        XCTAssertTrue(FlintLimitThresholds.hasReached(current, at: h.now, in: h.defaults, clock: h.clock))
    }

    func testSameIDRecreationCannotInheritObservation() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let old = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
            protection: .init(timeZoneID: "UTC")))
        FlintLimitThresholds.markReached(old, at: h.now, in: h.defaults, clock: h.clock)
        let arbiter = FlintRuleArbiter(environment: h.environment)
        guard case .deletionBlocked = arbiter.delete(FlintLimitRule.self, id: old.id,
            revision: old.revision, confirmation: nil) else { return XCTFail() }
        guard case let .confirmationRequired(off, _) = arbiter.setEnabled(FlintLimitRule.self,
            id: old.id, enabled: false, revision: old.revision, confirmation: nil) else { return XCTFail() }
        XCTAssertEqual(arbiter.setEnabled(FlintLimitRule.self, id: old.id, enabled: false,
            revision: old.revision, confirmation: off), .applied)
        let rev = try XCTUnwrap(h.load(FlintLimitRule.self).first).revision
        guard case let .confirmationRequired(ticket, _) = arbiter.delete(FlintLimitRule.self,
            id: old.id, revision: rev, confirmation: nil) else { return XCTFail() }
        XCTAssertEqual(arbiter.delete(FlintLimitRule.self, id: old.id, revision: rev, confirmation: ticket), .applied)
        XCTAssertEqual(arbiter.upsert(old, creating: true), .applied)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [:])
    }

    func testLegacyUnboundAndCorruptMarksRemainUnknownAndPreserveBytes() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let rule = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
            protection: .init(timeZoneID: "UTC")))
        h.defaults.set([rule.id: h.now.timeIntervalSince1970], forKey: FlintLimitThresholds.key)
        h.defaults.set([rule.id: 30], forKey: FlintLimitThresholds.thresholdKey)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [:])
        let corrupt = Data("{unreadable".utf8)
        h.defaults.set(corrupt, forKey: FlintLimitThresholds.observationKey)
        FlintLimitThresholds.markReached(rule, at: h.now, in: h.defaults, clock: h.clock)
        FlintLimitThresholds.clear(rule.id, in: h.defaults)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [:])
        XCTAssertEqual(h.defaults.data(forKey: FlintLimitThresholds.observationKey), corrupt)
    }

    func testValidatedThresholdCallbackMarksAndNewPeriodStartClears() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let rule = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
            protection: .init(timeZoneID: "UTC")))
        var env = h.environment
        env.markLimitThreshold = { FlintLimitThresholds.markReached($0, at: $1, in: h.defaults, clock: h.clock) }
        env.clearLimitThreshold = { FlintLimitThresholds.clear($0, in: h.defaults) }
        let monitor = FlintRuleMonitor(environment: env)
        _ = monitor.handle(.threshold(rule.eventName), activity: "flint.limit.other.r1")
        _ = monitor.handle(.threshold("flint.limitEvent.time.r99"), activity: rule.activityName)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [:])
        _ = monitor.handle(.threshold(rule.eventName), activity: rule.activityName)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [rule.id: true])
        h.advance(to: try XCTUnwrap(rule.protection?.occurrence?.end))
        _ = monitor.handle(.start, activity: rule.activityName)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [:])
        XCTAssertEqual(h.cleared, [rule.storeName])
    }

    func testFailedNewPeriodSaveCannotResetBudgetOrShield() throws {
        for thresholdFirst in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            let rule = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
                protection: .init(timeZoneID: "UTC")))
            let source = h.defaults.data(forKey: FlintRuleStoreKey.limits.rawValue)
            h.advance(to: try XCTUnwrap(rule.protection?.occurrence?.end)); h.saveAllowed = false
            _ = FlintRuleMonitor(environment: h.environment).handle(
                thresholdFirst ? .threshold(rule.eventName) : .start, activity: rule.activityName)
            XCTAssertTrue(h.cleared.isEmpty)
            XCTAssertEqual(h.appliedLimits.count, thresholdFirst ? 1 : 0,
                "a validated threshold still adds its shield when the period freeze cannot be saved")
            XCTAssertEqual(h.defaults.data(forKey: FlintRuleStoreKey.limits.rawValue), source)
            XCTAssertNotNil(h.reports["limits"]?.failures.first)
        }
    }

    func testThresholdBeforeStartAndDelayedOldEndCannotResetNewPeriodR21PC64PC66() throws {
        for endFirst in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            let rule = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
                protection: .init(timeZoneID: "UTC")))
            h.advance(to: try XCTUnwrap(rule.protection?.occurrence?.end).addingTimeInterval(60))
            var env = h.environment
            env.markLimitThreshold = { FlintLimitThresholds.markReached($0, at: $1, in: h.defaults, clock: h.clock) }
            env.clearLimitThreshold = { FlintLimitThresholds.clear($0, in: h.defaults) }
            let monitor = FlintRuleMonitor(environment: env)
            _ = monitor.handle(.threshold(rule.eventName), activity: rule.activityName)
            let current = try XCTUnwrap(h.load(FlintLimitRule.self).first)
            XCTAssertEqual(current.protection?.occurrence, current.templateOccurrence(at: h.now))
            _ = monitor.handle(endFirst ? .end : .start, activity: rule.activityName)
            _ = monitor.handle(endFirst ? .start : .end, activity: rule.activityName)
            XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [rule.id: true])
            XCTAssertEqual(h.appliedLimits.count, 1)
            XCTAssertTrue(h.cleared.isEmpty, "late daily boundaries cannot release today's exhausted protection")
        }
    }

    func testOnlyCommittedMutationsPublishAndZeroBudgetIsMarkedAfterSave() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var publications = 0
        var env = h.environment
        env.publishStatus = { publications += 1 }
        env.markLimitThreshold = { FlintLimitThresholds.markReached($0, at: $1, in: h.defaults, clock: h.clock) }
        let arbiter = FlintRuleArbiter(environment: env)
        let zero = FlintLimitRule(id: "zero", name: "Zero", thresholdMinutes: 0,
            protection: .init(timeZoneID: "UTC"))
        XCTAssertEqual(arbiter.upsert(zero, creating: true), .applied)
        XCTAssertEqual(publications, 1)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: h.now, in: h.defaults, clock: h.clock), [zero.id: true])
        let saved = try XCTUnwrap(h.load(FlintLimitRule.self).first)
        h.saveAllowed = false
        var rename = saved; rename.name = "Uncommitted"
        XCTAssertEqual(arbiter.upsert(rename), .unavailable)
        XCTAssertEqual(publications, 1, "failed commits never publish a successful mutation")
    }
}

// MARK: - Two-Rule Midnight Reset & Per-Store Emergency Pass Regressions

extension FlintRuleThresholdTests {
    private final class PerStoreLimitFixture {
        let harness: RuleHarness
        var nativeStores: Set<String> = []
        var transitionBusy = false

        init() throws {
            harness = try RuleHarness()
        }

        func clean() { harness.clean() }

        func makeLimit(id: String, name: String, thresholdMinutes: Int, tokenTag: String) throws -> FlintLimitRule {
            var rule = FlintLimitRule(id: id, name: name, thresholdMinutes: thresholdMinutes,
                                      protection: .init(timeZoneID: "UTC"))
            rule.selection.applicationTokens = [try fictionalRuleToken(tokenTag)]
            return rule
        }

        @discardableResult
        func installLimits(_ rules: [FlintLimitRule]) -> [FlintLimitRule] {
            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: environment))
            var prepared: [FlintLimitRule] = []
            for initial in rules {
                var rule = initial
                let occurrence = rule.templateOccurrence(at: harness.now)
                rule.protection?.occurrence = occurrence
                FlintRuleOccurrenceClock.observe(&rule, clock: harness.clock)
                prepared.append(rule)
                if rule.enabled {
                    harness.center.held[.init(rule.activityName)] = rule.registration(clock: harness.clock)
                }
            }
            XCTAssertTrue(FlintDesiredRules.save(prepared, key: .limits, to: harness.defaults))
            return prepared
        }

        var environment: FlintRuleReloadEnvironment {
            var env = harness.environment
            env.clearStore = { store in
                self.nativeStores.remove(store)
                self.harness.cleared.append(store)
            }
            env.applyLimitShield = { rule, _ in
                self.nativeStores.insert(rule.storeName)
                self.harness.appliedLimits.append(rule)
                return true
            }
            env.addLimitShield = { rule, _ in
                self.nativeStores.insert(rule.storeName)
                self.harness.appliedLimits.append(rule)
                return true
            }
            env.timeLimitIsShielded = { limit, now in
                FlintLimitThresholds.hasReached(limit, at: now, in: self.harness.defaults, clock: self.harness.clock)
                    || FlintEmergencyPassRuleEffects.timeLimitReached(limit, at: now, ledger: self.harness.ledger, clock: self.harness.clock)
                    || (self.nativeStores.contains(limit.storeName)
                        && FlintLimitThresholds.canInferCurrentDayShield(for: limit, at: now, in: self.harness.defaults, clock: self.harness.clock))
            }
            env.markLimitThreshold = { FlintLimitThresholds.markReached($0, at: $1, in: self.harness.defaults, clock: self.harness.clock) }
            env.clearLimitThreshold = { FlintLimitThresholds.clear($0, in: self.harness.defaults) }
            env.observeLimitThreshold = { activity, event in
                _ = FlintEmergencyPassRuleEffects.noteThreshold(
                    activity: activity, event: event, at: .init(clock: self.harness.clock),
                    defaults: self.harness.defaults, ledger: self.harness.ledger
                )
            }
            env.withTransitionBoundary = { body in
                guard !self.transitionBusy else { return false }
                body()
                return true
            }
            return env
        }

        func monitor() -> FlintRuleMonitor {
            FlintRuleMonitor(environment: environment)
        }

        func passController() -> FlintEmergencyPassController {
            FlintEmergencyPassController(environment: .init(
                ledger: { self.harness.ledger },
                clock: harness.clock,
                scope: { state, now in
                    try FlintEmergencyPassScope.load(
                        state: state, at: now, defaults: self.harness.defaults,
                        calendar: self.harness.clock.calendar(),
                        hasThresholdShield: { self.nativeStores.contains($0) }
                    )
                },
                registerCarrier: { _, _, _ in },
                terminate: { _, _ in },
                release: { scope in
                    for store in scope.stores { self.nativeStores.remove(store) }
                },
                resume: { state, now in
                    try FlintEmergencyPassRuleEffects.resume(
                        state: state, at: now, environment: self.environment,
                        web: .init(writer: MidnightNoOpWebWriter(), clock: self.harness.clock),
                        existingWebStores: { false }
                    )
                },
                emit: { _ in }
            ))
        }
    }

    func testTwoLimitsAfterTrustedMidnightAFiresFirstDoesNotFalseExhaustStaleBAcrossPassPreviewUseAndResume() throws {
        for busyLockWhenAFires in [false, true] {
            let f = try PerStoreLimitFixture(); defer { f.clean() }
            let limits = f.installLimits([
                try f.makeLimit(id: "a", name: "Limit A", thresholdMinutes: 30, tokenTag: "midnight-a"),
                try f.makeLimit(id: "b", name: "Limit B", thresholdMinutes: 30, tokenTag: "midnight-b")
            ])
            let a = limits[0], b = limits[1]
            _ = try f.harness.ledger.read().get()

            // Day 1: B hits its daily limit; A remains unspent.
            XCTAssertTrue(f.monitor().handle(.threshold(b.eventName), activity: b.activityName))
            XCTAssertEqual(f.nativeStores, [b.storeName])
            XCTAssertEqual(FlintLimitThresholds.reachedToday(now: f.harness.now, in: f.harness.defaults, clock: f.harness.clock), [b.id: true])
            XCTAssertNotNil(try f.harness.ledger.peek().get().passLimitThresholds?[b.id])

            // Trusted midnight passes into Day 2 (B's midnight reset callback has NOT run yet).
            let day2 = try XCTUnwrap(b.protection?.occurrence?.end).addingTimeInterval(300)
            f.harness.advance(to: day2)
            XCTAssertEqual(f.nativeStores, [b.storeName], "stale Day-1 shield for B is still present at Day-2 start")

            // On Day 2, A fires its threshold FIRST (either acquiring the lock or racing a busy lock).
            f.transitionBusy = busyLockWhenAFires
            XCTAssertTrue(f.monitor().handle(.threshold(a.eventName), activity: a.activityName))
            f.transitionBusy = false

            if busyLockWhenAFires {
                // Even while stale `flintL.b` is still natively shielded and `passLimitThresholds["b"]`
                // was pruned by A's observation, Emergency Pass must not treat B as spent today.
                XCTAssertEqual(f.nativeStores, [a.storeName, b.storeName])
            } else {
                // Normal lock path clears stale peer B immediately while preserving A.
                XCTAssertEqual(f.nativeStores, [a.storeName])
            }
            XCTAssertNil(try f.harness.ledger.peek().get().passLimitThresholds?[b.id])
            XCTAssertNotNil(try f.harness.ledger.peek().get().passLimitThresholds?[a.id])

            // Emergency Pass preview, redemption, and resume must treat ONLY A as enforcing today.
            let pass = f.passController()
            let preview = try pass.preview().get()
            let ruleA = try XCTUnwrap(preview.scope.rules.first { $0.id == "timeLimit:\(a.id)" })
            let ruleB = try XCTUnwrap(preview.scope.rules.first { $0.id == "timeLimit:\(b.id)" })
            XCTAssertTrue(ruleA.wasEnforcing, "A spent today (busy=\(busyLockWhenAFires))")
            XCTAssertFalse(ruleB.wasEnforcing, "yesterday's exhausted B must not be mistaken as spent today (busy=\(busyLockWhenAFires))")

            _ = try pass.use(previewRevision: preview.revision, operationID: "midnight-pass-\(busyLockWhenAFires)").get()
            XCTAssertTrue(f.nativeStores.isEmpty, "Emergency Pass release clears both A and stale B")
            let afterUse = try f.harness.ledger.peek().get()
            XCTAssertNotNil(afterUse.passLimitThresholds?[a.id])
            XCTAssertNil(afterUse.passLimitThresholds?[b.id], "use() must not stamp a Day-2 exhaustion receipt for B")

            _ = try pass.resumeNow().get()
            XCTAssertEqual(f.nativeStores, [a.storeName], "resume must re-shield ONLY A, leaving B unshielded (busy=\(busyLockWhenAFires))")
            XCTAssertEqual(FlintLimitThresholds.reachedToday(now: f.harness.now, in: f.harness.defaults, clock: f.harness.clock), [a.id: true])
        }
    }

    func testLateStartAndEndCallbacksAfterAFirstThresholdPreserveATodayAndKeepBClear() throws {
        for busyWhenAFired in [false, true] {
            for endFirst in [false, true] {
                let f = try PerStoreLimitFixture(); defer { f.clean() }
                let limits = f.installLimits([
                    try f.makeLimit(id: "a", name: "Limit A", thresholdMinutes: 30, tokenTag: "late-a"),
                    try f.makeLimit(id: "b", name: "Limit B", thresholdMinutes: 30, tokenTag: "late-b")
                ])
                let a = limits[0], b = limits[1]
                _ = try f.harness.ledger.read().get()

                // Day 1: B hits limit.
                XCTAssertTrue(f.monitor().handle(.threshold(b.eventName), activity: b.activityName))
                XCTAssertEqual(f.nativeStores, [b.storeName])

                // Day 2: A hits threshold first before any midnight start/end callback.
                let day2 = try XCTUnwrap(b.protection?.occurrence?.end).addingTimeInterval(120)
                f.harness.advance(to: day2)
                f.transitionBusy = busyWhenAFired
                XCTAssertTrue(f.monitor().handle(.threshold(a.eventName), activity: a.activityName))
                f.transitionBusy = false

                // Late midnight callbacks arrive for B and A in either order.
                let callbacks: [FlintRuleMonitor.Callback] = endFirst ? [.end, .start] : [.start, .end]
                for cb in callbacks {
                    XCTAssertTrue(f.monitor().handle(cb, activity: b.activityName))
                    XCTAssertTrue(f.monitor().handle(cb, activity: a.activityName))
                }

                XCTAssertEqual(f.nativeStores, [a.storeName], "A stays shielded while stale B is cleared (busy=\(busyWhenAFired), endFirst=\(endFirst))")
                XCTAssertEqual(FlintLimitThresholds.reachedToday(now: f.harness.now, in: f.harness.defaults, clock: f.harness.clock), [a.id: true])
                let scope = try FlintEmergencyPassScope.load(
                    state: f.harness.ledger.peek().get(), at: .init(clock: f.harness.clock),
                    defaults: f.harness.defaults, calendar: f.harness.clock.calendar(),
                    hasThresholdShield: { f.nativeStores.contains($0) }
                )
                XCTAssertEqual(scope.rules.first { $0.id == "timeLimit:\(a.id)" }?.wasEnforcing, true)
                XCTAssertEqual(scope.rules.first { $0.id == "timeLimit:\(b.id)" }?.wasEnforcing, false)
            }
        }
    }

    func testTwoLimitsTrueSameDaySpendingForBothAAndBSurvivesPassPreviewUseAndResume() throws {
        let f = try PerStoreLimitFixture(); defer { f.clean() }
        let limits = f.installLimits([
            try f.makeLimit(id: "a", name: "Limit A", thresholdMinutes: 30, tokenTag: "same-day-a"),
            try f.makeLimit(id: "b", name: "Limit B", thresholdMinutes: 30, tokenTag: "same-day-b")
        ])
        let a = limits[0], b = limits[1]
        _ = try f.harness.ledger.read().get()

        // Day 1: B hits limit.
        XCTAssertTrue(f.monitor().handle(.threshold(b.eventName), activity: b.activityName))

        // Day 2: A fires first (clearing stale B), then later on Day 2 B truly spends its Day-2 budget.
        let day2 = try XCTUnwrap(b.protection?.occurrence?.end).addingTimeInterval(300)
        f.harness.advance(to: day2)
        XCTAssertTrue(f.monitor().handle(.threshold(a.eventName), activity: a.activityName))
        XCTAssertEqual(f.nativeStores, [a.storeName])

        f.harness.advance(1800)
        XCTAssertTrue(f.monitor().handle(.threshold(b.eventName), activity: b.activityName))
        XCTAssertEqual(f.nativeStores, [a.storeName, b.storeName])
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: f.harness.now, in: f.harness.defaults, clock: f.harness.clock), [a.id: true, b.id: true])

        let pass = f.passController()
        let preview = try pass.preview().get()
        XCTAssertEqual(preview.scope.rules.first { $0.id == "timeLimit:\(a.id)" }?.wasEnforcing, true)
        XCTAssertEqual(preview.scope.rules.first { $0.id == "timeLimit:\(b.id)" }?.wasEnforcing, true)

        _ = try pass.use(previewRevision: preview.revision, operationID: "same-day-both-spent").get()
        XCTAssertTrue(f.nativeStores.isEmpty)
        _ = try pass.resumeNow().get()
        XCTAssertEqual(f.nativeStores, [a.storeName, b.storeName], "true same-day spending for both A and B must resume")
    }

    func testZeroBudgetUncertainTimeAndUnprovenLegacyEnforcementStayIntact() throws {
        // 1. Zero-minute limit stays enforced across trusted midnight when A fires first and across Emergency Pass.
        do {
            let f = try PerStoreLimitFixture(); defer { f.clean() }
            let limits = f.installLimits([
                try f.makeLimit(id: "a", name: "Limit A", thresholdMinutes: 30, tokenTag: "zero-peer-a"),
                try f.makeLimit(id: "z", name: "Zero B", thresholdMinutes: 0, tokenTag: "zero-peer-z")
            ])
            let a = limits[0], z = limits[1]
            f.nativeStores.insert(z.storeName)
            _ = try f.harness.ledger.read().get()

            let day2 = try XCTUnwrap(a.protection?.occurrence?.end).addingTimeInterval(300)
            f.harness.advance(to: day2)
            XCTAssertTrue(f.monitor().handle(.threshold(a.eventName), activity: a.activityName))
            XCTAssertEqual(f.nativeStores, [a.storeName, z.storeName], "zero-minute peer must not be cleared across midnight")

            let pass = f.passController()
            let preview = try pass.preview().get()
            XCTAssertEqual(preview.scope.rules.first { $0.id == "timeLimit:\(a.id)" }?.wasEnforcing, true)
            XCTAssertEqual(preview.scope.rules.first { $0.id == "timeLimit:\(z.id)" }?.wasEnforcing, true)
            _ = try pass.use(previewRevision: preview.revision, operationID: "zero-peer-pass").get()
            _ = try pass.resumeNow().get()
            XCTAssertEqual(f.nativeStores, [a.storeName, z.storeName])
        }

        // 2. Uncertain-time enforcement (corrupt anchor, reboot across midnight, and wall-only +24h jump)
        // retains B's shield even without durable threshold marks.
        enum UncertainCase { case corruptAnchor, reboot, wallJump }
        for mode in [UncertainCase.corruptAnchor, .reboot, .wallJump] {
            let f = try PerStoreLimitFixture(); defer { f.clean() }
            var b = f.installLimits([
                try f.makeLimit(id: "b", name: "Uncertain B", thresholdMinutes: 30, tokenTag: "uncertain-b")
            ])[0]
            f.nativeStores.insert(b.storeName)
            let state = try f.harness.ledger.read().get()
            switch mode {
            case .corruptAnchor:
                b.protection?.timeAnchor = FlintRuleTimeAnchor(timeline: .distantPast, wall: .distantPast,
                                                               monotonic: -1, bootID: nil, deviceZoneID: "unavailable")
                XCTAssertTrue(FlintDesiredRules.save([b], key: .limits, to: f.harness.defaults))
                f.harness.advance(86400)
            case .reboot:
                f.harness.boot = "new-boot"
                f.harness.monotonic = 10
                f.harness.now.addTimeInterval(86400)
            case .wallJump:
                f.harness.now.addTimeInterval(86400)
            }
            let scope = try FlintEmergencyPassScope.load(
                state: state, at: .init(clock: f.harness.clock),
                defaults: f.harness.defaults, calendar: f.harness.clock.calendar(),
                migrating: false, hasThresholdShield: { f.nativeStores.contains($0) }
            )
            XCTAssertEqual(scope.rules.first { $0.id == "timeLimit:\(b.id)" }?.wasEnforcing, true,
                           "uncertain-time limit shield must remain enforced (\(mode))")
        }

        // 3. Unproven legacy enforcement (pre-ADR-012 protection == nil with migrating: false and same-day migrated)
        // continues to infer enforcement from per-store native visibility.
        do {
            let f = try PerStoreLimitFixture(); defer { f.clean() }
            for key in FlintRuleStoreKey.allCases {
                f.harness.defaults.set(Data("[]".utf8), forKey: key.rawValue)
            }
            var legacy = try f.makeLimit(id: "legacy", name: "Legacy", thresholdMinutes: 30, tokenTag: "legacy-b")
            legacy.protection = nil
            f.harness.defaults.set(try JSONEncoder().encode([legacy]), forKey: FlintRuleStoreKey.limits.rawValue)
            XCTAssertTrue(f.harness.defaults.synchronize())
            f.nativeStores.insert(legacy.storeName)
            let state = try f.harness.ledger.read().get()

            let readOnlyScope = try FlintEmergencyPassScope.load(
                state: state, at: .init(clock: f.harness.clock),
                defaults: f.harness.defaults, calendar: f.harness.clock.calendar(),
                migrating: false, hasThresholdShield: { f.nativeStores.contains($0) }
            )
            XCTAssertEqual(readOnlyScope.rules.first { $0.id == "timeLimit:\(legacy.id)" }?.wasEnforcing, true,
                           "unmigrated legacy shielded limit must stay enforced")

            // Use the supported inline legacy backup. A file reference would point
            // at an App Group directory unavailable to this unsigned test host.
            let backup = try XCTUnwrap(f.harness.defaults.data(forKey: FlintRuleStoreKey.limits.rawValue))
            f.harness.defaults.set(backup, forKey: FlintRuleStoreKey.limits.original)
            XCTAssertTrue(f.harness.defaults.synchronize())
            let pass = f.passController()
            let preview = try pass.preview().get()
            XCTAssertEqual(preview.scope.rules.first { $0.id == "timeLimit:\(legacy.id)" }?.wasEnforcing, true,
                           "same-day migrated unproven legacy limit must stay enforced")
            _ = try pass.use(previewRevision: preview.revision, operationID: "legacy-limit-pass").get()
            XCTAssertNotNil(try f.harness.ledger.peek().get().passLimitThresholds?[legacy.id])
            XCTAssertTrue(f.nativeStores.isEmpty)
        }
    }
}

private final class MidnightNoOpWebWriter: FlintWebRestrictionWriting {
    func apply(_ config: FlintWebRestrictions, toStore storeName: String) {}
    func clear(store storeName: String) {}
}
