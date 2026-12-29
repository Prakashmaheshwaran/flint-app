import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore
@testable import Flint

final class FlintUsageCooldownPolicyTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var marker: Date?

    private var now = Date(timeIntervalSince1970: 1_798_369_200) // 2026-12-27 11:00:00 UTC
    private var monotonic: TimeInterval = 10_000
    private var bootID: String? = "boot-A"
    private var timeZone = TimeZone(secondsFromGMT: 0)!

    private var authorizedSetup = true
    private var authorizedEnforcement = true
    private var registered: [String: FlintUsageCooldownRegistration.MonitorSpec] = [:]
    private var unrelatedActivities: Set<String> = ["flint.rule.sample-schedule"]
    private var shields: [String: Data] = [:]
    private var monitorShouldFail: Set<String> = []
    private var monitorCapacityLimit = 20
    private var stoppedHistory: [Set<String>] = []
    private var publishCount = 0
    private var onHasMonitorEventCheck: ((String, String) -> Void)?

    override func setUp() {
        super.setUp()
        suite = "flint.test.pool.FlintUsageCooldownPolicyTests"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintUsageCooldownTests.\(UUID())")
        for key in FlintRuleStoreKey.allCases { defaults.set(Data("[]".utf8), forKey: key.rawValue) }
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    private var clock: FlintClock {
        FlintClock(
            now: { self.now },
            monotonic: { self.monotonic },
            bootSessionID: { self.bootID },
            calendar: { self.calendar }
        )
    }

    private func instant() -> FlintLedgerInstant { FlintLedgerInstant(clock: clock) }

    private func ledger() -> FlintProtectionLedger {
        FlintProtectionLedger(
            directory: directory,
            clock: clock,
            initializedMarker: { self.marker },
            setInitializedMarker: { self.marker = $0 },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )
    }

    private func allInventory() -> Set<String> {
        Set(registered.keys).union(unrelatedActivities)
    }

    private func makeEnv() -> FlintUsageEngineEnvironment {
        FlintUsageEngineEnvironment(
            ledger: { self.ledger() },
            clock: clock,
            wait: { self.advance(seconds: $0) },
            isAuthorizedForSetup: { self.authorizedSetup },
            isAuthorizedForEnforcement: { self.authorizedEnforcement },
            registeredActivities: { self.allInventory() },
            hasMonitorEvent: { activity, event in
                let present = self.registered[activity]?.eventMinutes[event] != nil
                self.onHasMonitorEventCheck?(activity, event)
                return present
            },
            ensureMonitor: { spec, _ in
                if self.monitorShouldFail.contains(spec.name) || self.monitorShouldFail.contains("*") {
                    return false
                }
                if self.registered[spec.name] == nil && self.allInventory().count >= self.monitorCapacityLimit {
                    return false
                }
                self.registered[spec.name] = spec
                return true
            },
            stopMonitors: { names in
                self.stoppedHistory.append(names)
                for name in names {
                    self.registered.removeValue(forKey: name)
                }
            },
            applyShield: { storeName, data in
                if let data {
                    self.shields[storeName] = data
                } else {
                    self.shields.removeValue(forKey: storeName)
                }
                return true
            },
            publishStatus: { self.publishCount += 1 },
            recordHealth: { _, _ in }
        )
    }

    private func controller() -> FlintUsageCooldownController {
        FlintUsageCooldownController(environment: makeEnv())
    }

    private func selection(_ label: String) throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection()
        sel.applicationTokens = [try fictionalRuleToken(label)]
        return sel
    }

    private func advance(seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        monotonic += seconds
    }

    func testTraceBothSinksExcludeIdentifiersErrorsAndOldRows() throws {
        let secret = "PRIVATE-SENTINEL"
        let a = "flint.cooldown.m.\(secret).one"
        let e = "flint.cooldown.e.\(secret).one"
        defaults.set(Data(secret.utf8), forKey: "flint.cooldown.trace.v1")
        var logs: [String] = []
        for _ in 0..<31 {
            FlintUsageCooldownTrace.record(.monitorThrow, activity: secret, event: secret,
                                           defaults: defaults, log: { logs.append($0) })
        }
        for event in [e, e + ".repair", secret] {
            FlintUsageCooldownTrace.record(.eventDidReachThreshold, activity: a, event: event,
                                           defaults: defaults, log: { logs.append($0) })
        }
        let data = try XCTUnwrap(defaults.data(forKey: FlintUsageCooldownTrace.storageKey))
        XCTAssertNil(defaults.object(forKey: "flint.cooldown.trace.v1"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(secret))
        XCTAssertEqual(Set(logs), ["monitorThrow", "eventDidReachThreshold"])
        let entries = try JSONDecoder().decode([FlintUsageCooldownTrace.Entry].self, from: data)
        XCTAssertEqual(entries.count, 30)
        XCTAssertEqual(entries.suffix(3).compactMap(\.threshold), [.primary, .repair, .unmatched])
        XCTAssertEqual(Set(entries.suffix(3).compactMap(\.meterAlias)).count, 1)
    }

    @MainActor
    func testCooldownListShowsReadFailureAndRecoversWithoutReplacingRules() throws {
        let ctrl = controller()
        let vm = UsageCooldownsViewModel(controller: ctrl)
        XCTAssertTrue(vm.readFailed)
        XCTAssertNil(vm.capacity)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger().fileURL.path))

        _ = try ledger().read().get()
        vm.refresh(at: now)
        XCTAssertFalse(vm.readFailed)
        XCTAssertTrue(vm.rules.isEmpty)
        XCTAssertNotNil(vm.capacity)

        let rule = try ctrl.addRule(name: "Feed", selection: selection("feed"), usageMinutes: 5, cooldownMinutes: 25).get()
        let saved = try Data(contentsOf: ledger().fileURL)
        vm.refresh(at: now)
        XCTAssertEqual(vm.rules.map(\.id), [rule.id])
        XCTAssertNotNil(vm.statuses[rule.id])
        let previousInventory = allInventory()
        let corrupt = Data("invalid".utf8)
        try corrupt.write(to: ledger().fileURL)
        vm.refresh(at: now)
        XCTAssertTrue(vm.readFailed)
        XCTAssertTrue(vm.rules.isEmpty)
        XCTAssertTrue(vm.statuses.isEmpty)
        XCTAssertNil(vm.capacity)
        XCTAssertThrowsError(try vm.delete(rule).get()) { error in
            XCTAssertEqual(error as? FlintUsageCooldownError, .stateUnavailable)
        }
        XCTAssertEqual(try Data(contentsOf: ledger().fileURL), corrupt)
        XCTAssertEqual(allInventory(), previousInventory)

        try saved.write(to: ledger().fileURL)
        vm.refresh(at: now)
        XCTAssertFalse(vm.readFailed)
        XCTAssertEqual(vm.rules.map(\.id), [rule.id])
        XCTAssertNotNil(vm.statuses[rule.id])
        XCTAssertEqual(try Data(contentsOf: ledger().fileURL), saved)
    }

    func testRenamePreservesMeterWhenTheSameSelectionWasEncodedDifferently() throws {
        let ctrl = controller()
        let targets = try selection("feed")
        let rule = try ctrl.addRule(name: "Before", selection: targets, usageMinutes: 5, cooldownMinutes: 25).get()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let saved = try encoder.encode(targets)
        XCTAssertNotEqual(rule.selectionData, saved)
        try ledger().transaction { $0.usageCooldowns?.rules[0].selectionData = saved }.get()
        advance(seconds: 216)
        let renamed = try ctrl.updateRule(id: rule.id, name: "After", selection: targets,
                                          usageMinutes: 5, cooldownMinutes: 25).get()
        XCTAssertEqual(renamed.name, "After")
        XCTAssertEqual(renamed.generation, rule.generation)
        XCTAssertEqual(renamed.anchor, rule.anchor)
        XCTAssertEqual(renamed.selectionData, saved)
        XCTAssertTrue(registered.keys.contains(rule.meterActivity))
        advance(seconds: 84)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertTrue(try XCTUnwrap(ctrl.status(for: rule.id)).cooling)
    }

    func testRepeatedRuleIDsDoNotAuthorizeActionsOrCountAsTwoRules() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "Feed", selection: selection("feed"), usageMinutes: 5, cooldownMinutes: 25).get()
        try ledger().transaction { $0.usageCooldowns?.rules.append(rule) }.get()
        let bytes = try Data(contentsOf: ledger().fileURL)
        let before = allInventory()
        XCTAssertNil(ctrl.rulesIfAvailable())
        XCTAssertEqual(ctrl.reconcile().recordUnreadable, true)
        XCTAssertThrowsError(try ctrl.setEnabled(id: rule.id, enabled: false).get())
        XCTAssertEqual(try Data(contentsOf: ledger().fileURL), bytes)
        XCTAssertEqual(allInventory(), before)
    }

    func testRegistrationThatDisappearsBeforeShieldWriteDoesNotStrandAnApp() throws {
        var env = makeEnv()
        let original = env.ensureMonitor
        var dropWake = false
        env.ensureMonitor = { spec, calendar in
            let success = original(spec, calendar)
            if dropWake && spec.ruleID != nil {
                self.registered.removeValue(forKey: spec.name)
            }
            return success
        }
        let ctrl = FlintUsageCooldownController(environment: env)
        let rule = try ctrl.addRule(name: "Feed", selection: selection("feed"), usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 301)
        dropWake = true
        let report = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertNil(shields[rule.storeName])
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertTrue(try XCTUnwrap(ctrl.status(for: rule.id)).wakeUnavailable)
        let end = try XCTUnwrap(ctrl.status(for: rule.id)?.cooldownEnd)
        advance(seconds: 15)
        dropWake = false
        XCTAssertTrue(ctrl.reconcile().failures.isEmpty)
        XCTAssertEqual(ctrl.status(for: rule.id)?.cooldownEnd, end)
        XCTAssertNotNil(shields[rule.storeName])
    }

    func testChangingTargetsStartsAFreshCounterAndIgnoresTheOldCallback() throws {
        let ctrl = controller()
        let first = try ctrl.addRule(name: "Read", selection: selection("one"), usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 250)
        let new = try ctrl.updateRule(id: first.id, name: first.name, selection: selection("two"),
                                      usageMinutes: 5, cooldownMinutes: 25).get()
        XCTAssertNotEqual(new.generation, first.generation)
        XCTAssertNil(registered[first.meterActivity])
        advance(seconds: 51)
        _ = ctrl.reconcile(activity: first.meterActivity, event: first.thresholdEvent)
        XCTAssertNil(shields[first.storeName])
        advance(seconds: 250)
        _ = ctrl.reconcile(activity: new.meterActivity, event: new.thresholdEvent)
        XCTAssertEqual(shields[new.storeName], new.selectionData)
    }

    func testLostWakeDuringShieldWriteClearsOnlyThatRuleAndPreservesItsDeadline() throws {
        var env = makeEnv()
        let apply = env.applyShield
        var dropDuringWrite = true
        let unrelated = "flint.session"
        shields[unrelated] = Data("other".utf8)
        env.applyShield = { name, data in
            if dropDuringWrite, data != nil {
                self.registered = self.registered.filter { $0.value.ruleID == nil }
            }
            return apply(name, data)
        }
        let ctrl = FlintUsageCooldownController(environment: env)
        let rule = try ctrl.addRule(name: "Feed", selection: selection("feed"), usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 301)
        let report = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertEqual(report.armed, 0)
        XCTAssertTrue(try XCTUnwrap(ctrl.status(for: rule.id)).wakeUnavailable)
        XCTAssertNil(shields[rule.storeName])
        let end = try XCTUnwrap(ctrl.status(for: rule.id)?.cooldownEnd)
        dropDuringWrite = false
        advance(seconds: 30)
        XCTAssertEqual(ctrl.reconcile().armed, 1)
        XCTAssertEqual(ctrl.status(for: rule.id)?.cooldownEnd, end)
        XCTAssertEqual(shields[rule.storeName], rule.selectionData)
        XCTAssertEqual(shields[unrelated], Data("other".utf8))
    }

    func testInvalidCooldownMetadataCannotClearAnotherProtectionOrCreateTraffic() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "Read", selection: selection("news"), usageMinutes: 5, cooldownMinutes: 25).get()
        let other = "flint.session"
        let otherActivity = try XCTUnwrap(unrelatedActivities.first)
        shields[other] = Data("keep".utf8)
        let badInputs: [(inout FlintUsageCooldownState) -> Void] = [
            { $0.retiredStores.insert(other) },
            { $0.retiredStores.insert(rule.storeName) },
            { $0.retiredActivities.insert(otherActivity) },
            { $0.rules[0].cleanup.insert(otherActivity) },
            { $0.rules[0].displaced.insert("flint.cooldown.m.other.\(UUID().uuidString)") },
            { $0.rules[0].cooldownMinutes = 0 },
            { $0.rules[0].usageMinutes = .max },
            { $0.rules[0].carried = -1 }
        ]
        let original = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        for invalid in badInputs {
            var state = original
            invalid(&state)
            try ledger().transaction { $0.usageCooldowns = state }.get()
            XCTAssertNil(ctrl.rulesIfAvailable())
            XCTAssertEqual(ctrl.reconcile().recordUnreadable, true)
            XCTAssertTrue(FlintUsageCooldownRegistration.cooldownSpecs(for: state).isEmpty)
            XCTAssertThrowsError(try ctrl.addRule(name: "New", selection: selection("x"), usageMinutes: 5, cooldownMinutes: 25).get())
            XCTAssertThrowsError(try ctrl.queueRemovalAfterCooldown(id: rule.id).get())
            XCTAssertThrowsError(try ctrl.deleteRule(id: rule.id).get())
            XCTAssertEqual(try ledger().peek().get().usageCooldowns, state)
            XCTAssertEqual(shields[other], Data("keep".utf8))
            XCTAssertTrue(stoppedHistory.isEmpty)
        }
    }

    func testPendingRegistrationNeverShowsAsReady() throws {
        let rule = FlintUsageCooldownRule(name: "Read", selectionData: Data(), usageMinutes: 5, cooldownMinutes: 25, now: instant())
        XCTAssertTrue(try XCTUnwrap(controller().statuses(for: [rule]).first).needsRepair)
    }

    func testFailedRetiredStoreClearIsReportedAndRetried() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "Feed", selection: selection("feed"), usageMinutes: 5, cooldownMinutes: 25).get()
        var env = makeEnv()
        env.applyShield = { _, _ in false }
        let blocked = FlintUsageCooldownController(environment: env)
        try blocked.deleteRule(id: rule.id).get()
        XCTAssertFalse(blocked.reconcile().failures.isEmpty)
        XCTAssertEqual(try ledger().peek().get().usageCooldowns?.retiredStores, [rule.storeName])
        XCTAssertTrue(ctrl.reconcile().failures.isEmpty)
        XCTAssertEqual(try ledger().peek().get().usageCooldowns?.retiredStores, [])
    }

    func testCooldownListWithoutAppGroupIsUnavailable() {
        var env = makeEnv()
        env.ledger = { nil }
        XCTAssertNil(FlintUsageCooldownController(environment: env).rulesIfAvailable())
    }

    func testMissingCorruptAndValidEmptyLedgerHealth() throws {
        var reports: [String: FlintArmingHealth.DomainReport] = [:]
        var env = makeEnv()
        env.recordHealth = { reports[$0] = $1 }
        func check(unreadable: Bool) {
            reports.removeAll()
            _ = FlintUsageCooldownController(environment: env).reconcile()
            _ = FlintDelayedBlockController(environment: env).reconcile()
            XCTAssertEqual(Set(reports.keys), ["usageCooldowns", "delayedBlock"])
            for report in reports.values {
                XCTAssertEqual(report.recordUnreadable == true, unreadable)
                XCTAssertEqual(report.failures.isEmpty, !unreadable)
            }
            XCTAssertTrue(stoppedHistory.isEmpty)
        }
        check(unreadable: true)
        _ = try ledger().read().get()
        check(unreadable: false)
        let bytes = Data("PRIVATE-SENTINEL".utf8)
        try bytes.write(to: ledger().fileURL)
        check(unreadable: true)
        XCTAssertEqual(try Data(contentsOf: ledger().fileURL), bytes)
    }

    // MARK: - 1. Independent Multi-Rule Recurring Cooldowns (5 Rules, Generic, No Forced Presets)

    func testFiveIndependentRecurringRulesMeterCoolAndRepeatIndependently() throws {
        let ctrl = controller()
        let r1 = try ctrl.addRule(name: "Feed A", selection: try selection("app-a"), usageMinutes: 5, cooldownMinutes: 25).get()
        let r2 = try ctrl.addRule(name: "Feed B", selection: try selection("app-b"), usageMinutes: 5, cooldownMinutes: 25).get()
        let r3 = try ctrl.addRule(name: "Stream C", selection: try selection("app-c"), usageMinutes: 10, cooldownMinutes: 15).get()
        let r4 = try ctrl.addRule(name: "Stream D", selection: try selection("app-d"), usageMinutes: 10, cooldownMinutes: 15).get()
        let r5 = try ctrl.addRule(name: "Stream E", selection: try selection("app-e"), usageMinutes: 10, cooldownMinutes: 15).get()

        // 5 meters + 1 shared heartbeat + 1 unrelated night schedule = 7 / 20 slots steady state.
        XCTAssertEqual(allInventory().count, 7)
        XCTAssertTrue(registered.keys.contains(FlintUsageCooldownRule.heartbeatActivity))
        XCTAssertTrue(shields.isEmpty)

        // Feed A reaches 5m cumulative use -> locks ONLY Feed A for 25m.
        let r1Gen1 = r1.meterActivity
        let r1Event1 = r1.thresholdEvent
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: r1Gen1, event: r1Event1)

        XCTAssertNotNil(shields[r1.storeName])
        XCTAssertNil(shields[r2.storeName])
        XCTAssertNil(shields[r3.storeName])
        XCTAssertNil(shields[r4.storeName])
        XCTAssertNil(shields[r5.storeName])
        // Old meter retired after replacement observed & committed -> still 7 total slots!
        XCTAssertFalse(registered.keys.contains(r1Gen1))
        XCTAssertEqual(allInventory().count, 7)

        // Stream C reaches 10m cumulative use (5m later) -> locks Stream C for 15m while Feed A stays locked.
        let r3Gen1 = r3.meterActivity
        let r3Event1 = r3.thresholdEvent
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: r3Gen1, event: r3Event1)
        XCTAssertNotNil(shields[r1.storeName])
        XCTAssertNotNil(shields[r3.storeName])
        XCTAssertEqual(allInventory().count, 7)

        // 15m later (t = +25m): Stream C cooldown ends -> ONLY Stream C unlocks; Feed A still has 5m left!
        let r3After = try XCTUnwrap(ctrl.rules().first(where: { $0.id == r3.id }))
        advance(seconds: 15 * 60)
        _ = ctrl.reconcile(activity: r3After.meterActivity)
        XCTAssertNil(shields[r3.storeName])
        XCTAssertNotNil(shields[r1.storeName])

        // 5m later (t = +30m): Feed A cooldown ends -> Feed A unlocks and enters cycle 2 cleanly.
        let r1After = try XCTUnwrap(ctrl.rules().first(where: { $0.id == r1.id }))
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: r1After.meterActivity)
        XCTAssertNil(shields[r1.storeName])

        // Replaying old r1Gen1 callback from cycle 1 is rejected.
        advance(seconds: 6 * 60)
        _ = ctrl.reconcile(activity: r1Gen1, event: r1Event1)
        XCTAssertNil(shields[r1.storeName])

        // Cycle 2 threshold on r1's successor generation triggers a fresh 25m cooldown!
        _ = ctrl.reconcile(activity: r1After.meterActivity, event: r1After.thresholdEvent)
        XCTAssertNotNil(shields[r1.storeName])
        XCTAssertTrue(ctrl.status(for: r1.id)?.cooling == true)
    }

    // A successor can be the first callback after the old cooldown expires. Simulate
    // a missed wake after the timer registered but its shield write failed.
    private func missedWakeFixture(usage: Int = 5, cooldown: Int = 25) throws -> FlintUsageCooldownRule {
        var env = makeEnv()
        let apply = env.applyShield
        env.applyShield = { name, data in data == nil && apply(name, data) }
        let ctrl = FlintUsageCooldownController(environment: env)
        let rule = try ctrl.addRule(name: "Reading", selection: selection("missed-end"),
                                    usageMinutes: usage, cooldownMinutes: cooldown).get()
        advance(seconds: rule.usageDuration)
        let first = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertFalse(first.failures.isEmpty)
        XCTAssertNil(shields[rule.storeName])
        let next = try XCTUnwrap(ctrl.rules().first)
        XCTAssertTrue(next.cooling && next.usageRegistered && next.needsRepair)
        XCTAssertEqual(registered[next.meterActivity]?.eventMinutes[next.thresholdEvent], usage)
        XCTAssertEqual(registered[next.meterActivity]?.eventMinutes[next.repairEvent], usage + 1)
        return next
    }

    private func checkSuccessorFirst(usage: Int, cooldown: Int, repair: Bool) throws {
        let rule = try missedWakeFixture(usage: usage, cooldown: cooldown)
        let ctrl = controller()
        let event = repair ? rule.repairEvent : rule.thresholdEvent
        advance(seconds: rule.cooldownDuration + rule.usageDuration + (repair ? 60 : 0))
        let result = ctrl.reconcile(activity: rule.meterActivity, event: event)
        XCTAssertTrue(result.failures.isEmpty)
        let next = try XCTUnwrap(ctrl.rules().first)
        XCTAssertTrue(next.isActiveCooldown(at: instant()))
        XCTAssertEqual(next.cooldownEnd, now.addingTimeInterval(rule.cooldownDuration))
        XCTAssertNotEqual(next.generation, rule.generation)
        XCTAssertEqual(shields[rule.storeName], rule.selectionData)
        XCTAssertNil(registered[rule.meterActivity])
        XCTAssertNotNil(registered[next.meterActivity])
        XCTAssertTrue(next.displaced.isEmpty && next.cleanup.isEmpty && !next.needsRepair)
        advance(seconds: 30)
        _ = ctrl.reconcile(activity: rule.meterActivity)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.repairEvent)
        XCTAssertEqual(ctrl.rules().first, next, "Late callbacks must not restart or extend the new cooldown")
    }

    func testFiveTwentyFiveSuccessorThresholdAfterMissingWake() throws {
        try checkSuccessorFirst(usage: 5, cooldown: 25, repair: false)
    }

    func testFiveTwentyFiveRepairAfterMissingWake() throws {
        try checkSuccessorFirst(usage: 5, cooldown: 25, repair: true)
    }

    func testTenFifteenSuccessorThresholdAfterMissingWake() throws {
        try checkSuccessorFirst(usage: 10, cooldown: 15, repair: false)
    }

    func testTenFifteenRepairAfterMissingWake() throws {
        try checkSuccessorFirst(usage: 10, cooldown: 15, repair: true)
    }

    func testSuccessorNeedsMatchingGenerationRegistrationWindowAndEligibleTime() throws {
        let rule = try missedWakeFixture()
        let original = instant()
        func checkRejected(_ candidate: FlintUsageCooldownRule, after delay: TimeInterval,
                           activity: String? = nil, event: String? = nil, wallShift: TimeInterval = 0,
                           line: UInt = #line) {
            var updated = candidate
            let at = FlintLedgerInstant(wall: original.wall.addingTimeInterval(delay + wallShift),
                                        monotonic: original.monotonic + delay, bootID: original.bootID)
            updated.advance(at: at, calendar: calendar, activity: activity ?? rule.meterActivity,
                            event: event ?? rule.thresholdEvent)
            XCTAssertFalse(updated.cooling, line: line)
        }
        let full = rule.cooldownDuration + rule.usageDuration
        checkRejected(rule, after: full, activity: "stale")
        checkRejected(rule, after: full, event: "unrelated")
        checkRejected(rule, after: full - 5)
        checkRejected(rule, after: full + 15, event: rule.repairEvent)
        checkRejected(rule, after: full - 5, wallShift: 3_600)
        // B4-P1-4: On the same boot with full monotonic cooldown + usage elapsed, a backward wall-clock
        // shift must NOT defeat the successor cooldown; only a post-reboot backward wall shift without
        // monotonic continuity rejects premature eligibility.
        var sameBootBackward = rule
        let sameBootBackwardAt = FlintLedgerInstant(
            wall: original.wall.addingTimeInterval(full - 120),
            monotonic: original.monotonic + full,
            bootID: original.bootID
        )
        sameBootBackward.advance(at: sameBootBackwardAt, calendar: calendar,
                                 activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertTrue(sameBootBackward.cooling,
                      "Same-boot backward wall shift must not bypass successor threshold once monotonic usage elapsed")
        var rebootedBackward = rule
        let rebootedBackwardAt = FlintLedgerInstant(
            wall: original.wall.addingTimeInterval(full - 120),
            monotonic: 120,
            bootID: "rebooted-boot"
        )
        rebootedBackward.advance(at: rebootedBackwardAt, calendar: calendar,
                                 activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertFalse(rebootedBackward.cooling,
                       "Post-reboot backward wall shift without monotonic continuity must still reject premature eligibility")
        checkRejected(rule, after: full + FlintUsageCooldownRule.postCooldownWindowSpan)
        var missing = rule
        missing.usageRegistered = false
        checkRejected(missing, after: full)
        var legacy = rule
        legacy.meterWindowStart = nil
        legacy.meterWindowEnd = nil
        checkRejected(legacy, after: full)
        var expired = rule
        advance(seconds: full)
        expired.advance(at: instant(), calendar: calendar)
        XCTAssertFalse(expired.cooling, "Time alone cannot trigger another block")
        XCTAssertEqual(expired.generation, rule.generation)
    }

    func testQueuedDisableWinsOverSuccessorAfterMissingWake() throws {
        let rule = try missedWakeFixture()
        let ctrl = controller()
        _ = try ctrl.queueRemovalAfterCooldown(id: rule.id).get()
        advance(seconds: rule.cooldownDuration + rule.usageDuration)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        let next = try XCTUnwrap(ctrl.rules().first)
        XCTAssertFalse(next.enabled || next.cooling)
        XCTAssertNil(shields[rule.storeName])
        XCTAssertNil(registered[rule.meterActivity])
    }

    func testSuccessorCapturesOnlyCurrentConsentAndNeverRefreshesItOnClockShift() throws {
        let rule = try missedWakeFixture()
        let old = UUID()
        try ledger().transaction { $0.usageCooldowns?.rules[0].allFiniteGuard = old }.get()
        var env = makeEnv()
        env.rulesEnvironment = .init(defaults: defaults, center: FakeActivityCenter(), clearStore: { _ in },
                                     applyOpenShield: { _ in true }, record: { _, _ in }, clock: clock,
                                     ledger: { self.ledger() }, reconcileRemovalGuard: {})
        let store = FlintRemovalGuardPreference.Store(defaults: defaults, key: FlintRemovalGuardPreference.allActiveBlocksKey)
        let current = UUID()
        try store.save(.init(enabled: true, disclosedAt: now,
                             disclosureVersion: FlintRemovalGuardPreference.currentDisclosureVersion, consentID: current))
        let ctrl = FlintUsageCooldownController(environment: env)
        advance(seconds: rule.cooldownDuration + rule.usageDuration)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertEqual(ctrl.rules().first?.allFiniteGuard, current)
        try store.save(.init())
        now = now.addingTimeInterval(7200)
        _ = ctrl.reconcile()
        XCTAssertEqual(ctrl.rules().first?.allFiniteGuard, current)
        let shifted = try XCTUnwrap(ctrl.rules().first)
        advance(seconds: rule.cooldownDuration + rule.usageDuration)
        _ = ctrl.reconcile(activity: shifted.meterActivity, event: shifted.thresholdEvent)
        XCTAssertTrue(try XCTUnwrap(ctrl.rules().first).cooling)
        XCTAssertNil(ctrl.rules().first?.allFiniteGuard)
    }

    func testPrematureImpossibleCallbackRejectedAndRotatesMeter() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "App", selection: try selection("app-premature"), usageMinutes: 5, cooldownMinutes: 25).get()
        let oldActivity = rule.meterActivity

        // Only 2 minutes elapsed (< 5m required) -> callback must NOT lock, and must rotate meter identity.
        advance(seconds: 120)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)

        XCTAssertNil(shields[rule.storeName])
        let updated = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertFalse(updated.cooling)
        XCTAssertNotEqual(updated.meterActivity, oldActivity)
        XCTAssertTrue(registered.keys.contains(updated.meterActivity))
        XCTAssertFalse(registered.keys.contains(oldActivity))
    }

    func testRepairThresholdEventTriggersMissedCooldown() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "App", selection: try selection("app-repair"), usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 6 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.repairEvent)
        XCTAssertNotNil(shields[rule.storeName])
        XCTAssertTrue(ctrl.status(for: rule.id)?.cooling == true)
    }

    // MARK: - 2. Pro No-Bypass Enforcement (No Early Stop / Edit / Disable / Delete During Cooldown)

    func testProNoOrdinaryBypassDuringActiveCooldownAndOptionalQueuedDisable() throws {
        let ctrl = controller()
        let sel = try selection("app-pro")
        let rule = try ctrl.addRule(name: "App", selection: sel, usageMinutes: 5, cooldownMinutes: 25).get()

        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertNotNil(shields[rule.storeName])

        // Edit, disable, and delete must ALL be refused while cooling.
        if case .failure(.cooldownActive) = ctrl.updateRule(id: rule.id, name: "Edited", selection: sel, usageMinutes: 60, cooldownMinutes: 1) {
        } else { XCTFail("Expected updateRule refusal during active cooldown") }

        if case .failure(.cooldownActive) = ctrl.setEnabled(id: rule.id, enabled: false) {
        } else { XCTFail("Expected setEnabled(false) refusal during active cooldown") }

        if case .failure(.deletionBlocked) = ctrl.deleteRule(id: rule.id) {
        } else { XCTFail("Expected deleteRule refusal during active cooldown") }

        XCTAssertNotNil(shields[rule.storeName])

        // Queue removal after cooldown: shield stays active until full 25m elapses, then disables cleanly.
        let queued = try ctrl.queueRemovalAfterCooldown(id: rule.id).get()
        XCTAssertTrue(queued.removeAfterCooldown)
        XCTAssertNotNil(shields[rule.storeName])

        advance(seconds: 24 * 60)
        _ = ctrl.reconcile()
        XCTAssertNotNil(shields[rule.storeName])

        advance(seconds: 61)
        _ = ctrl.reconcile()
        XCTAssertNil(shields[rule.storeName])
        let after = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertFalse(after.enabled)
        XCTAssertFalse(after.cooling)

        // Now idle/disabled, ordinary deletion succeeds cleanly.
        try ctrl.deleteRule(id: rule.id).get()
        XCTAssertTrue(ctrl.rules().isEmpty)
        XCTAssertFalse(registered.keys.contains(FlintUsageCooldownRule.heartbeatActivity))
    }

    // MARK: - 3. Overlap Preservation in Both Directions

    func testOverlapPreservedInBothDirectionsAcrossIndependentStores() throws {
        // Simulate an unrelated overnight schedule store already shielded.
        let nightStore = "flint.sample-schedule"
        let nightData = Data([0xAA])
        shields[nightStore] = nightData

        let ctrl = controller()
        let r1 = try ctrl.addRule(name: "Short", selection: try selection("app-overlap-1"), usageMinutes: 5, cooldownMinutes: 15).get()
        let r2 = try ctrl.addRule(name: "Long", selection: try selection("app-overlap-2"), usageMinutes: 5, cooldownMinutes: 25).get()

        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: r1.meterActivity, event: r1.thresholdEvent)
        _ = ctrl.reconcile(activity: r2.meterActivity, event: r2.thresholdEvent)
        XCTAssertNotNil(shields[r1.storeName])
        XCTAssertNotNil(shields[r2.storeName])
        XCTAssertEqual(shields[nightStore], nightData)

        // Direction 1: Short cooldown expires -> ONLY r1 clears; r2 and nightStore stay intact.
        advance(seconds: 15 * 60)
        _ = ctrl.reconcile()
        XCTAssertNil(shields[r1.storeName])
        XCTAssertNotNil(shields[r2.storeName])
        XCTAssertEqual(shields[nightStore], nightData)

        // Direction 2: Night schedule clears while r2 is still cooling -> r2 stays shielded!
        shields.removeValue(forKey: nightStore)
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile()
        XCTAssertNotNil(shields[r2.storeName])
        XCTAssertTrue(unrelatedActivities.contains("flint.rule.sample-schedule"))
    }

    // MARK: - 4. Clock Jumps (Including iOS 27 `boottime:` Fallback) & Confirmed Reboot

    func testWallClockForwardJumpCannotBypassCooldownEvenWithIOS27BoottimeShift() throws {
        bootID = "boottime:1798359200"
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "ClockTest", selection: try selection("app-clock"), usageMinutes: 5, cooldownMinutes: 25).get()

        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        let firstWakeActivity = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id })).meterActivity
        XCTAssertNotNil(shields[rule.storeName])

        // User jumps wall clock forward +35 minutes (and iOS 27 shifts `boottime:` by +35m too),
        // while monotonic time only increased by 10 seconds!
        now = now.addingTimeInterval(35 * 60)
        monotonic += 10
        bootID = "boottime:1798361300"

        _ = ctrl.reconcile(activity: firstWakeActivity)
        let afterJump = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertTrue(afterJump.cooling, "Wall-clock forward jump must NOT bypass active cooldown")
        XCTAssertNotNil(shields[rule.storeName])
        XCTAssertNotEqual(afterJump.meterActivity, firstWakeActivity, "Wake schedule must be re-anchored on wall jump")

        // Real remaining monotonic time elapses (~24m50s) -> cooldown ends honestly.
        advance(seconds: 24 * 60 + 51)
        _ = ctrl.reconcile()
        XCTAssertNil(shields[rule.storeName])
        XCTAssertFalse(try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id })).cooling)
    }

    func testConfirmedRebootReanchorsOnceAndNeverTrapsUser() throws {
        bootID = "real-boot-1"
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "RebootTest", selection: try selection("app-reboot"), usageMinutes: 5, cooldownMinutes: 25).get()

        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertNotNil(shields[rule.storeName])

        // Confirmed reboot 10 minutes into cooldown (monotonic resets below anchor).
        now = now.addingTimeInterval(10 * 60)
        monotonic = 45
        bootID = "real-boot-2"
        _ = ctrl.reconcile()
        let midReboot = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertTrue(midReboot.cooling)
        XCTAssertEqual(midReboot.carried, 10 * 60, accuracy: 1)
        XCTAssertNotNil(shields[rule.storeName])

        // Remaining 15 minutes pass on the new boot -> cooldown finishes cleanly.
        advance(seconds: 15 * 60 + 1)
        _ = ctrl.reconcile()
        XCTAssertNil(shields[rule.storeName])
        XCTAssertFalse(try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id })).cooling)
    }

    func testDatedPostCooldownWindowRollsOverToFreshDatedWindowAfter24Hours() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "Rollover", selection: try selection("app-roll"), usageMinutes: 5, cooldownMinutes: 25).get()

        // Freshly created rule starts on a dated one-shot window (not mid-day dailyRepeating).
        XCTAssertNotNil(rule.meterWindowStart)
        XCTAssertNotNil(rule.meterWindowEnd)
        if case .datedOneShot = registered[rule.meterActivity]?.schedule {
        } else {
            XCTFail("Expected fresh rule to register a datedOneShot schedule")
        }

        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        let coolingRule = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertNotNil(coolingRule.meterWindowEnd)

        // Advance past cooldown (25m) AND past the 23h55m dated window without hitting threshold.
        advance(seconds: 25 * 60 + FlintUsageCooldownRule.postCooldownWindowSpan + 60)
        _ = ctrl.reconcile(activity: FlintUsageCooldownRule.heartbeatActivity)

        let rolled = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertFalse(rolled.cooling)
        XCTAssertNotEqual(rolled.meterActivity, coolingRule.meterActivity)
        XCTAssertNotNil(rolled.meterWindowStart)
        XCTAssertNotNil(rolled.meterWindowEnd)
        if case .datedOneShot = registered[rolled.meterActivity]?.schedule {
        } else {
            XCTFail("Expected rolled-over rule to register a fresh datedOneShot schedule")
        }
    }

    func testLegacyDailyRepeatingRuleMigratesInPlaceToDatedOneShotOnReconcile() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "LegacyRule", selection: try selection("app-legacy"), usageMinutes: 5, cooldownMinutes: 25).get()
        let legacyActivity = rule.meterActivity

        // Simulate a Build 8 rule persisted without meterWindowStart/End (dailyRepeating).
        _ = ledger().transaction { state in
            guard var cd = state.usageCooldowns, let idx = cd.rules.firstIndex(where: { $0.id == rule.id }) else { return }
            cd.rules[idx].meterWindowStart = nil
            cd.rules[idx].meterWindowEnd = nil
            state.usageCooldowns = cd
        }

        _ = ctrl.reconcile()
        let migrated = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertEqual(migrated.id, rule.id)
        XCTAssertTrue(migrated.enabled)
        XCTAssertFalse(migrated.cooling)
        XCTAssertNotEqual(migrated.meterActivity, legacyActivity)
        XCTAssertNotNil(migrated.meterWindowStart)
        XCTAssertNotNil(migrated.meterWindowEnd)
        XCTAssertFalse(registered.keys.contains(legacyActivity))
        if case .datedOneShot = registered[migrated.meterActivity]?.schedule {
        } else {
            XCTFail("Expected legacy rule to migrate to datedOneShot")
        }
    }

    // MARK: - 5. Exhaustive 64-Combination Device Registration Budget (<= 20 Monitor Limit)

    func testRegistrationBudgetAcrossAll64CoolingAndDelayedBlockCombinations() throws {
        let baseInstant = instant()
        var rules: [FlintUsageCooldownRule] = []
        for idx in 0..<5 {
            let sel = try JSONEncoder().encode(try selection("cap-\(idx)"))
            rules.append(FlintUsageCooldownRule(
                id: "r\(idx)",
                name: "Rule \(idx)",
                selectionData: sel,
                usageMinutes: idx < 2 ? 5 : 10,
                cooldownMinutes: idx < 2 ? 25 : 15,
                enabled: true,
                now: baseInstant
            ))
        }
        let nineSel = try JSONEncoder().encode(try selection("nine-group"))
        var tested = 0

        for mask in 0..<32 {
            for withDelayedBlock in [false, true] {
                var state = FlintUsageCooldownState(rules: rules)
                let initialInventory = Set(FlintUsageCooldownRegistration.cooldownSpecs(for: state).map(\.name))
                    .union(["flint.rule.sample-schedule"])

                let later = FlintLedgerInstant(
                    wall: baseInstant.wall.addingTimeInterval(600),
                    monotonic: baseInstant.monotonic + 600,
                    bootID: baseInstant.bootID
                )
                for idx in 0..<5 where (mask & (1 << idx)) != 0 {
                    let act = state.rules[idx].meterActivity
                    let evt = state.rules[idx].thresholdEvent
                    state.rules[idx].advance(at: later, calendar: calendar, activity: act, event: evt)
                }
                let delayed: FlintDelayedBlock? = withDelayedBlock
                    ? FlintDelayedBlock(scopeName: "Quiet hours ", selectionData: nineSel,
                                        graceMinutes: 3, blockMinutes: 15, now: later, calendar: calendar)
                    : nil

                let report = FlintUsageCooldownRegistration.capacity(
                    cooldowns: state,
                    delayedBlock: delayed,
                    at: later,
                    inventory: initialInventory
                )
                XCTAssertEqual(report.unrelatedCount, 1)
                XCTAssertEqual(report.steadyOwnedCount, 5 + 1 + (withDelayedBlock ? 1 : 0))
                // Even if ALL 5 rules displaced simultaneously + delayed block + night schedule: <= 13 / 20!
                XCTAssertLessThanOrEqual(report.currentUnionCount, 13)
                XCTAssertLessThanOrEqual(report.unrelatedCount + report.simultaneousAllRulesPeak, 13)
                XCTAssertTrue(report.fitsSteady)
                XCTAssertTrue(report.fitsSingleTransition)
                XCTAssertTrue(report.fitsAllSimultaneous)
                XCTAssertTrue(report.fitsCurrentUnion)

                // Even adding active Focus Session + Emergency Pass recovery carrier (+2): <= 15 / 20!
                let withSessionAndPass = initialInventory.union(["flint.session.abc", "flint.recovery.def"])
                let tightReport = FlintUsageCooldownRegistration.capacity(
                    cooldowns: state,
                    delayedBlock: delayed,
                    at: later,
                    inventory: withSessionAndPass
                )
                XCTAssertLessThanOrEqual(tightReport.unrelatedCount + tightReport.simultaneousAllRulesPeak, 15)
                XCTAssertTrue(tightReport.fitsAllSimultaneous)
                tested += 1
            }
        }
        XCTAssertEqual(tested, 64)
    }

    func testCapacityCheckRefusesEnableWhenMonitorPoolIsFullAndNeverStopsUnrelated() throws {
        // Fill 19 unrelated slots; adding a cooldown rule needs 1 meter + 1 heartbeat (+1 transition) > 20.
        unrelatedActivities = Set((0..<19).map { "flint.rule.other-\($0)" })
        let ctrl = controller()
        let result = ctrl.addRule(name: "Overflow", selection: try selection("app-overflow"), usageMinutes: 5, cooldownMinutes: 25)
        if case .failure(.capacityExceeded) = result {
        } else {
            XCTFail("Expected capacityExceeded, got \(result)")
        }
        XCTAssertTrue(ctrl.rules().isEmpty)
        XCTAssertEqual(unrelatedActivities.count, 19)
    }

    func testLostOSCounterDetectedAndReRegisteredCleanly() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "Lost", selection: try selection("app-lost"), usageMinutes: 5, cooldownMinutes: 25).get()
        let originalActivity = rule.meterActivity
        XCTAssertTrue(registered.keys.contains(originalActivity))

        // Simulate OS dropping the monitor registration (e.g. system reset).
        registered.removeValue(forKey: originalActivity)
        _ = ctrl.reconcile()

        let healed = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertNotEqual(healed.meterActivity, originalActivity)
        XCTAssertTrue(registered.keys.contains(healed.meterActivity))
        XCTAssertFalse(healed.needsRepair)
    }

    func testWakeRegistrationFailureLiftsShieldSafelyUntilRecovered() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "WakeFail", selection: try selection("app-wakefail"), usageMinutes: 5, cooldownMinutes: 25).get()

        advance(seconds: 5 * 60)
        // Fail all new monitor registrations so wake cannot be scheduled.
        monitorShouldFail.insert("*")
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)

        let degraded = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertTrue(degraded.cooling)
        XCTAssertTrue(degraded.wakeUnavailable)
        // Fail-safe: do NOT trap user behind an unbounded shield when wake registration failed.
        XCTAssertNil(shields[rule.storeName])

        // Once OS registration recovers before cooldown ends, shield restores until original end.
        monitorShouldFail.removeAll()
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile()
        let recovered = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertTrue(recovered.cooling)
        XCTAssertFalse(recovered.wakeUnavailable)
        XCTAssertNotNil(shields[rule.storeName])
    }

    // MARK: - 6. Existing State Preservation, Authorization & Emergency Pass Integration

    func testExistingV3LedgerWithoutCooldownFieldsDecodesCleanly() throws {
        let legacy = FlintLedgerState(initializedAt: now)
        let data = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(FlintLedgerState.self, from: data)
        XCTAssertNil(decoded.usageCooldowns)
        XCTAssertNil(decoded.delayedBlock)
        XCTAssertEqual(decoded.version, FlintLedgerState.currentVersion)
    }

    private func makePass(onRelease: @escaping ([String]) -> Void) -> FlintEmergencyPassController {
        FlintEmergencyPassController(environment: .init(
            ledger: { self.ledger() },
            clock: clock,
            scope: { s, at in
                try FlintEmergencyPassScope.load(state: s, at: at, defaults: self.defaults,
                                                 calendar: self.calendar, hasThresholdShield: { _ in false })
            },
            registerCarrier: { _, _, _ in },
            terminate: { _, _ in },
            release: { sc in
                onRelease(sc.stores)
                for store in sc.stores { self.shields.removeValue(forKey: store) }
            },
            resume: { _, _ in },
            disable: { _ in },
            emit: { _ in }
        ))
    }

    func testEmergencyPassHoldsAcrossMissingWakeAndNewThresholdUntilResume() throws {
        let current = try missedWakeFixture()
        let pass = makePass { _ in }
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "missing-wake").get()
        let ctrl = controller()
        advance(seconds: current.cooldownDuration + current.usageDuration)
        let result = ctrl.reconcile(activity: current.meterActivity, event: current.thresholdEvent)
        XCTAssertNotNil(result.suspendedUntil)
        XCTAssertNil(shields[current.storeName])
        let next = try XCTUnwrap(ctrl.rules().first)
        XCTAssertTrue(next.cooling)
        XCTAssertEqual(next.cooldownEnd, now.addingTimeInterval(current.cooldownDuration))
        _ = try pass.resumeNow().get()
        _ = ctrl.reconcile()
        XCTAssertEqual(shields[current.storeName], current.selectionData)
        XCTAssertEqual(ctrl.rules().first?.cooldownEnd, next.cooldownEnd)
        XCTAssertEqual(try ledger().peek().get().operations.filter { $0.kind == "pass" }.count, 1)
    }

    func testEmergencyPassScopeCoversActiveCooldownAndSupportsDisable() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "PassRule", selection: try selection("app-pass"), usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)

        let state = try ledger().peek().get()
        let scope = try FlintEmergencyPassScope.load(
            state: state, at: instant(), defaults: defaults, calendar: calendar, hasThresholdShield: { _ in false }
        )
        XCTAssertTrue(scope.stores.contains(rule.storeName))
        let commitment = try XCTUnwrap(scope.rules.first(where: { $0.id == rule.commitmentID }))
        XCTAssertEqual(commitment.kind, .usageCooldown)
        XCTAssertEqual(commitment.tier, .hardcore)
        XCTAssertTrue(commitment.wasEnforcing)

        // Redeem Emergency Pass -> cooldown shield suspends during 1h recovery.
        var releasedStores: [String] = []
        let passController = makePass { releasedStores = $0 }

        let preview = try passController.preview().get()
        // Simulate real-device independent wall/monotonic sampling jitter (+5.001s wall vs +5.000s uptime)
        // between preview() and use() -> must NOT reject unchanged commitment as .stalePreview.
        now = now.addingTimeInterval(5.001)
        monotonic += 5.000
        _ = try passController.use(previewRevision: preview.revision, operationID: "pass-cooldown-1").get()
        XCTAssertTrue(releasedStores.contains(rule.storeName))
        XCTAssertNil(shields[rule.storeName])

        // Reconcile while recovery is active must keep cooldown shield lifted.
        _ = ctrl.reconcile()
        XCTAssertNil(shields[rule.storeName])

        // Explicit disable during Emergency Pass recovery disables the cooldown rule cleanly.
        let currentScope = try passController.currentScope().get()
        _ = try passController.disableCommitments(previewRevision: currentScope.revision, ruleIDs: [rule.commitmentID]).get()
        let disabledRule = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertFalse(disabledRule.enabled)
        XCTAssertFalse(disabledRule.cooling)
    }

    func testEarlyCooldownWakeWithinEndSlackWaitsAndLiftsCleanly() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "SlackWake", selection: try selection("app-slack"), usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        let coolingRule = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertNotNil(shields[rule.storeName])

        // Wake callback fires 0.4s before logical cooldown end -> waits slack and lifts cooldown cleanly.
        advance(seconds: 25 * 60 - 0.4)
        _ = ctrl.reconcile(activity: coolingRule.meterActivity, event: nil)
        XCTAssertNil(shields[rule.storeName])
        XCTAssertFalse(try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id })).cooling)
    }

    func testAuthorizationRevocationClearsShieldsWhileExtensionNotDeterminedPreserves() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "AuthRule", selection: try selection("app-auth"), usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertNotNil(shields[rule.storeName])

        // Simulate extension `.notDetermined`: setup auth false, enforcement auth true -> shield & active status preserved!
        authorizedSetup = false
        authorizedEnforcement = true
        _ = ctrl.reconcile()
        XCTAssertNotNil(shields[rule.storeName])
        let extNotDetStatus = try XCTUnwrap(ctrl.status(for: rule.id))
        XCTAssertTrue(extNotDetStatus.cooling)
        XCTAssertTrue(extNotDetStatus.message.contains("Locked until"))

        // Simulate genuine `.denied` (or host `.notDetermined`/`.denied`): shield cleared AND status never claims Locked!
        authorizedEnforcement = false
        _ = ctrl.reconcile()
        XCTAssertNil(shields[rule.storeName])
        let revokedStatus = try XCTUnwrap(ctrl.status(for: rule.id))
        XCTAssertFalse(revokedStatus.cooling)
        XCTAssertTrue(revokedStatus.needsRepair)
        XCTAssertFalse(revokedStatus.message.contains("Locked until"))
        let savedRule = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertTrue(savedRule.needsRepair)
        XCTAssertFalse(savedRule.usageRegistered)
    }

    func testLostCounterRepairChecksGenerationAndNeverClobbersConcurrentCooldown() throws {
        let ctrl = controller()
        let rule = try ctrl.addRule(name: "RaceRule", selection: try selection("app-race"), usageMinutes: 5, cooldownMinutes: 25).get()
        let oldActivity = rule.meterActivity
        let oldEvent = rule.thresholdEvent
        advance(seconds: 5 * 60)

        // Simulate OS monitor lookup returning false while a concurrent extension threshold commit
        // transitions the same rule into cooling with a fresh generation before repair writes.
        registered.removeValue(forKey: oldActivity)
        var injectedRace = false
        onHasMonitorEventCheck = { activity, _ in
            guard !injectedRace, activity == oldActivity else { return }
            injectedRace = true
            _ = self.ledger().transaction { state in
                guard var cd = state.usageCooldowns,
                      let idx = cd.rules.firstIndex(where: { $0.id == rule.id }) else { return }
                cd.rules[idx].advance(at: self.instant(), calendar: self.calendar, activity: oldActivity, event: oldEvent)
                state.usageCooldowns = cd
            }
        }

        _ = ctrl.reconcile()
        XCTAssertTrue(injectedRace)
        let after = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertTrue(after.cooling, "Lost-counter repair must not clobber a concurrent threshold commit")
        XCTAssertNotNil(shields[rule.storeName])
    }

    func testRejectedMutationsAfterMidCooldownClockRollbackPreserveStoredRuleAndMonitor() throws {
        bootID = "boottime:1798349200"
        let ctrl = controller()
        let sel = try selection("app-reject")
        let rule = try ctrl.addRule(name: "RejectRule", selection: sel, usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 5 * 60)
        _ = ctrl.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent)
        XCTAssertNotNil(shields[rule.storeName])

        let before = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        let registeredBefore = registered

        // Roll wall clock back 5m mid-cooldown; rejected edit/disable/delete MUST NOT mint an unregistered generation.
        now = now.addingTimeInterval(-5 * 60)
        monotonic += 10
        bootID = "boottime:1798348890"
        if case .failure(.cooldownActive) = ctrl.updateRule(id: rule.id, name: "Renamed", selection: sel, usageMinutes: 10, cooldownMinutes: 15) {} else {
            return XCTFail("Expected .cooldownActive on updateRule")
        }
        if case .failure(.cooldownActive) = ctrl.setEnabled(id: rule.id, enabled: false) {} else {
            return XCTFail("Expected .cooldownActive on setEnabled(false)")
        }
        if case .failure(.deletionBlocked) = ctrl.deleteRule(id: rule.id) {} else {
            return XCTFail("Expected .deletionBlocked on deleteRule")
        }

        let after = try XCTUnwrap(ctrl.rules().first(where: { $0.id == rule.id }))
        XCTAssertEqual(after, before)
        XCTAssertEqual(after.generation, before.generation)
        XCTAssertEqual(after.meterActivity, before.meterActivity)
        XCTAssertEqual(registered, registeredBefore)
        XCTAssertNotNil(registered[after.meterActivity])
        XCTAssertNotNil(shields[rule.storeName])
    }
}

extension FlintUsageCooldownPolicyTests {
    func testLegacyOSUsesFreshDatedThresholdsAndEventFreeWakesOnly() throws {
        typealias Planner = FlintUsageCooldownRegistration
        let selected = try selection("legacy-os")
        let payload = try JSONEncoder().encode(selected)
        let window = Planner.MonitorSpec.ScheduleKind.datedOneShot(
            start: now, end: now.addingTimeInterval(3600), warningMinutes: nil)
        let event = Planner.MonitorSpec(name: "reading", schedule: window, selectionData: payload,
            eventMinutes: ["first": 5, "retry": 6])
        let legacy = try XCTUnwrap(Planner.deviceActivityEvents(for: event, useLegacyInitializer: true))
        XCTAssertEqual(legacy.count, 2)
        XCTAssertEqual(legacy[.init("first")]?.threshold.minute, 5)
        XCTAssertEqual(legacy[.init("retry")]?.threshold.minute, 6)
        XCTAssertEqual(legacy[.init("first")]?.applications, selected.applicationTokens)
        let repeating = Planner.MonitorSpec(name: "legacy", schedule: .dailyRepeating, selectionData: payload,
            eventMinutes: ["first": 5])
        XCTAssertNil(Planner.deviceActivityEvents(for: repeating, useLegacyInitializer: true))
        let wake = Planner.MonitorSpec(name: "wake", schedule: .dailyRepeating)
        XCTAssertEqual(Planner.deviceActivityEvents(for: wake, useLegacyInitializer: true)?.count, 0)
        if #available(iOS 17.4, *) {
            XCTAssertEqual(Planner.deviceActivityEvents(for: event)?[.init("first")]?.includesPastActivity, true)
            XCTAssertEqual(Planner.deviceActivityEvents(for: repeating)?[.init("first")]?.includesPastActivity, false)
        }
    }
}
