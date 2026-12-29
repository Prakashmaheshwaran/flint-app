import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore

final class FlintDelayedBlockTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var marker: Date?

    private var now = Date(timeIntervalSince1970: 1_798_369_200) // 2026-12-27 11:00:00 UTC
    private var monotonic: TimeInterval = 20_000
    private var bootID: String? = "boot-A"
    private var timeZone = TimeZone(secondsFromGMT: 0)!

    private var authorizedSetup = true
    private var authorizedEnforcement = true
    private var registered: [String: FlintUsageCooldownRegistration.MonitorSpec] = [:]
    private var unrelatedActivities: Set<String> = ["flint.rule.sample-schedule"]
    private var shields: [String: Data] = [:]
    private var monitorShouldFail = false
    private var monitorCapacityLimit = 20
    private var ensureMonitorSpecs: [FlintUsageCooldownRegistration.MonitorSpec] = []
    private var shieldWriteCount = 0

    override func setUp() {
        super.setUp()
        suite = "flint.test.pool.FlintDelayedBlockTests"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.\(UUID())")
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
                self.registered[activity]?.eventMinutes[event] != nil
            },
            ensureMonitor: { spec, _ in
                if self.monitorShouldFail { return false }
                if self.registered[spec.name] == nil && self.allInventory().count >= self.monitorCapacityLimit {
                    return false
                }
                self.ensureMonitorSpecs.append(spec)
                self.registered[spec.name] = spec
                return true
            },
            stopMonitors: { names in
                for name in names { self.registered.removeValue(forKey: name) }
            },
            applyShield: { storeName, data in
                self.shieldWriteCount += 1
                if let data {
                    self.shields[storeName] = data
                } else {
                    self.shields.removeValue(forKey: storeName)
                }
                return true
            },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
    }

    private func controller() -> FlintDelayedBlockController {
        FlintDelayedBlockController(environment: makeEnv())
    }

    private func cooldownController() -> FlintUsageCooldownController {
        FlintUsageCooldownController(environment: makeEnv())
    }

    private func nineAppsSelection() throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection()
        sel.applicationTokens = Set(try (1...9).map { try fictionalRuleToken("nine-\($0)") })
        return sel
    }

    private func advance(seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        monotonic += seconds
    }

    private func startCooldowns(_ count: Int = 1) throws -> [FlintUsageCooldownRule] {
        let normal = cooldownController()
        var original: [FlintUsageCooldownRule] = []
        for index in 0..<count {
            var selection = FamilyActivitySelection()
            selection.applicationTokens = [try fictionalRuleToken("test-\(index)")]
            original.append(try normal.addRule(name: "Reading \(index)", selection: selection,
                                               usageMinutes: 5, cooldownMinutes: 25).get())
        }
        advance(seconds: 300)
        for rule in original {
            XCTAssertTrue(normal.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent).failures.isEmpty)
        }
        let active = try XCTUnwrap(normal.rulesIfAvailable())
        XCTAssertEqual(active.count, count)
        XCTAssertTrue(active.allSatisfy { $0.cooling && $0.usageRegistered && self.shields[$0.storeName] != nil })
        return active
    }

    func testPassDuringSecondCooldownShieldWriteSuspendsBothWithoutResettingEitherTimer() throws {
        let original = try startCooldowns(2)
        let target = try XCTUnwrap(original.last)
        let pass = emergencyPass()
        var env = makeEnv()
        let apply = env.applyShield
        shields["unrelated"] = Data([0x88])
        var raced = false
        env.applyShield = { name, data in
            if !raced, name == target.storeName, data != nil {
                raced = true
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "two-cooldowns").get()
                } catch { XCTFail("Emergency Pass was not usable: \(error)") }
            }
            return apply(name, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(raced)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertNotNil(result.suspendedUntil)
        XCTAssertEqual(shields, ["unrelated": Data([0x88])])
        let state = try ledger().peek().get()
        XCTAssertEqual(state.usageCooldowns?.rules, original)
        XCTAssertTrue(FlintPassRecoveryGate.evaluate(state, at: instant()).isRecovering)
        XCTAssertEqual(state.operations.filter { $0.kind == "pass" }.count, 1)
    }

    func testResumeDuringCooldownClearCannotRemoveAResumedBlock() throws {
        let original = try startCooldowns()
        let target = try XCTUnwrap(original.first)
        let pass = emergencyPass()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "resume-cooldown").get()
        XCTAssertNil(shields[target.storeName])
        var env = makeEnv()
        let apply = env.applyShield
        var raced = false
        env.applyShield = { name, data in
            if !raced, name == target.storeName, data == nil {
                raced = true
                do {
                    _ = try pass.resumeNow().get()
                    // Model the live pass bridge restoring its registered timers on resume.
                    _ = self.cooldownController().reconcile()
                    XCTAssertEqual(self.shields[target.storeName], target.selectionData)
                } catch { XCTFail("Could not resume: \(error)") }
            }
            return apply(name, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(raced)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertNil(result.suspendedUntil)
        XCTAssertEqual(shields[target.storeName], target.selectionData)
        let state = try ledger().peek().get()
        XCTAssertEqual(state.usageCooldowns?.rules, original)
        XCTAssertTrue(FlintPassRecoveryGate.evaluate(state, at: instant()).permitsApplication)
        XCTAssertEqual(state.operations.filter { $0.kind == "pass" }.count, 1)
    }

    func testNaturalExpiryDuringACooldownShieldWriteDoesNotLeaveAStaleBlock() throws {
        let original = try XCTUnwrap(startCooldowns().first)
        advance(seconds: original.cooldownDuration - 1)
        var env = makeEnv()
        let apply = env.applyShield
        var raced = false
        env.applyShield = { name, data in
            if !raced && data != nil {
                raced = true
                self.advance(seconds: 1)
            }
            return apply(name, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(raced)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertNil(shields[original.storeName])
        let fresh = try XCTUnwrap(cooldownController().rules().first)
        XCTAssertFalse(fresh.cooling)
        XCTAssertEqual(fresh.meterActivity, original.meterActivity)
    }

    func testRevocationDuringACooldownShieldWriteClearsTheBlockAndReportsLostAccess() throws {
        let original = try XCTUnwrap(startCooldowns().first)
        var env = makeEnv()
        let apply = env.applyShield
        env.applyShield = { name, data in
            if data != nil {
                self.authorizedEnforcement = false
                self.authorizedSetup = false
            }
            return apply(name, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertFalse(result.failures.isEmpty)
        XCTAssertNil(shields[original.storeName])
        let fresh = try XCTUnwrap(cooldownController().rules().first)
        XCTAssertTrue(fresh.needsRepair)
        XCTAssertEqual(fresh.cooldownEnd, original.cooldownEnd)
    }

    func testAccessRestoredDuringARevocationClearRestoresOnlyTheUnexpiredCooldown() throws {
        let original = try XCTUnwrap(startCooldowns().first)
        authorizedEnforcement = false
        var env = makeEnv()
        let apply = env.applyShield
        env.applyShield = { name, data in
            if data == nil { self.authorizedEnforcement = true }
            return apply(name, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(shields[original.storeName], original.selectionData)
        XCTAssertEqual(cooldownController().rules(), [original])
    }

    func testContinualAccessChangesCannotReportAStableCooldownOrLoop() throws {
        let original = try XCTUnwrap(startCooldowns().first)
        var env = makeEnv()
        let apply = env.applyShield
        var writes = 0
        env.applyShield = { name, data in
            if writes < 3 { self.authorizedEnforcement.toggle() }
            writes += 1
            return apply(name, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(result.armed, 0)
        XCTAssertFalse(result.failures.isEmpty)
        XCTAssertEqual(writes, 4)
        XCTAssertNil(shields[original.storeName])
        XCTAssertEqual(cooldownController().rules(), [original])
        XCTAssertFalse(cooldownController().reconcile().failures.isEmpty)
        XCTAssertNil(shields[original.storeName])
    }

    func testLostRegistrationBeforeShieldWriteNeverClaimsAnActiveLockOrExtendsIt() throws {
        let normal = controller()
        _ = try normal.trigger(scopeName: "Reading", selection: nineAppsSelection()).get()
        let before = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let unrelated = Data([0x11])
        shields["separate"] = unrelated
        var env = makeEnv()
        let ensure = env.ensureMonitor
        env.ensureMonitor = { spec, calendar in
            let ok = ensure(spec, calendar)
            self.registered[spec.name] = nil
            return ok
        }
        let lost = FlintDelayedBlockController(environment: env)
        for elapsed in [0.0, 180.0] {
            advance(seconds: elapsed)
            let report = lost.reconcile()
            XCTAssertEqual(report.armed, 0)
            XCTAssertFalse(report.failures.isEmpty)
            XCTAssertFalse((report.observedActivities ?? []).contains(before.activityName))
            XCTAssertNil(shields[FlintDelayedBlock.storeName])
            XCTAssertEqual(shields["separate"], unrelated)
            XCTAssertEqual(lost.status()?.needsRepair, true)
        }
        let writes = shieldWriteCount
        let retry = try lost.trigger(scopeName: "Retry", selection: nineAppsSelection()).get()
        guard case .alreadyActive(let status) = retry else { return XCTFail("Must not restart the countdown") }
        XCTAssertTrue(status.needsRepair)
        XCTAssertEqual(shieldWriteCount, writes)
        XCTAssertEqual(normal.reconcile().armed, 1)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(normal.status()?.needsRepair, false)
        XCTAssertEqual(normal.status()?.blockEnd, before.blockEnd)
    }

    func testMonitorLostDuringWriteRemovesOnlyTheUnbackedDelayedShield() throws {
        let normal = controller()
        _ = try normal.trigger(scopeName: "Reading", selection: nineAppsSelection()).get()
        let before = try XCTUnwrap(ledger().peek().get().delayedBlock)
        shields["separate"] = Data([0x77])
        var env = makeEnv()
        let apply = env.applyShield
        env.applyShield = { name, data in
            let ok = apply(name, data)
            if data != nil { self.registered[before.activityName] = nil }
            return ok
        }
        advance(seconds: 180)
        let report = FlintDelayedBlockController(environment: env).reconcile(activity: before.activityName, edge: .start)
        XCTAssertEqual(report.armed, 0)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertFalse((report.observedActivities ?? []).contains(before.activityName))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(shields["separate"], Data([0x77]))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, true)
        advance(seconds: 60)
        XCTAssertEqual(normal.reconcile().armed, 1)
        XCTAssertEqual(normal.status()?.blockEnd, before.blockEnd)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
    }

    func testMissingTimerAtInitialRegistrationRollsBackAndLetsANewTriggerSucceed() throws {
        var env = makeEnv()
        env.ensureMonitor = { _, _ in true }
        let lost = FlintDelayedBlockController(environment: env)
        let result = lost.trigger(scopeName: "Reading", selection: try nineAppsSelection(), graceMinutes: 0)
        XCTAssertEqual(result, .failure(.registrationFailed))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertNil(lost.status())
        let retry = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection()).get()
        guard case .started = retry else { return XCTFail("A failed start cannot consume the next attempt") }
    }

    func testFailedExpiryRemainsRepairableUntilReleaseIsConfirmed() throws {
        let normal = controller()
        _ = try normal.trigger(scopeName: "Reading", selection: nineAppsSelection(), graceMinutes: 0).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        var env = makeEnv()
        env.applyShield = { _, _ in false }
        advance(seconds: 900)
        let report = FlintDelayedBlockController(environment: env).reconcile(activity: original.activityName, edge: .end)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, true)
        XCTAssertEqual(normal.statusResult(), .failure(.stateUnavailable))
        XCTAssertTrue(allInventory().contains(original.activityName))
        let blockedRetry = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "Retry", selection: try nineAppsSelection())
        XCTAssertEqual(blockedRetry, .failure(.stateUnavailable))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.id, original.id)
        XCTAssertTrue(normal.reconcile().failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertFalse(allInventory().contains(original.activityName))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }

    func testFailedStartCannotRollBackANewerOwnersShield() throws {
        let selection = try nineAppsSelection()
        let newer = FlintDelayedBlock(scopeName: "Newer", selectionData: try JSONEncoder().encode(selection),
                                      graceMinutes: 0, blockMinutes: 10, now: instant(), calendar: calendar)
        var env = makeEnv()
        let ensure = env.ensureMonitor
        env.ensureMonitor = { spec, calendar in
            guard spec.name != newer.activityName else { return ensure(spec, calendar) }
            _ = self.ledger().transaction { $0.delayedBlock = newer }
            self.shields[FlintDelayedBlock.storeName] = newer.selectionData
            return false
        }
        let result = FlintDelayedBlockController(environment: env).trigger(scopeName: "First", selection: selection)
        XCTAssertEqual(result, .failure(.registrationFailed))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.id, newer.id)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], newer.selectionData)
        XCTAssertTrue(allInventory().contains(newer.activityName))
    }

    func testInvalidSavedDurationsDoNotCrashTodayOverwriteRecordsOrDisableRecovery() throws {
        let timer = controller()
        let selection = try nineAppsSelection()
        _ = try timer.trigger(scopeName: "Reading", selection: selection, graceMinutes: 0).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let writes = shieldWriteCount
        for property in [\FlintDelayedBlock.graceSeconds, \FlintDelayedBlock.blockSeconds] {
            for invalid in [1e21, 1.5, -60, 86400] {
                var damaged = original
                damaged[keyPath: property] = invalid
                try ledger().transaction { $0.delayedBlock = damaged }.get()
                let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
                XCTAssertFalse(saved.hasValidStructure)
                if invalid == 1e21 {
                    XCTAssertEqual(property == \FlintDelayedBlock.graceSeconds ? saved.graceMinutes : saved.blockMinutes, 0)
                }
                XCTAssertEqual(timer.statusResult(), .failure(.stateUnavailable))
                XCTAssertEqual(timer.reconcile().recordUnreadable, true)
                XCTAssertEqual(timer.trigger(scopeName: "Replace", selection: selection), .failure(.stateUnavailable))
                XCTAssertEqual(try ledger().peek().get().delayedBlock, saved)
                XCTAssertEqual(shieldWriteCount, writes)
                XCTAssertEqual(cooldownController().rulesIfAvailable()?.count, 0)
                XCTAssertTrue(try emergencyPass().currentScope().get().stores.contains(FlintDelayedBlock.storeName))
            }
        }
        let pass = emergencyPass()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "pass-damaged").get()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let current = try pass.currentScope().get()
        _ = try pass.disableCommitments(previewRevision: current.revision, ruleIDs: [FlintDelayedBlock.commitmentID]).get()
        XCTAssertTrue(timer.reconcile().failures.isEmpty)
        XCTAssertNil(try timer.statusResult().get())
        XCTAssertFalse(allInventory().contains(original.activityName))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.blockSeconds, 86400)
    }

    func testEmergencyPassBetweenLastCheckAndShieldWriteWinsWithoutRemovingAnUnrelatedShield() throws {
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection()).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        advance(seconds: 180)
        let pass = emergencyPass()
        var env = makeEnv()
        let apply = env.applyShield
        var raced = false
        shields["other"] = Data([0x33])
        env.applyShield = { name, data in
            if !raced, data != nil {
                raced = true
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "pass-race").get()
                } catch { XCTFail("Pass should be available at the transition: \(error)") }
            }
            return apply(name, data)
        }
        let report = FlintDelayedBlockController(environment: env).reconcile(activity: original.activityName, edge: .start)
        XCTAssertTrue(raced)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(shields["other"], Data([0x33]))
        XCTAssertTrue(FlintPassRecoveryGate.evaluate(try ledger().peek().get(), at: instant()).isRecovering)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.blockEnd, original.blockEnd)
    }

    func testLostMonitorDetectedByReadOnlyStatusAndRetryDuringGrace() throws {
        let timer = controller()
        _ = try timer.trigger(scopeName: "Reading", selection: nineAppsSelection()).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let writes = shieldWriteCount
        registered.removeValue(forKey: original.activityName)
        XCTAssertEqual(timer.status()?.needsRepair, true)
        let retry = try timer.trigger(scopeName: "Retry", selection: nineAppsSelection()).get()
        guard case let .alreadyActive(status) = retry else { return XCTFail("Existing timer must be kept") }
        XCTAssertTrue(status.needsRepair)
        XCTAssertEqual(original, try ledger().peek().get().delayedBlock)
        XCTAssertEqual(shieldWriteCount, writes)
        XCTAssertEqual(timer.reconcile().armed, 1)
        XCTAssertEqual(timer.status()?.needsRepair, false)
    }

    // MARK: - 1. 3m Wall-Clock Grace -> 15m Lock, Single OS Slot, Never Unlocks Existing Restrictions

    func testThreeMinuteGraceThenFifteenMinuteLockUsesOneSlotAndNeverUnlocksExisting() throws {
        // Existing overnight schedule AND existing active cooldown already shielding apps.
        let nightStore = "flint.sample-schedule"
        let nightData = Data([0x11])
        shields[nightStore] = nightData

        let cdCtrl = cooldownController()
        var single = FamilyActivitySelection()
        single.applicationTokens = [try fictionalRuleToken("nine-1")]
        let cdRule = try cdCtrl.addRule(name: "Feed", selection: single, usageMinutes: 5, cooldownMinutes: 25).get()
        advance(seconds: 5 * 60)
        _ = cdCtrl.reconcile(activity: cdRule.meterActivity, event: cdRule.thresholdEvent)
        XCTAssertNotNil(shields[cdRule.storeName])

        // Trigger 3m grace -> 15m lock for all 9 apps.
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        let outcome = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .started(started) = outcome else {
            return XCTFail("Expected .started, got \(outcome)")
        }
        guard case .grace = started.phase else {
            return XCTFail("Expected .grace phase, got \(started.phase)")
        }

        // During 3m grace: delayed-block store is NOT shielded, AND existing restrictions were NEVER unlocked!
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(shields[nightStore], nightData)
        XCTAssertNotNil(shields[cdRule.storeName])

        // Exactly 1 delayed-block OS registration with direct 15m interval (no warningTime).
        let dbActivities = registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }
        XCTAssertEqual(dbActivities.count, 1)
        let dbActivity = try XCTUnwrap(dbActivities.first)
        if case let .datedOneShot(start, end, warning) = registered[dbActivity]?.schedule {
            XCTAssertEqual(start.timeIntervalSince(now), 180, accuracy: 1)
            XCTAssertEqual(end.timeIntervalSince(start), 900, accuracy: 1)
            XCTAssertNil(warning)
        } else {
            XCTFail("Expected datedOneShot schedule")
        }

        // At +2m59s: still in grace, delayed-block store still not applied.
        advance(seconds: 179)
        _ = dbCtrl.reconcile()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        // At +3m00s (`intervalDidStart`): delayed-block store shields all 9 apps!
        advance(seconds: 1)
        _ = dbCtrl.reconcile(activity: dbActivity, edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(shields[nightStore], nightData)
        XCTAssertNotNil(shields[cdRule.storeName])

        // At +17m59s: still locked!
        advance(seconds: 14 * 60 + 59)
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // At +18m00s (`intervalDidEnd`): delayed-block clears ONLY `flint.db`; nightStore + 25m cooldown STILL shielded!
        advance(seconds: 1)
        _ = dbCtrl.reconcile(activity: dbActivity, edge: .end)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertFalse(registered.keys.contains(dbActivity))
        XCTAssertEqual(shields[nightStore], nightData)
        XCTAssertNotNil(shields[cdRule.storeName])
    }

    // MARK: - 2. Never Extend Grace or Alter Active Lock by Retriggering

    func testRetriggerDuringGraceOrDuringLockIsStrictNoOp() throws {
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        let initial = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .started(first) = initial else { return XCTFail("Expected .started") }

        // Retrigger 90s into grace -> MUST return .alreadyActive with identical blockStart/blockEnd!
        advance(seconds: 90)
        let retryGrace = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .alreadyActive(duringGrace) = retryGrace else {
            return XCTFail("Expected .alreadyActive during grace, got \(retryGrace)")
        }
        XCTAssertEqual(duringGrace.id, first.id)
        XCTAssertEqual(duringGrace.blockStart.timeIntervalSince1970, first.blockStart.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(duringGrace.blockEnd.timeIntervalSince1970, first.blockEnd.timeIntervalSince1970, accuracy: 1)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        // Grace expires at +3m00s total (90s later) -> lock starts ON ORIGINAL SCHEDULE!
        advance(seconds: 90)
        _ = dbCtrl.reconcile(edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // Retrigger 5m into lock -> MUST NOT re-open 3m grace or unlock or shift blockEnd!
        advance(seconds: 5 * 60)
        let retryLock = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .alreadyActive(duringLock) = retryLock else {
            return XCTFail("Expected .alreadyActive during lock, got \(retryLock)")
        }
        XCTAssertTrue(duringLock.phase.isBlocking)
        XCTAssertEqual(duringLock.blockEnd.timeIntervalSince1970, first.blockEnd.timeIntervalSince1970, accuracy: 1)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // After original 15m lock ends (10m later), lock clears and a brand new trigger succeeds.
        advance(seconds: 10 * 60 + 1)
        _ = dbCtrl.reconcile(edge: .end)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        let second = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .started(restarted) = second else { return XCTFail("Expected fresh .started after expiry") }
        XCTAssertNotEqual(restarted.id, first.id)
    }

    // MARK: - 3. Overlap Preservation Reverse Direction (Cooldown Expires While Delayed Block Still Active)

    func testCooldownExpiryDoesNotClearActiveDelayedBlock() throws {
        let cdCtrl = cooldownController()
        let dbCtrl = controller()
        var one = FamilyActivitySelection()
        one.applicationTokens = [try fictionalRuleToken("nine-1")]
        let cdRule = try cdCtrl.addRule(name: "Feed", selection: one, usageMinutes: 10, cooldownMinutes: 15).get()

        // Cooldown starts at t = +10m (ends at t = +25m).
        advance(seconds: 10 * 60)
        _ = cdCtrl.reconcile(activity: cdRule.meterActivity, event: cdRule.thresholdEvent)
        XCTAssertNotNil(shields[cdRule.storeName])

        // Delayed block triggered at t = +20m -> locks at +23m until +38m.
        advance(seconds: 10 * 60)
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        advance(seconds: 3 * 60)
        _ = dbCtrl.reconcile(edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertNotNil(shields[cdRule.storeName])

        // At t = +25m: 15m cooldown expires -> ONLY cdRule clears; delayed block stays shielded until +38m!
        advance(seconds: 2 * 60)
        _ = cdCtrl.reconcile()
        XCTAssertNil(shields[cdRule.storeName])
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
    }

    // MARK: - 4. Short Block (< 15m) WarningTime & Zero-Minute Grace

    func testShortBlockUsesWarningTimeAndZeroGraceBlocksImmediately() throws {
        let dbCtrl = controller()
        let outcome = try dbCtrl.trigger(scopeName: "Short", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 10).get()
        guard case let .started(status) = outcome else { return XCTFail("Expected .started") }
        XCTAssertTrue(status.phase.isBlocking)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        let dbActivity = try XCTUnwrap(registered.keys.first { $0.hasPrefix(FlintDelayedBlock.activityPrefix) })
        if case let .datedOneShot(start, end, warning) = registered[dbActivity]?.schedule {
            XCTAssertEqual(end.timeIntervalSince(start), 900, accuracy: 1)
            XCTAssertEqual(warning, 5)
        } else {
            XCTFail("Expected padded 15m datedOneShot with 5m warningTime")
        }

        // At +10m (`intervalWillEndWarning`): short block ends cleanly.
        advance(seconds: 10 * 60)
        _ = dbCtrl.reconcile(activity: dbActivity, edge: .warning)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
    }

    // MARK: - 5. Clock Jumps, iOS 27 `boottime:`, and Confirmed Reboot

    func testBackwardWallClockCannotExtendGraceAndForwardJumpCannotBypassLock() throws {
        bootID = "boottime:1798349200"
        let dbCtrl = controller()
        _ = try dbCtrl.trigger(scopeName: "Clock", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()

        // Jump wall clock BACKWARD by 10m during grace while 3 real monotonic minutes elapse.
        now = now.addingTimeInterval(-10 * 60)
        monotonic += 180
        bootID = "boottime:1798348600"
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Backward wall jump must NOT extend 3m grace")

        // Now in 15m lock: jump wall clock FORWARD by +30m while only 20 real monotonic seconds pass.
        now = now.addingTimeInterval(30 * 60)
        monotonic += 20
        bootID = "boottime:1798350400"
        _ = dbCtrl.reconcile(edge: .end)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Forward wall jump must NOT bypass 15m lock")

        // Real remaining 14m40s pass -> lock clears honestly.
        advance(seconds: 14 * 60 + 41)
        _ = dbCtrl.reconcile(edge: .end)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
    }

    func testConfirmedRebootWithBackwardWallClockDuringGraceFailsClosedIntoLock() throws {
        bootID = "real-boot-1"
        let dbCtrl = controller()
        _ = try dbCtrl.trigger(scopeName: "RebootGrace", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()

        // Confirmed reboot + wall clock moved 20 minutes into the past during grace -> fails closed into lock.
        now = now.addingTimeInterval(-20 * 60)
        monotonic = 30
        bootID = "real-boot-2"
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
    }

    // MARK: - 6. Capacity Guard, Registration Rollback, and Emergency Pass

    func testRegistrationFailureRollsBackWithoutBlockingRetries() throws {
        let dbCtrl = controller()
        monitorShouldFail = true
        let failed = dbCtrl.trigger(scopeName: "Retryable", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15)
        XCTAssertEqual(failed, .failure(.registrationFailed))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertNil(dbCtrl.status())

        // Subsequent retry after OS recovers succeeds cleanly.
        monitorShouldFail = false
        let retried = try dbCtrl.trigger(scopeName: "Retryable", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        if case .started = retried {} else { XCTFail("Expected .started after rollback") }
    }

    private func emergencyPass(
        resume: @escaping (FlintLedgerState, FlintLedgerInstant) throws -> Void = { _, _ in }
    ) -> FlintEmergencyPassController {
        FlintEmergencyPassController(environment: .init(
            ledger: { self.ledger() },
            clock: clock,
            scope: { s, at in
                try FlintEmergencyPassScope.load(state: s, at: at, defaults: self.defaults,
                                                 calendar: self.calendar, hasThresholdShield: { self.shields[$0] != nil })
            },
            registerCarrier: { _, _, _ in },
            terminate: { _, _ in },
            release: { sc in for store in sc.stores { self.shields.removeValue(forKey: store) } },
            resume: resume,
            disable: { _ in },
            emit: { _ in }
        ))
    }

    func testEmergencyPassScopeCoversActiveDelayedBlockAndDisablesCleanly() throws {
        let dbCtrl = controller()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        advance(seconds: 3 * 60)
        _ = dbCtrl.reconcile(edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        let state = try ledger().peek().get()
        let scope = try FlintEmergencyPassScope.load(
            state: state, at: instant(), defaults: defaults, calendar: calendar, hasThresholdShield: { _ in false }
        )
        XCTAssertTrue(scope.stores.contains(FlintDelayedBlock.storeName))
        let commitment = try XCTUnwrap(scope.rules.first(where: { $0.id == FlintDelayedBlock.commitmentID }))
        XCTAssertEqual(commitment.kind, .delayedBlock)
        XCTAssertEqual(commitment.tier, .hardcore)
        XCTAssertTrue(commitment.wasEnforcing)

        let passController = emergencyPass()
        let preview = try passController.preview().get()
        // Simulate independent wall/monotonic sampling jitter (+5.001s wall vs +5.000s uptime)
        // between preview() and use() -> revision stays identical, zero .stalePreview.
        now = now.addingTimeInterval(5.001)
        monotonic += 5.000
        _ = try passController.use(previewRevision: preview.revision, operationID: "pass-db-1").get()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        let currentScope = try passController.currentScope().get()
        _ = try passController.disableCommitments(previewRevision: currentScope.revision, ruleIDs: [FlintDelayedBlock.commitmentID]).get()
        XCTAssertNil(dbCtrl.status())
    }

    func testDelayedBlockScheduleStaysInvariantAcrossGraceStartAndMidBlockReconcile() throws {
        let dbCtrl = controller()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        let initialSpec = try XCTUnwrap(ensureMonitorSpecs.last)

        // Late intervalDidStart (+3m02s) and mid-block foreground reconcile (+8m00s) MUST preserve the exact schedule!
        advance(seconds: 3 * 60 + 2)
        _ = dbCtrl.reconcile(activity: initialSpec.name, edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(ensureMonitorSpecs.last, initialSpec)

        advance(seconds: 5 * 60)
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(ensureMonitorSpecs.last, initialSpec)
    }

    func testEarlyStartAndEndCallbacksWithinEndSlackWaitAndTransitionCleanly() throws {
        let dbCtrl = controller()
        _ = try dbCtrl.trigger(scopeName: "Slack", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        let dbActivity = try XCTUnwrap(registered.keys.first { $0.hasPrefix(FlintDelayedBlock.activityPrefix) })

        // `intervalDidStart` fires 0.4s early -> waits slack and applies shield instead of dropping start!
        advance(seconds: 3 * 60 - 0.4)
        _ = dbCtrl.reconcile(activity: dbActivity, edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // `intervalDidEnd` fires 0.4s early -> waits slack and clears shield without releasing early!
        advance(seconds: 15 * 60 - 0.4)
        _ = dbCtrl.reconcile(activity: dbActivity, edge: .end)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
    }

    func testShortcutRetryDuringActiveLockNeverWritesShieldEvenWhenMonitorVerificationFails() throws {
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        advance(seconds: 3 * 60)
        _ = dbCtrl.reconcile(edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // Monitor verification now fails, and user retriggers Shortcut -> MUST stay shielded with 0 shield writes!
        monitorShouldFail = true
        let writesBeforeRetry = shieldWriteCount
        let retry = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .alreadyActive(active) = retry else {
            return XCTFail("Expected .alreadyActive, got \(retry)")
        }
        XCTAssertTrue(active.phase.isBlocking)
        XCTAssertEqual(shieldWriteCount, writesBeforeRetry, "Shortcut retry must be completely free of shield writes")
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Active lock shield must never be cleared on retry")
    }

    func testRebootWithChangedIOS27BoottimeCannotRegressActiveLockBackToGrace() throws {
        monotonic = 100
        bootID = "boottime:1000"
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()

        // Enter lock at +180s (uptime 280s).
        advance(seconds: 180)
        _ = dbCtrl.reconcile(edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // Reboot: uptime 110s (> original 100s, < checkpointed 280s), wall +220s (+400s total), changed boottime:.
        now = now.addingTimeInterval(220)
        monotonic = 110
        bootID = "boottime:1290"
        let retry = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .alreadyActive(afterReboot) = retry else {
            return XCTFail("Expected .alreadyActive after reboot, got \(retry)")
        }
        XCTAssertTrue(afterReboot.phase.isBlocking, "Active lock must never regress back into grace after reboot")
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // Even if a second reboot happens with higher uptime (290s) and changed boottime:, enteredBlocking ratchet prevents grace regression.
        now = now.addingTimeInterval(60)
        monotonic = 290
        bootID = "boottime:1350"
        _ = dbCtrl.reconcile()
        XCTAssertTrue(dbCtrl.status()?.phase.isBlocking == true)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
    }

    func testDelayedBlockRevocationClearsShieldAndMarksStatusNeedsRepair() throws {
        let dbCtrl = controller()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        authorizedSetup = false
        authorizedEnforcement = false
        _ = dbCtrl.reconcile()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(dbCtrl.status()?.needsRepair, true)
    }

    func testShortcutRetryAfterClockRollbackMidLockPreservesStoredRecordAndMonitor() throws {
        bootID = "boottime:1798349200"
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        advance(seconds: 3 * 60)
        _ = dbCtrl.reconcile(edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        let before = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let registeredBefore = registered
        let ensureCountBefore = ensureMonitorSpecs.count
        let writesBefore = shieldWriteCount

        // Roll wall clock back 5 minutes mid-lock and retry Shortcut -> MUST NOT mutate stored
        // generation/boundaries/activity, re-register monitors, or write shields.
        now = now.addingTimeInterval(-5 * 60)
        monotonic += 10
        bootID = "boottime:1798348890"
        let retry = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .alreadyActive(active) = retry else {
            return XCTFail("Expected .alreadyActive on mid-lock rollback retry, got \(retry)")
        }
        XCTAssertTrue(active.phase.isBlocking)

        let after = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(after, before, "Retry must never mutate stored delayedBlock record")
        XCTAssertEqual(after.generation, before.generation)
        XCTAssertEqual(after.activityName, before.activityName)
        XCTAssertEqual(after.blockStart, before.blockStart)
        XCTAssertEqual(after.blockEnd, before.blockEnd)
        XCTAssertEqual(registered, registeredBefore)
        XCTAssertNotNil(registered[after.activityName], "Registered OS monitor must still match stored activityName")
        XCTAssertEqual(ensureMonitorSpecs.count, ensureCountBefore)
        XCTAssertEqual(shieldWriteCount, writesBefore)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
    }

    func testShortcutRetryDuringGraceAfterClockShiftPreservesStoredRecordAndMonitor() throws {
        bootID = "boottime:1798349200"
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        let before = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let registeredBefore = registered
        let writesBefore = shieldWriteCount

        // Small forward wall shift during grace + retry -> zero mutation and zero shield writes.
        now = now.addingTimeInterval(45)
        monotonic += 30
        bootID = "boottime:1798349215"
        let retry = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .alreadyActive(duringGrace) = retry else {
            return XCTFail("Expected .alreadyActive during grace, got \(retry)")
        }
        if case .grace = duringGrace.phase {} else {
            return XCTFail("Expected .grace phase, got \(duringGrace.phase)")
        }
        let after = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(after, before)
        XCTAssertEqual(registered, registeredBefore)
        XCTAssertEqual(shieldWriteCount, writesBefore)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
    }

    func testRebootDuringGraceWithChangedIOS27BoottimeCannotExtendGrace() throws {
        // Exact scenario: start at uptime 10s, reboot at +60s, check at wall +190s, uptime 130s,
        // changed boottime:. Blocking is due at +180s; must NOT grant an extra minute of grace.
        monotonic = 10
        bootID = "boottime:1000"
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let before = try XCTUnwrap(ledger().peek().get().delayedBlock)

        now = now.addingTimeInterval(190)
        monotonic = 130
        bootID = "boottime:1060"
        XCTAssertTrue(dbCtrl.status()?.phase.isBlocking == true, "Blocking must be due at wall +190s after reboot during grace")

        let writesBeforeRetry = shieldWriteCount
        let retry = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .alreadyActive(active) = retry else {
            return XCTFail("Expected .alreadyActive, got \(retry)")
        }
        XCTAssertTrue(active.phase.isBlocking)
        XCTAssertEqual(try ledger().peek().get().delayedBlock, before)
        XCTAssertEqual(shieldWriteCount, writesBeforeRetry)

        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Reconcile must apply shield immediately once grace elapsed across reboot")
        XCTAssertTrue(dbCtrl.status()?.phase.isBlocking == true)

        // Subsequent 15m lock still completes honestly on the new boot's monotonic clock.
        advance(seconds: 15 * 60 + 1)
        _ = dbCtrl.reconcile(edge: .end)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
    }

    func testRebootDuringGraceMidWindowPreservesExactRemainingGraceAndForwardJumpCannotSkipLock() throws {
        // Sub-case A: reboot at +60s, check at wall +150s, uptime 90s -> only 30s grace left (not 100s).
        monotonic = 10
        bootID = "boottime:1000"
        let dbCtrl = controller()
        let nine = try nineAppsSelection()
        _ = try dbCtrl.trigger(scopeName: "MidGrace", selection: nine, graceMinutes: 3, blockMinutes: 15).get()

        now = now.addingTimeInterval(150)
        monotonic = 90
        bootID = "boottime:1060"
        _ = dbCtrl.reconcile()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        if case let .grace(until, _) = dbCtrl.status()?.phase {
            XCTAssertEqual(until.timeIntervalSince(now), 30, accuracy: 1, "Remaining grace must be 30s, not extended to 100s")
        } else {
            return XCTFail("Expected 30s remaining .grace, got \(String(describing: dbCtrl.status()?.phase))")
        }

        advance(seconds: 30)
        _ = dbCtrl.reconcile(edge: .start)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Blocking must start on time at wall +180s")
        advance(seconds: 15 * 60 + 1)
        _ = dbCtrl.reconcile(edge: .end)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        // Sub-case B: same-boot +1h forward wall jump during grace (which also shifts boottime:)
        // ends grace immediately AND still enforces the full 15m lock (cannot skip lock).
        monotonic = 10
        bootID = "boottime:2000"
        _ = try dbCtrl.trigger(scopeName: "JumpGrace", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        now = now.addingTimeInterval(3600)
        monotonic += 10
        bootID = "boottime:5590"
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Forward wall jump during grace must enter lock, never skip it")
        XCTAssertTrue(dbCtrl.status()?.phase.isBlocking == true)

        advance(seconds: 14 * 60 + 50)
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Full 15m lock must remain enforced after forward wall jump")
        advance(seconds: 11)
        _ = dbCtrl.reconcile(edge: .end)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        // Sub-case C: ambiguous boot change (missing bootID or shifted boottime:) + backward wall jump
        // during grace fails closed into lock rather than extending grace.
        monotonic = 10
        bootID = nil
        _ = try dbCtrl.trigger(scopeName: "MissingBootRollback", selection: nine, graceMinutes: 3, blockMinutes: 15).get()
        now = now.addingTimeInterval(-120)
        monotonic += 40
        _ = dbCtrl.reconcile()
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Backward wall shift with missing bootID during grace must fail closed into lock")
    }

    // MARK: - 7. Emergency Pass Timer-Scope Bounds & Same-Boot Wall-Shift Previews

    func testDamagedDelayedBlockDurationPreservesHealthyPreviewBeforeStartAtExpiryAndNextDay() throws {
        let timer = controller()
        let start = now
        _ = try timer.trigger(scopeName: "Reading", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)

        let healthy = FlintScheduleRule(
            id: "healthy-day",
            name: "Workday",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18),
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        shields[healthy.storeName] = Data([0x44])
        shields["unrelated"] = Data([0x55])

        let pass = emergencyPass()

        // Damage only a duration field (keeping anchor, blockStart and blockEnd intact).
        let damages: [(WritableKeyPath<FlintDelayedBlock, TimeInterval>, TimeInterval)] = [
            (\.graceSeconds, -60),
            (\.blockSeconds, 86400)
        ]
        for (property, invalid) in damages {
            var damaged = original
            damaged[keyPath: property] = invalid
            try ledger().transaction { $0.delayedBlock = damaged }.get()
            XCTAssertFalse(damaged.hasValidStructure)

            // Before saved blockStart (during the 3m grace window): fresh preview succeeds for both.
            now = start.addingTimeInterval(60)
            monotonic = 20_060
            XCTAssertEqual(try pass.status().get().pass.eligibility, .available)
            let gracePreview = try pass.preview().get()
            XCTAssertEqual(Set(gracePreview.scope.rules.map(\.id)), [FlintDelayedBlock.commitmentID, "schedule:\(healthy.id)"])
            let damagedCommitment = try XCTUnwrap(gracePreview.scope.rules.first { $0.id == FlintDelayedBlock.commitmentID })
            XCTAssertEqual(damagedCommitment.naturalStart, original.anchor.wall)
            XCTAssertEqual(damagedCommitment.naturalEnd, original.blockEnd)
            XCTAssertFalse(damagedCommitment.wasEnforcing)

            // A same-boot clock change cannot erase the saved grace commitment.
            now = start.addingTimeInterval(-60)
            XCTAssertEqual(Set(try pass.preview().get().scope.rules.map(\.id)),
                           [FlintDelayedBlock.commitmentID, "schedule:\(healthy.id)"])
            // A reboot before the saved start gives no corresponding monotonic proof.
            bootID = "boot-B"
            let beforeStartPreview = try pass.preview().get()
            XCTAssertEqual(beforeStartPreview.scope.rules.map(\.id), ["schedule:\(healthy.id)"])
            XCTAssertTrue(beforeStartPreview.scope.stores.contains(FlintDelayedBlock.storeName))
            bootID = "boot-A"
        }

        let damaged = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(damaged.blockSeconds, 86400)

        // Crossing damaged blockEnd must still invalidate an earlier active preview.
        now = original.blockEnd.addingTimeInterval(-10)
        monotonic = 21_070
        let activePreview = try pass.preview().get()
        XCTAssertTrue(activePreview.scope.rules.contains { $0.id == FlintDelayedBlock.commitmentID })
        advance(seconds: 10)
        XCTAssertEqual(now, original.blockEnd)
        XCTAssertEqual(
            pass.use(previewRevision: activePreview.revision, operationID: "stale-at-expiry"),
            .failure(.stalePreview)
        )
        XCTAssertEqual(try ledger().peek().get().pass.usage, .neverUsed)

        // At exact expiry: healthy commitment still previews cleanly without the expired damaged timer.
        XCTAssertEqual(try pass.status().get().pass.eligibility, .available)
        let expiryPreview = try pass.preview().get()
        XCTAssertEqual(expiryPreview.scope.rules.map(\.id), ["schedule:\(healthy.id)"])
        XCTAssertTrue(expiryPreview.scope.stores.contains(FlintDelayedBlock.storeName))

        // Expired damaged record alone must never grant a pass or release other protection.
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: defaults))
        XCTAssertEqual(pass.preview(), .failure(.nothingToRecover))
        XCTAssertEqual(
            pass.use(previewRevision: expiryPreview.revision, operationID: "expired-alone"),
            .failure(.nothingToRecover)
        )
        XCTAssertEqual(try ledger().peek().get().pass.usage, .neverUsed)
        XCTAssertEqual(shields[healthy.storeName], Data([0x44]))
        XCTAssertEqual(shields["unrelated"], Data([0x55]))

        // A day later: still refuses when alone, and still permits recovery for a healthy commitment
        // while preserving the raw damaged delayedBlock record untouched.
        advance(seconds: 86_400)
        XCTAssertEqual(pass.preview(), .failure(.nothingToRecover))
        XCTAssertEqual(try ledger().peek().get().delayedBlock, damaged)

        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let nextDayPreview = try pass.preview().get()
        XCTAssertEqual(nextDayPreview.scope.rules.map(\.id), ["schedule:\(healthy.id)"])
        XCTAssertTrue(nextDayPreview.scope.stores.contains(FlintDelayedBlock.storeName))
        _ = try pass.use(previewRevision: nextDayPreview.revision, operationID: "healthy-next-day").get()
        XCTAssertNil(shields[healthy.storeName])
        XCTAssertEqual(shields["unrelated"], Data([0x55]))
        XCTAssertEqual(try ledger().peek().get().delayedBlock, damaged)
    }

    func testMaximumSupportedSavedWindowStillAllowsRecoveryAfterAClockCorrection() throws {
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection(),
                                     graceMinutes: FlintDelayedBlock.maxGraceMinutes,
                                     blockMinutes: FlintDelayedBlock.maxBlockMinutes).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertTrue(original.hasBoundedSavedWindow)
        XCTAssertTrue(original.hasValidStructure)
        let pass = emergencyPass()
        XCTAssertEqual(try pass.preview().get().scope.rules.map(\.id), [FlintDelayedBlock.commitmentID])
        advance(seconds: 120)
        now = now.addingTimeInterval(-8 * 3600)
        let fresh = try pass.preview().get()
        XCTAssertEqual(fresh.scope.rules.map(\.id), [FlintDelayedBlock.commitmentID])
        _ = try pass.use(previewRevision: fresh.revision, operationID: "longest-supported").get()
        XCTAssertEqual(try ledger().peek().get().delayedBlock, original)
    }

    func testDamagedDelayedBlockUnownedOrUnboundedRecordStillFailsClosed() throws {
        _ = try controller().trigger(scopeName: "Reading", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let healthy = FlintScheduleRule(
            id: "healthy-day",
            name: "Workday",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18),
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let pass = emergencyPass()

        let invalidMutations: [(inout FlintDelayedBlock) -> Void] = [
            { $0.displaced.insert("flint.session.unrelated") },
            { $0.cleanup.insert("flint.rule.unrelated") },
            { $0.finished = true; $0.displaced.insert("flint.session.unrelated") },
            { $0.blockEnd = $0.blockStart },
            { $0.blockEnd = $0.blockStart.addingTimeInterval(TimeInterval(FlintDelayedBlock.maxBlockMinutes) * 60 + 1) },
            { $0.blockEnd = $0.blockStart.addingTimeInterval(27 * 3600) }
        ]
        for (index, mutate) in invalidMutations.enumerated() {
            var bad = original
            mutate(&bad)
            try ledger().transaction { $0.delayedBlock = bad }.get()
            XCTAssertFalse(bad.hasValidStructure, "mutation \(index)")
            guard case .failure(.scopeUnavailable) = pass.preview() else {
                XCTFail("Scope unexpectedly available for mutation \(index)")
                continue
            }
            XCTAssertEqual(try ledger().peek().get().pass.usage, .neverUsed)
        }
    }

    func testUsageCooldownAt120sAllowsFreshPreviewAfterSameBootWallShifts() throws {
        let cases: [(shift: TimeInterval, useBoottimeFallback: Bool)] = [
            (-10 * 60, false),
            (3600, false),
            (-10 * 60, true),
            (3600, true)
        ]
        for (index, testCase) in cases.enumerated() {
            try? FileManager.default.removeItem(at: directory)
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.cd.\(UUID())")
            marker = nil
            shields = [:]
            registered = [:]
            ensureMonitorSpecs = []
            now = Date(timeIntervalSince1970: 1_798_369_200)
            monotonic = 20_000
            bootID = testCase.useBoottimeFallback
                ? "boottime:\(Int(now.timeIntervalSince1970 - monotonic))"
                : "boot-A"

            let original = try startCooldowns(1)
            let rule = try XCTUnwrap(original.first)
            advance(seconds: 120)

            let pass = emergencyPass()
            let stale = try pass.preview().get()

            // Same-boot wall shift without running cooldown reconciliation first.
            now = now.addingTimeInterval(testCase.shift)
            if testCase.useBoottimeFallback {
                bootID = "boottime:\(Int(now.timeIntervalSince1970 - monotonic))"
            }

            XCTAssertEqual(
                pass.use(previewRevision: stale.revision, operationID: "cd-stale-\(index)"),
                .failure(.stalePreview)
            )
            XCTAssertEqual(try ledger().peek().get().pass.usage, .neverUsed)
            XCTAssertNotNil(shields[rule.storeName])

            XCTAssertEqual(try pass.status().get().pass.eligibility, .available)
            let fresh = try pass.preview().get()
            XCTAssertEqual(fresh.scope.rules.map(\.id), [rule.commitmentID])

            // Sampling jitter between fresh preview and confirmation keeps the revision stable.
            now = now.addingTimeInterval(5.001)
            monotonic += 5.000
            let opID = "cd-shift-\(index)"
            _ = try pass.use(previewRevision: fresh.revision, operationID: opID).get()
            _ = try pass.use(previewRevision: fresh.revision, operationID: opID).get()

            XCTAssertNil(shields[rule.storeName])
            let saved = try ledger().peek().get()
            XCTAssertEqual(saved.usageCooldowns?.rules, original)
            XCTAssertEqual(saved.operations.filter { $0.kind == "pass" }.count, 1)
        }
    }

    func testDelayedBlock3_15At240sAllowsFreshPreviewAfterSameBootWallShifts() throws {
        let cases: [(shift: TimeInterval, useBoottimeFallback: Bool, reconciledAtStart: Bool)] = [
            (-10 * 60, false, true),
            (3600, false, true),
            (-10 * 60, true, true),
            (3600, true, true),
            (-10 * 60, false, false),
            (3600, false, false)
        ]
        for (index, testCase) in cases.enumerated() {
            try? FileManager.default.removeItem(at: directory)
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.db.\(UUID())")
            marker = nil
            shields = [:]
            registered = [:]
            ensureMonitorSpecs = []
            now = Date(timeIntervalSince1970: 1_798_369_200)
            monotonic = 20_000
            bootID = testCase.useBoottimeFallback
                ? "boottime:\(Int(now.timeIntervalSince1970 - monotonic))"
                : "boot-A"

            let dbCtrl = controller()
            _ = try dbCtrl.trigger(scopeName: "Quiet hours ", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
            if testCase.reconciledAtStart {
                advance(seconds: 180)
                _ = dbCtrl.reconcile(edge: .start)
                XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
                advance(seconds: 60)
            } else {
                advance(seconds: 240)
            }

            let pass = emergencyPass()
            let stale = try pass.preview().get()

            // Same-boot wall shift without reconciling the delayed block first.
            now = now.addingTimeInterval(testCase.shift)
            if testCase.useBoottimeFallback {
                bootID = "boottime:\(Int(now.timeIntervalSince1970 - monotonic))"
            }

            XCTAssertEqual(
                pass.use(previewRevision: stale.revision, operationID: "db-stale-\(index)"),
                .failure(.stalePreview)
            )
            XCTAssertEqual(try ledger().peek().get().pass.usage, .neverUsed)

            XCTAssertEqual(try pass.status().get().pass.eligibility, .available)
            let fresh = try pass.preview().get()
            XCTAssertEqual(fresh.scope.rules.map(\.id), [FlintDelayedBlock.commitmentID])

            // Sampling jitter between fresh preview and confirmation keeps the revision stable.
            now = now.addingTimeInterval(5.001)
            monotonic += 5.000
            let opID = "db-shift-\(index)"
            _ = try pass.use(previewRevision: fresh.revision, operationID: opID).get()
            _ = try pass.use(previewRevision: fresh.revision, operationID: opID).get()

            XCTAssertNil(shields[FlintDelayedBlock.storeName])
            let saved = try ledger().peek().get()
            XCTAssertEqual(saved.operations.filter { $0.kind == "pass" }.count, 1)
        }
    }
}

extension FlintDelayedBlockTests {
    func testPassRejectsForeignAndAmbiguousCooldownOwnersBeforeAnyRelease() throws {
        let active = try XCTUnwrap(startCooldowns().first)
        let pass = emergencyPass()
        let original = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        let preview = try pass.preview().get()
        shields["flint.unrelated"] = Data([7])
        let changes: [(inout FlintUsageCooldownState) -> Void] = [
            { $0.retiredStores.insert("flint.unrelated") },
            { $0.retiredActivities.insert("flint.rule.unrelated") },
            { $0.rules[0].displaced.insert("flint.rule.unrelated") },
            { $0.rules[0].cleanup.insert("flint.session.old") },
            { $0.rules.append(active) },
            { $0.rules[0].carried = -3600; $0.rules[0].cooldownEnd = nil },
            { $0.rules[0].cooldownMinutes = 1600; $0.rules[0].cooldownEnd = self.now.addingTimeInterval(90_000) },
            { $0.rules[0].anchor = .init(wall: self.now, monotonic: -1, bootID: self.bootID) },
            { $0.rules[0].cooldownEnd = Date(timeIntervalSince1970: 1e21) }
        ]
        for (index, change) in changes.enumerated() {
            var bad = original
            change(&bad)
            try ledger().transaction { $0.usageCooldowns = bad }.get()
            XCTAssertEqual(pass.currentScope(), .failure(.scopeUnavailable), "mutation \(index)")
            XCTAssertEqual(pass.preview(), .failure(.scopeUnavailable), "mutation \(index)")
        }
        try ledger().transaction { $0.usageCooldowns = original; $0.usageCooldowns?.retiredStores.insert("flint.unrelated") }.get()
        guard case .failure = pass.use(previewRevision: preview.revision, operationID: "bad-owner") else {
            return XCTFail("A changed cleanup list must not release a foreign shield")
        }
        XCTAssertEqual(try ledger().peek().get().pass.usage, .neverUsed)
        XCTAssertNotNil(shields[active.storeName])
        XCTAssertEqual(shields["flint.unrelated"], Data([7]))
    }

    func testFailedCleanupJoinsGlobalReleaseButCannotGrantAPassByItself() throws {
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection(), graceMinutes: 0).get()
        var faulty = makeEnv()
        faulty.applyShield = { _, _ in false }
        advance(seconds: 900)
        XCTAssertFalse(FlintDelayedBlockController(environment: faulty).reconcile().failures.isEmpty)
        var disabled = FlintUsageCooldownRule(name: "Study", selectionData: Data(), usageMinutes: 5,
                                             cooldownMinutes: 25, enabled: false, now: instant())
        disabled.needsRepair = true
        try ledger().transaction { $0.usageCooldowns = .init(rules: [disabled]) }.get()
        shields[disabled.storeName] = Data([5])
        shields["unrelated"] = Data([6])
        let pass = emergencyPass()
        let scope = try pass.currentScope().get()
        XCTAssertTrue(scope.stores.contains(FlintDelayedBlock.storeName))
        XCTAssertTrue(scope.stores.contains(disabled.storeName))
        XCTAssertFalse(scope.hasActiveCommitment)
        XCTAssertEqual(pass.preview(), .failure(.nothingToRecover))
        let healthy = FlintScheduleRule(id: "reading-day", name: "Reading",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18), protection: .init(timeZoneID: "UTC"))
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let preview = try pass.preview().get()
        XCTAssertEqual(preview.scope.rules.map(\.id), ["schedule:reading-day"])
        _ = try pass.use(previewRevision: preview.revision, operationID: "recover-with-cleanup").get()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertNil(shields[disabled.storeName])
        XCTAssertEqual(shields["unrelated"], Data([6]))
    }

    func testDamagedDelayedBlockCannotDisappearDuringClockShiftOrReopenAfterExpiry() throws {
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection(), graceMinutes: 3).get()
        advance(seconds: 180)
        XCTAssertTrue(controller().reconcile(edge: .start).failures.isEmpty)
        try ledger().transaction { $0.delayedBlock?.blockSeconds = 86_400 }.get()
        let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertFalse(saved.hasValidStructure)
        let pass = emergencyPass()
        advance(seconds: 60)
        let actual = now
        for jump: TimeInterval in [-600, 3600] {
            now = actual.addingTimeInterval(jump)
            guard case .success(let preview) = pass.preview() else {
                XCTFail("Lost an active, shielded block after a clock shift")
                continue
            }
            let scope = preview.scope
            let block = try XCTUnwrap(scope.rules.first)
            XCTAssertTrue(block.wasEnforcing)
            XCTAssertEqual(block.id, FlintDelayedBlock.commitmentID)
            XCTAssertTrue(scope.stores.contains(FlintDelayedBlock.storeName))
        }
        monotonic += 86_400
        now = actual
        XCTAssertEqual(pass.preview(), .failure(.nothingToRecover))
        XCTAssertEqual(try ledger().peek().get().delayedBlock, saved, "Scope reads must preserve the damaged timer")
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        shields["unrelated"] = Data([9])
        XCTAssertTrue(controller().reconcile().failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(shields["unrelated"], Data([9]))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.blockSeconds, 86_400)
        XCTAssertFalse(allInventory().contains(saved.activityName))
    }
}

extension FlintDelayedBlockTests {
    func testGraceClockRepairStillAllowsEmergencyRecoveryIfDurationLaterBreaks() throws {
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection()).get()
        advance(seconds: 60)
        now = now.addingTimeInterval(7200)
        XCTAssertTrue(controller().reconcile().failures.isEmpty)
        try ledger().transaction { $0.delayedBlock?.graceSeconds = -60 }.get()
        let preview = try emergencyPass().preview().get()
        let commitment = try XCTUnwrap(preview.scope.rules.first)
        XCTAssertFalse(commitment.wasEnforcing)
        XCTAssertEqual(commitment.naturalEnd, now.addingTimeInterval(1020))
        XCTAssertEqual(commitment.trustedRuleTime?.wall, now)
    }

    func testDamagedTimerWithForeignActivityCannotClearAStoreAtExpiry() throws {
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection(), graceMinutes: 0).get()
        _ = try ledger().transaction { $0.delayedBlock?.cleanup.insert("flint.rule.test") }.get()
        advance(seconds: 901)
        XCTAssertEqual(controller().reconcile().recordUnreadable, true)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(emergencyPass().currentScope(), .failure(.scopeUnavailable))
    }
}

extension FlintDelayedBlockTests {
    func testTimerResumeFailsDurablyAndIndependentlyUntilBothTimersAreObserved() throws {
        _ = try startCooldowns()
        _ = try controller().trigger(scopeName: "Study", selection: nineAppsSelection(),
                                     graceMinutes: 0, blockMinutes: 120).get()
        var repairs: [String] = []
        var refuseTimer = true
        var refuseMeter = false
        let pass = emergencyPass { state, _ in
            try FlintEmergencyPassRuleEffects.resumeProtection(
                state: state, rules: { repairs.append("rules") },
                cooldowns: {
                    repairs.append("meter")
                    var report = self.cooldownController().reconcile()
                    if refuseMeter { report.observedActivities = [] }
                    return report
                },
                delayedBlock: {
                    repairs.append("timer")
                    var env = self.makeEnv()
                    let apply = env.applyShield
                    env.applyShield = { name, data in !refuseTimer && apply(name, data) }
                    return FlintDelayedBlockController(environment: env).reconcile()
                },
                finalize: { repairs.append("guard"); return true }
            )
        }
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "resume-timers").get()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        advance(seconds: 3601)
        XCTAssertEqual(pass.reconcile(), .failure(.applying))
        XCTAssertEqual(repairs, ["rules", "meter", "timer", "guard"])
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, true)
        refuseTimer = false
        refuseMeter = true
        XCTAssertEqual(pass.reconcile(), .failure(.applying))
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, true)
        refuseMeter = false
        XCTAssertFalse(try pass.reconcile().get().needsApplication)
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, false)
        XCTAssertEqual(try ledger().peek().get().operations.filter { $0.kind == "pass" }.count, 1)
        XCTAssertEqual(repairs.count, 12)
    }

    func testExplicitBootlessRetryRestoresTimersWithoutClearingResumePending() throws {
        let active = try XCTUnwrap(startCooldowns().first)
        _ = try controller().trigger(scopeName: "Study", selection: nineAppsSelection(), graceMinutes: 0).get()
        let pass = emergencyPass { state, _ in
            try FlintEmergencyPassRuleEffects.resumeProtection(
                state: state, rules: {}, cooldowns: { self.cooldownController().reconcile() },
                delayedBlock: { self.controller().reconcile() }, finalize: { true })
        }
        _ = try pass.use(previewRevision: pass.preview().get().revision, operationID: "bootless-timers").get()
        let prior = try ledger().peek().get()
        XCTAssertNil(shields[active.storeName])
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        bootID = nil
        _ = try pass.reconcile().get()
        let after = try ledger().peek().get()
        XCTAssertNotNil(shields[active.storeName])
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(after.emergencyRecovery, prior.emergencyRecovery)
        XCTAssertEqual(after.pass, prior.pass)
    }
}

extension FlintDelayedBlockTests {
    func testOwnedDamagedCooldownUsesBoundedTimestampAndCleansOnlyAfterExpiry() throws {
        let active = try XCTUnwrap(startCooldowns().first)
        let original = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        let pass = emergencyPass()
        let changes: [(inout FlintUsageCooldownRule) -> Void] = [
            { $0.carried = -3600 }, { $0.cooldownMinutes = 1600 }, { $0.usageMinutes = 0 }
        ]
        for change in changes {
            var damaged = original
            change(&damaged.rules[0])
            try ledger().transaction { $0.usageCooldowns = damaged }.get()
            let preview = try pass.preview().get()
            XCTAssertEqual(preview.scope.rules.first?.id, active.commitmentID)
            XCTAssertEqual(preview.scope.rules.first?.naturalEnd, active.cooldownEnd)
            XCTAssertEqual(cooldownController().reconcile().recordUnreadable, true)
            XCTAssertNotNil(shields[active.storeName])
        }
        let damaged = try ledger().peek().get().usageCooldowns
        shields["unrelated"] = Data([9])
        advance(seconds: 1500)
        now = now.addingTimeInterval(-1200)
        XCTAssertEqual(pass.preview(), .failure(.nothingToRecover))
        XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
        XCTAssertNil(shields[active.storeName])
        XCTAssertEqual(shields["unrelated"], Data([9]))
        XCTAssertFalse(allInventory().contains(active.meterActivity))
        let retired = try XCTUnwrap(cooldownController().rulesIfAvailable()?.first)
        XCTAssertEqual(retired.id, damaged?.rules.first?.id)
        XCTAssertEqual(retired.usageMinutes, damaged?.rules.first?.usageMinutes)
        XCTAssertFalse(retired.enabled)
        XCTAssertFalse(retired.cooling)
        XCTAssertThrowsError(try cooldownController().setEnabled(id: retired.id, enabled: true).get())
        XCTAssertEqual(try ledger().peek().get().pass.usage, .neverUsed)
    }

    func testDamagedCooldownCanBeDisabledByPassButNeedsCorrectionBeforeReenable() throws {
        let active = try XCTUnwrap(startCooldowns(2).first)
        try ledger().transaction { $0.usageCooldowns?.rules[0].cooldownMinutes = 1600 }.get()
        let pass = emergencyPass()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "damaged-sibling").get()
        let scope = try pass.currentScope().get()
        _ = try pass.disableCommitments(previewRevision: scope.revision, ruleIDs: [active.commitmentID]).get()
        _ = try pass.resumeNow().get()
        let ctrl = cooldownController()
        let saved = try XCTUnwrap(ctrl.rulesIfAvailable())
        XCTAssertFalse(saved[0].enabled)
        XCTAssertTrue(saved[1].enabled)
        XCTAssertThrowsError(try ctrl.setEnabled(id: active.id, enabled: true).get())
        XCTAssertTrue(ctrl.reconcile().failures.isEmpty)
        XCTAssertNotNil(shields[saved[1].storeName])
        XCTAssertNil(shields[active.storeName])
    }

    func testPreexistingDamagedTimersDoNotPermanentlyBlockHealthyPoliciesAfterPass() throws {
        _ = try startCooldowns()
        _ = try controller().trigger(scopeName: "Study", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 120).get()
        try ledger().transaction {
            $0.delayedBlock?.blockSeconds = 86400
            $0.usageCooldowns?.rules[0].cooldownMinutes = 1600
        }.get()
        var steps: [String] = []
        let pass = emergencyPass { state, _ in
            try FlintEmergencyPassRuleEffects.resumeProtection(state: state,
                current: { try? self.ledger().peek().get() },
                rules: { steps.append("rules") },
                cooldowns: { steps.append("meter"); return self.cooldownController().reconcile() },
                delayedBlock: { steps.append("block"); return self.controller().reconcile() },
                finalize: { steps.append("guard"); return true })
        }
        _ = try pass.use(previewRevision: pass.preview().get().revision, operationID: "damaged-domain").get()
        advance(seconds: 3601)
        XCTAssertFalse(try pass.reconcile().get().needsApplication)
        XCTAssertEqual(steps, ["rules", "meter", "block", "guard"])
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, false)
        XCTAssertEqual(controller().statusResult(), .failure(.stateUnavailable))
    }

    func testValidTimersRequireRetryForTransientReadErrorsAndPresetFailureBeforeGuard() throws {
        _ = try startCooldowns()
        var state = try ledger().peek().get()
        state.instagram = InstagramCycle(token: Data([1]), now: instant(), calendar: calendar)
        var presetReady = false
        var transient = true
        var order: [String] = []
        func run() throws {
            try FlintEmergencyPassRuleEffects.resumeProtection(state: state,
                rules: { order.append("rules") },
                cooldowns: {
                    order.append("cooldown")
                    return transient ? .init(enabled: 0, attempted: 0, armed: 0, failures: [], recordUnreadable: true)
                        : self.cooldownController().reconcile()
                }, delayedBlock: { XCTFail("No delayed block"); return self.controller().reconcile() },
                preset: { order.append("preset"); return presetReady },
                finalize: { order.append("guard"); return true })
        }
        XCTAssertThrowsError(try run())
        XCTAssertEqual(order, ["rules", "cooldown", "preset", "guard"])
        presetReady = true
        XCTAssertThrowsError(try run())
        transient = false
        presetReady = false
        XCTAssertThrowsError(try run())
        presetReady = true
        XCTAssertNoThrow(try run())
    }

    func testDisabledCooldownFailedClearStaysVisibleUntilRetried() throws {
        let active = try XCTUnwrap(startCooldowns().first)
        try ledger().transaction { $0.usageCooldowns?.rules[0].disableByEmergencyPass(at: instant()) }.get()
        var faulty = makeEnv()
        faulty.applyShield = { _, _ in false }
        XCTAssertFalse(FlintUsageCooldownController(environment: faulty).reconcile().failures.isEmpty)
        XCTAssertEqual(try ledger().peek().get().usageCooldowns?.rules.first?.needsRepair, true)
        XCTAssertNotNil(shields[active.storeName])
        XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
        XCTAssertEqual(try ledger().peek().get().usageCooldowns?.rules.first?.needsRepair, false)
        XCTAssertNil(shields[active.storeName])
    }
}

// MARK: - 8. Controller Repair Regressions (P1-1, P1-2, P2-1 Controller, P2-3)

extension FlintDelayedBlockTests {
    private func shortLockLedger() -> FlintProtectionLedger {
        FlintProtectionLedger(
            directory: directory,
            clock: clock,
            lockTimeout: 0,
            initializedMarker: { self.marker },
            setInitializedMarker: { self.marker = $0 },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )
    }

    private func holdLedgerLock() throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("ledger.lock").path
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        return fd
    }

    private func releaseLedgerLock(_ fd: Int32) {
        flock(fd, LOCK_UN)
        close(fd)
    }

    func testCooldownFinalRetryPassRedemptionClearsStaleShieldAndPublishesStatus() throws {
        let original = try XCTUnwrap(startCooldowns(1).first)
        let pass = emergencyPass()
        shields["unrelated"] = Data([0x88])
        var env = makeEnv()
        let apply = env.applyShield
        var publishCount = 0
        env.publishStatus = { publishCount += 1 }
        var nonNilWrites = 0
        env.applyShield = { name, data in
            let ok = apply(name, data)
            if name == original.storeName, data != nil {
                nonNilWrites += 1
                if nonNilWrites <= 2 {
                    _ = self.ledger().transaction { state in
                        state.usageCooldowns?.rules[0].name = "Rename \(nonNilWrites)"
                    }
                } else if nonNilWrites == 3 {
                    do {
                        let preview = try pass.preview().get()
                        _ = try pass.use(previewRevision: preview.revision, operationID: "final-retry-cd-pass").get()
                    } catch {
                        XCTFail("Emergency Pass should redeem during final attempt: \(error)")
                    }
                    // Simulate late shield write landing after pass release.
                    self.shields[name] = data
                }
            }
            return ok
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(nonNilWrites, 3)
        XCTAssertEqual(report.armed, 0)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertNil(shields[original.storeName], "Final-retry fallback must clear stale cooldown shield after pass")
        XCTAssertEqual(shields["unrelated"], Data([0x88]))
        XCTAssertGreaterThan(publishCount, 0)
    }

    func testCooldownBusyRetryAfterPassClearsStaleShieldWithoutClearingResumedValidRule() throws {
        // Subcase A: Emergency Pass redeems during write, then ledger lock is busy on retry.
        let original = try XCTUnwrap(startCooldowns(1).first)
        let pass = emergencyPass()
        shields["unrelated"] = Data([0x42])
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        let apply = env.applyShield
        var publishCount = 0
        env.publishStatus = { publishCount += 1 }
        var raced = false
        env.applyShield = { name, data in
            let ok = apply(name, data)
            if !raced, name == original.storeName, data != nil {
                raced = true
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "busy-cd-pass").get()
                    self.shields[name] = data
                    heldFD = try self.holdLedgerLock()
                } catch {
                    XCTFail("Failed to stage busy pass race: \(error)")
                }
            }
            return ok
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(raced)
        XCTAssertEqual(report.armed, 0)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertNil(shields[original.storeName], "Busy exit after Emergency Pass must clear stale cooldown shield")
        XCTAssertEqual(shields["unrelated"], Data([0x42]))
        XCTAssertGreaterThan(publishCount, 0)

        // Subcase B: Pass redeems and resumes validly before ledger becomes busy -> preserve resumed shield.
        _ = try pass.resumeNow().get()
        XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
        XCTAssertEqual(shields[original.storeName], original.selectionData)
        var resumedRaced = false
        var resumedEnv = makeEnv()
        resumedEnv.ledger = { self.shortLockLedger() }
        let resumedApply = resumedEnv.applyShield
        resumedEnv.applyShield = { name, data in
            let ok = resumedApply(name, data)
            if !resumedRaced, name == original.storeName, data != nil {
                resumedRaced = true
                do {
                    heldFD = try self.holdLedgerLock()
                } catch {
                    XCTFail("Failed to hold ledger lock: \(error)")
                }
            }
            return ok
        }

        let resumedReport = FlintUsageCooldownController(environment: resumedEnv).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(resumedRaced)
        XCTAssertEqual(resumedReport.armed, 0)
        XCTAssertFalse(resumedReport.failures.isEmpty)
        XCTAssertEqual(
            shields[original.storeName],
            original.selectionData,
            "Busy fallback must preserve a resumed/valid enforcing cooldown shield"
        )
    }

    func testCooldownFinalRetryExpiryClearsOnlyExpiredRuleAndKeepsActiveRule() throws {
        let normal = cooldownController()
        var s1 = FamilyActivitySelection()
        s1.applicationTokens = [try fictionalRuleToken("keep-active")]
        var s2 = FamilyActivitySelection()
        s2.applicationTokens = [try fictionalRuleToken("expiring")]
        let activeRule = try normal.addRule(name: "Long", selection: s1, usageMinutes: 5, cooldownMinutes: 25).get()
        let expiringRule = try normal.addRule(name: "Short", selection: s2, usageMinutes: 5, cooldownMinutes: 5).get()
        advance(seconds: 300)
        XCTAssertTrue(normal.reconcile(activity: activeRule.meterActivity, event: activeRule.thresholdEvent).failures.isEmpty)
        XCTAssertTrue(normal.reconcile(activity: expiringRule.meterActivity, event: expiringRule.thresholdEvent).failures.isEmpty)
        advance(seconds: 5 * 60 - 1)

        var env = makeEnv()
        let apply = env.applyShield
        var expiringWrites = 0
        env.applyShield = { name, data in
            let ok = apply(name, data)
            if name == expiringRule.storeName, data != nil {
                expiringWrites += 1
                if expiringWrites <= 2 {
                    _ = self.ledger().transaction { state in
                        if let idx = state.usageCooldowns?.rules.firstIndex(where: { $0.id == activeRule.id }) {
                            state.usageCooldowns?.rules[idx].name = "Long \(expiringWrites)"
                        }
                    }
                } else if expiringWrites == 3 {
                    self.advance(seconds: 2)
                }
            }
            return ok
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(expiringWrites, 3)
        XCTAssertEqual(report.armed, 0)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertNil(shields[expiringRule.storeName], "Expired cooldown shield must be cleared on final fallback")
        XCTAssertEqual(shields[activeRule.storeName], activeRule.selectionData, "Still-active cooldown must stay shielded")
    }

    func testDelayedBlockFinalRetryPassRevocationAndBusyClearStaleShield() throws {
        // Subcase A: Final-attempt Emergency Pass redemption clears stale delayed-block shield.
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        let pass = emergencyPass()
        shields["unrelated"] = Data([0x99])
        var env = makeEnv()
        let apply = env.applyShield
        var publishCount = 0
        env.publishStatus = { publishCount += 1 }
        var writes = 0
        env.applyShield = { name, data in
            let ok = apply(name, data)
            if name == FlintDelayedBlock.storeName, data != nil {
                writes += 1
                if writes <= 2 {
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "Reading \(writes)" }
                } else if writes == 3 {
                    do {
                        let preview = try pass.preview().get()
                        _ = try pass.use(previewRevision: preview.revision, operationID: "final-retry-db-pass").get()
                    } catch {
                        XCTFail("Emergency Pass should redeem on attempt 2: \(error)")
                    }
                    self.shields[name] = data
                }
            }
            return ok
        }

        let passReport = FlintDelayedBlockController(environment: env).reconcile()
        XCTAssertEqual(writes, 3)
        XCTAssertEqual(passReport.armed, 0)
        XCTAssertFalse(passReport.failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(shields["unrelated"], Data([0x99]))
        XCTAssertGreaterThan(publishCount, 0)

        // Subcase B: Busy retry after Emergency Pass clears stale delayed-block shield.
        _ = try pass.resumeNow().get()
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var busyEnv = makeEnv()
        busyEnv.ledger = { self.shortLockLedger() }
        let busyApply = busyEnv.applyShield
        var busyRaced = false
        busyEnv.applyShield = { name, data in
            let ok = busyApply(name, data)
            if !busyRaced, name == FlintDelayedBlock.storeName, data != nil {
                busyRaced = true
                do {
                    self.advance(seconds: 15 * 60 + 1)
                    heldFD = try self.holdLedgerLock()
                } catch {
                    XCTFail("Failed to stage busy expiry race: \(error)")
                }
            }
            return ok
        }
        let busyReport = FlintDelayedBlockController(environment: busyEnv).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(busyRaced)
        XCTAssertEqual(busyReport.armed, 0)
        XCTAssertFalse(busyReport.failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName], "Busy exit after expiry must clear stale delayed-block shield")

        // Subcase C: Final-attempt revocation clears stale delayed-block shield immediately.
        XCTAssertTrue(controller().reconcile().failures.isEmpty)
        _ = try controller().trigger(scopeName: "Revoke", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        var revokeEnv = makeEnv()
        let revokeApply = revokeEnv.applyShield
        var revokeWrites = 0
        revokeEnv.applyShield = { name, data in
            if revokeWrites < 3 { self.authorizedEnforcement.toggle() }
            revokeWrites += 1
            return revokeApply(name, data)
        }
        let revokeReport = FlintDelayedBlockController(environment: revokeEnv).reconcile()
        XCTAssertEqual(revokeReport.armed, 0)
        XCTAssertFalse(revokeReport.failures.isEmpty)
        XCTAssertEqual(revokeWrites, 4)
        XCTAssertNil(shields[FlintDelayedBlock.storeName], "Revocation on final attempt must clear stale delayed-block shield")
    }

    func testDelayedBlockBusyFallbackPreservesResumedOrNewerValidBlock() throws {
        // Subcase A: Resumed valid block stays shielded when a racing writer hits busy fallback.
        _ = try controller().trigger(scopeName: "Resumed", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        let apply = env.applyShield
        var raced = false
        env.applyShield = { name, data in
            let ok = apply(name, data)
            if !raced, name == FlintDelayedBlock.storeName, data != nil {
                raced = true
                do { heldFD = try self.holdLedgerLock() }
                catch { XCTFail("Failed to lock ledger: \(error)") }
            }
            return ok
        }
        let report = FlintDelayedBlockController(environment: env).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(raced)
        XCTAssertEqual(report.armed, 0)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], original.selectionData)

        // Subcase B: A newer valid blocking owner is never cleared by an older writer's busy fallback.
        var newerSelection = FamilyActivitySelection()
        newerSelection.applicationTokens = [try fictionalRuleToken("newer-owner")]
        let newer = FlintDelayedBlock(
            scopeName: "Newer",
            selectionData: try JSONEncoder().encode(newerSelection),
            graceMinutes: 0,
            blockMinutes: 15,
            now: instant(),
            calendar: calendar
        )
        var newerEnv = makeEnv()
        newerEnv.ledger = { self.shortLockLedger() }
        let newerApply = newerEnv.applyShield
        var replaced = false
        newerEnv.applyShield = { name, data in
            let ok = newerApply(name, data)
            if !replaced, name == FlintDelayedBlock.storeName, data != nil {
                replaced = true
                do {
                    try self.ledger().transaction { $0.delayedBlock = newer }.get()
                    self.registered[newer.activityName] = FlintUsageCooldownRegistration.delayedBlockSpec(
                        for: newer,
                        at: self.instant()
                    )
                    self.shields[FlintDelayedBlock.storeName] = newer.selectionData
                    heldFD = try self.holdLedgerLock()
                } catch {
                    XCTFail("Failed to stage newer owner: \(error)")
                }
            }
            return ok
        }
        let newerReport = FlintDelayedBlockController(environment: newerEnv).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(replaced)
        XCTAssertEqual(newerReport.armed, 0)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], newer.selectionData)
    }

    func testTriggerFailureDuringEmergencyPassRetiresCreatedBlockAndNeverActivatesOnResume() throws {
        // Subcase A: Emergency Pass activates during trigger()'s reconcile() (while ensureMonitor runs).
        let healthy = FlintScheduleRule(
            id: "pass-anchor",
            name: "Workday",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18),
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let pass = emergencyPass()
        var env = makeEnv()
        let ensure = env.ensureMonitor
        var activatedPass = false
        env.ensureMonitor = { spec, calendar in
            if !activatedPass, spec.name.hasPrefix(FlintDelayedBlock.activityPrefix) {
                activatedPass = true
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "pass-during-trigger-a").get()
                } catch {
                    XCTFail("Expected Emergency Pass to activate: \(error)")
                }
            }
            return ensure(spec, calendar)
        }
        let resultA = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "DuringPassA", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15)
        XCTAssertTrue(activatedPass)
        XCTAssertEqual(resultA, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        XCTAssertNil(controller().status())
        let stateA = try ledger().peek().get().delayedBlock
        XCTAssertEqual(stateA?.finished, true)
        XCTAssertEqual(stateA?.needsRepair, false)

        // Resuming protection must never activate the failed trigger.
        _ = try pass.resumeNow().get()
        advance(seconds: 180)
        XCTAssertTrue(controller().reconcile().failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertNil(controller().status())

        // Subcase B: Emergency Pass activates right after trigger()'s reconcile() commits (at publishStatus).
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.triggerB.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var envB = makeEnv()
        let passB = emergencyPass()
        var triggeredPostReconcilePass = false
        envB.publishStatus = {
            if !triggeredPostReconcilePass {
                triggeredPostReconcilePass = true
                do {
                    let preview = try passB.preview().get()
                    _ = try passB.use(previewRevision: preview.revision, operationID: "pass-during-trigger-b").get()
                } catch {
                    XCTFail("Expected Emergency Pass right after reconcile: \(error)")
                }
            }
        }
        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "DuringPassB", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(triggeredPostReconcilePass)
        XCTAssertEqual(resultB, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        XCTAssertNil(controller().status())
        let stateB = try ledger().peek().get().delayedBlock
        XCTAssertEqual(stateB?.finished, true)
        XCTAssertEqual(stateB?.needsRepair, false)

        _ = try passB.resumeNow().get()
        XCTAssertTrue(controller().reconcile().failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
    }

    private func assertLedgerUnlockedForMonitorWork(file: StaticString = #filePath, line: UInt = #line) {
        let path = directory.appendingPathComponent("ledger.lock").path
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let acquired = flock(fd, LOCK_EX | LOCK_NB) == 0
        if acquired { flock(fd, LOCK_UN) }
        XCTAssertTrue(acquired, "Monitor work must never run while ledger.lock is held", file: file, line: line)
    }

    func testDelayedBlockExitPreserveDoesNotConfirmUnverifiedShieldAfterStaleClear() throws {
        // Subcase A (Unreadable ledger at exit, restored during recordHealth):
        // Concurrent arm + 3 stale clears + hide ledger at exit + restore during recordHealth
        // must NEVER yield .started on a nil shield; retry restores the shield first.
        let ledgerURL = directory.appendingPathComponent("ledger.json")
        let hiddenURL = directory.appendingPathComponent("ledger.json.hidden")
        defer {
            if FileManager.default.fileExists(atPath: hiddenURL.path),
               !FileManager.default.fileExists(atPath: ledgerURL.path) {
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
            }
        }
        var envA = makeEnv()
        let applyA = envA.applyShield
        let ensureA = envA.ensureMonitor
        var staleClearsA = 0
        var hidAtExitA = false
        var sawUnverifiedExitA = false
        var restoredAtHealthA = false
        let callerBSelection = try nineAppsSelection()
        var callerBObservedA: FlintDelayedBlockStatus?
        envA.ensureMonitor = { spec, cal in
            if staleClearsA < 3 { return false }
            return ensureA(spec, cal)
        }
        envA.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsA < 3 {
                staleClearsA += 1
                if staleClearsA == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    if case let .success(.alreadyActive(active)) = self.controller()
                        .trigger(scopeName: "CallerBPreserveA", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                        callerBObservedA = active
                    } else {
                        XCTFail("Expected Caller B to observe .alreadyActive")
                    }
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "PreserveHide \(staleClearsA)" }
                let ok = applyA(name, nil)
                if staleClearsA == 3 && !hidAtExitA {
                    hidAtExitA = true
                    try? FileManager.default.moveItem(at: ledgerURL, to: hiddenURL)
                }
                return ok
            }
            return applyA(name, data)
        }
        envA.recordHealth = { _, report in
            if hidAtExitA && !restoredAtHealthA {
                if report.failures.contains(where: { $0.reason.contains("shield on exit") }) {
                    sawUnverifiedExitA = true
                }
                restoredAtHealthA = true
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
            }
        }
        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "PreserveCase1A", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(hidAtExitA)
        XCTAssertTrue(sawUnverifiedExitA, "Exit .preserve due to unreadable ledger must report unverified exit")
        XCTAssertTrue(restoredAtHealthA)
        let observedA = try XCTUnwrap(callerBObservedA)
        guard case let .success(.started(startedA)) = resultA else {
            return XCTFail("After restoring ledger, retry must restore shield and return .started: \(resultA)")
        }
        XCTAssertEqual(startedA.id, observedA.id)
        XCTAssertFalse(startedA.needsRepair)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Must never return .started with nil shield")

        // Subcase B (Unavailable pass gate at exit after stale clear):
        // Exit .preserve due to gate == .unavailable must not confirm; when gate stays unavailable
        // on retry, trigger() returns .stateUnavailable and preserves Caller B's live arm.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case1Gate.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var envB = makeEnv()
        let applyB = envB.applyShield
        let ensureB = envB.ensureMonitor
        var staleClearsB = 0
        var poisonedGateB = false
        var sawUnverifiedExitB = false
        envB.ensureMonitor = { spec, cal in
            if staleClearsB < 3 { return false }
            return ensureB(spec, cal)
        }
        envB.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsB < 3 {
                staleClearsB += 1
                if staleClearsB == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "PreserveGate \(staleClearsB)" }
                let ok = applyB(name, nil)
                if staleClearsB == 3 && !poisonedGateB {
                    poisonedGateB = true
                    _ = self.ledger().transaction { $0.pass.usage = .unknown }
                }
                return ok
            }
            return applyB(name, data)
        }
        envB.recordHealth = { _, report in
            if poisonedGateB && report.failures.contains(where: { $0.reason.contains("shield on exit") }) {
                sawUnverifiedExitB = true
            }
        }
        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "PreserveCase1B", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(poisonedGateB)
        XCTAssertTrue(sawUnverifiedExitB, "Exit .preserve due to unavailable pass gate must report unverified exit")
        XCTAssertEqual(resultB, .failure(.stateUnavailable))
        let savedB = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertFalse(savedB.finished, "Unavailable pass gate must not destroy concurrent armed block")
        XCTAssertTrue(savedB.needsRepair, "Unverified exit must flag needsRepair")

        // Subcase C (Post-write .preserve in reconcileTouchedShieldOnExit):
        // After stale clears, exit writes applyShield(data) and ledger becomes unreadable right before
        // the post-write desiredDelayedShield() check -> must NOT count as settled confirmation.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case1PostWrite.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        let postLedgerURL = directory.appendingPathComponent("ledger.json")
        let postHiddenURL = directory.appendingPathComponent("ledger.json.hidden")
        defer {
            if FileManager.default.fileExists(atPath: postHiddenURL.path),
               !FileManager.default.fileExists(atPath: postLedgerURL.path) {
                try? FileManager.default.moveItem(at: postHiddenURL, to: postLedgerURL)
            }
        }
        _ = try controller().trigger(scopeName: "PostWritePreserve", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        var envC = makeEnv()
        let applyC = envC.applyShield
        let ensureC = envC.ensureMonitor
        var staleClearsC = 0
        var hidOnPostWrite = false
        envC.ensureMonitor = { spec, cal in
            if staleClearsC < 3 { return false }
            return ensureC(spec, cal)
        }
        envC.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if data == nil, staleClearsC < 3 {
                    staleClearsC += 1
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "PostWrite \(staleClearsC)" }
                    return applyC(name, nil)
                }
                if data != nil, staleClearsC == 3, !hidOnPostWrite {
                    hidOnPostWrite = true
                    let ok = applyC(name, data)
                    try? FileManager.default.moveItem(at: postLedgerURL, to: postHiddenURL)
                    return ok
                }
            }
            return applyC(name, data)
        }
        let reportC = FlintDelayedBlockController(environment: envC).reconcile()
        if FileManager.default.fileExists(atPath: postHiddenURL.path) {
            try? FileManager.default.moveItem(at: postHiddenURL, to: postLedgerURL)
        }
        XCTAssertTrue(hidOnPostWrite)
        XCTAssertTrue(
            reportC.failures.contains(where: { $0.reason.contains("shield on exit") }),
            "Post-write .preserve must not count as verified exit confirmation"
        )
    }

    func testTriggerLatchesInterveningPassAcrossResumedElapsedAndPendingApplicationWithoutBreakingDrain() throws {
        // Subcase A (Intervening Pass redeemed AND fully resumed during registeredActivities on first confirmation):
        // Even though gate is back to .enforcing and needsApplication == false by return, the
        // captured pass operation identity latches the pass and retires the interrupted creation.
        let healthy = FlintScheduleRule(
            id: "case2-anchor",
            name: "Workday",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18),
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let passA = emergencyPass()
        var envA = makeEnv()
        var committedA = false
        var redeemedAndResumedA = false
        envA.publishStatus = { committedA = true }
        envA.registeredActivities = {
            let observed = self.allInventory()
            if committedA && !redeemedAndResumedA {
                redeemedAndResumedA = true
                do {
                    let preview = try passA.preview().get()
                    _ = try passA.use(previewRevision: preview.revision, operationID: "case2-resumed-fast").get()
                    _ = try passA.resumeNow().get()
                } catch {
                    XCTFail("Expected pass use + resume during registeredActivities: \(error)")
                }
            }
            return observed
        }
        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "Case2Resumed", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(redeemedAndResumedA)
        XCTAssertEqual(resultA, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        let savedA = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertTrue(savedA.finished)
        XCTAssertFalse(savedA.needsRepair)

        // Subcase B (Intervening Pass + 3601s elapsed by return during .observeArmed):
        // Block lasts 120m (still active after 3601s), pass recovery has elapsed (isRecovering == false,
        // gate == .enforcing), yet captured pass identity must latch and retire interrupted creation.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case2Elapsed.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let passB = emergencyPass()
        var envB = makeEnv()
        var armBeforeRetireB = false
        var armedInRaceB = false
        var elapsedPassB = false
        envB.ensureMonitor = { _, _ in false }
        envB.publishStatus = {
            if !armedInRaceB { armBeforeRetireB = true }
        }
        let baseNowB = envB.clock.now
        envB.clock.now = {
            if armBeforeRetireB {
                armBeforeRetireB = false
                armedInRaceB = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
            }
            return baseNowB()
        }
        envB.registeredActivities = {
            if armedInRaceB && !elapsedPassB {
                elapsedPassB = true
                do {
                    let preview = try passB.preview().get()
                    _ = try passB.use(previewRevision: preview.revision, operationID: "case2-elapsed-3601").get()
                    self.advance(seconds: 3601)
                } catch {
                    XCTFail("Expected pass + 3601s elapsed during .observeArmed: \(error)")
                }
            }
            return self.allInventory()
        }
        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "Case2Elapsed", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 120)
        XCTAssertTrue(armedInRaceB)
        XCTAssertTrue(elapsedPassB)
        XCTAssertEqual(resultB, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        let savedB = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertTrue(savedB.finished)
        XCTAssertFalse(savedB.needsRepair)

        // Subcase C (Never confirm while emergencyRecovery.needsApplication(isRecovering: false),
        // while keeping recovery drain's own reconcile() working):
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case2Drain.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        var failResumeOnce = true
        let passC = emergencyPass { state, _ in
            try FlintEmergencyPassRuleEffects.resumeProtection(
                state: state,
                current: { try? self.ledger().peek().get() },
                rules: {
                    if failResumeOnce {
                        failResumeOnce = false
                        throw FlintEmergencyPassError.applying
                    }
                },
                cooldowns: { self.cooldownController().reconcile() },
                delayedBlock: { self.controller().reconcile() },
                finalize: { true }
            )
        }
        _ = try controller().trigger(scopeName: "DrainAnchor", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 120).get()
        let previewC = try passC.preview().get()
        _ = try passC.use(previewRevision: previewC.revision, operationID: "case2-drain-pending").get()
        advance(seconds: 3601)
        // First drain fails rules so resumePending stays true while isRecovering == false.
        XCTAssertEqual(passC.reconcile(), .failure(.applying))
        let pendingState = try ledger().peek().get()
        XCTAssertEqual(pendingState.emergencyRecovery?.needsApplication(isRecovering: false), true)
        // trigger() must refuse while emergencyRecovery.needsApplication(isRecovering: false).
        let blockedTrigger = controller()
            .trigger(scopeName: "BlockedDuringPendingDrain", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(blockedTrigger, .failure(.recoverySuspended))
        // Recovery drain's own reconcile() must still succeed and clear resumePending.
        let drained = try passC.reconcile().get()
        XCTAssertFalse(drained.needsApplication)
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, false)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // Subcase D (Pass + resume + newer replacement block during first confirmation):
        // Must latch pass, return .recoverySuspended, and never retire the newer replacement block.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case2Newer.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let passD = emergencyPass()
        var newerSelection = FamilyActivitySelection()
        newerSelection.applicationTokens = [try fictionalRuleToken("case2-newer-owner")]
        var newerID: UUID?
        var envD = makeEnv()
        var committedD = false
        var swappedD = false
        envD.publishStatus = { committedD = true }
        envD.registeredActivities = {
            let observed = self.allInventory()
            if committedD && !swappedD {
                swappedD = true
                do {
                    let preview = try passD.preview().get()
                    _ = try passD.use(previewRevision: preview.revision, operationID: "case2-pass-swap").get()
                    let scope = try passD.currentScope().get()
                    _ = try passD.disableCommitments(previewRevision: scope.revision, ruleIDs: [FlintDelayedBlock.commitmentID]).get()
                    _ = try passD.resumeNow().get()
                    XCTAssertTrue(self.controller().reconcile().failures.isEmpty)
                    let newer = try self.controller()
                        .trigger(scopeName: "NewerAfterPass", selection: newerSelection, graceMinutes: 0, blockMinutes: 15)
                        .get()
                    if case let .started(status) = newer { newerID = status.id }
                } catch {
                    XCTFail("Expected pass + replacement block: \(error)")
                }
            }
            return observed
        }
        let resultD = FlintDelayedBlockController(environment: envD)
            .trigger(scopeName: "Case2Replaced", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(swappedD)
        XCTAssertEqual(resultD, .failure(.recoverySuspended))
        let savedD = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedD.id, newerID)
        XCTAssertFalse(savedD.finished)
        XCTAssertFalse(savedD.needsRepair)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedD.selectionData)

        // Subcase E (Intervening Pass + full resume during .observeArmed's repair):
        // Worker B arms `created`, .observeArmed flickers once, then inside repair's ensureMonitor
        // an Emergency Pass redeems AND resumes completely. Captured pass identity must still latch
        // and retire the exact interrupted creation safely.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case2Repair.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let passE = emergencyPass()
        var envE = makeEnv()
        let ensureE = envE.ensureMonitor
        var stageArmE = false
        var armedE = false
        var flickeredE = false
        var passedInRepairE = false
        envE.ensureMonitor = { spec, cal in
            if !armedE { return false }
            if flickeredE && !passedInRepairE {
                passedInRepairE = true
                do {
                    let preview = try passE.preview().get()
                    _ = try passE.use(previewRevision: preview.revision, operationID: "case2-repair-resumed").get()
                    _ = try passE.resumeNow().get()
                } catch {
                    XCTFail("Expected pass + resume during .observeArmed repair: \(error)")
                }
            }
            return ensureE(spec, cal)
        }
        envE.publishStatus = {
            if !armedE { stageArmE = true }
        }
        let baseNowE = envE.clock.now
        envE.clock.now = {
            if stageArmE {
                stageArmE = false
                armedE = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
            }
            return baseNowE()
        }
        envE.registeredActivities = {
            if armedE && !flickeredE {
                flickeredE = true
                return self.unrelatedActivities
            }
            return self.allInventory()
        }
        let resultE = FlintDelayedBlockController(environment: envE)
            .trigger(scopeName: "Case2RepairPass", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(flickeredE)
        XCTAssertTrue(passedInRepairE)
        XCTAssertEqual(resultE, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        let savedE = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertTrue(savedE.finished)
        XCTAssertFalse(savedE.needsRepair)
    }

    func testRetireCreatedPreservesConcurrentAlreadyActiveArmOnGateUnavailableOrInconclusiveRepair() throws {
        // Subcase A (gate == .unavailable before retireCreated locks):
        // Must return .stateUnavailable and never destroy Caller B's verified .alreadyActive arm.
        let callerBSelection = try nineAppsSelection()
        var callerBObservedA: FlintDelayedBlockStatus?
        var envA = makeEnv()
        var stageGateUnavailableA = false
        var stagedA = false
        envA.ensureMonitor = { _, _ in false }
        envA.publishStatus = {
            if !stagedA { stageGateUnavailableA = true }
        }
        let baseNowA = envA.clock.now
        envA.clock.now = {
            if stageGateUnavailableA {
                stageGateUnavailableA = false
                stagedA = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
                if case let .success(.alreadyActive(active)) = self.controller()
                    .trigger(scopeName: "CallerBGateA", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                    callerBObservedA = active
                } else {
                    XCTFail("Expected Caller B to observe .alreadyActive")
                }
                _ = self.ledger().transaction { $0.pass.usage = .unknown }
            }
            return baseNowA()
        }
        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "Case3GateA", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(stagedA)
        let observedA = try XCTUnwrap(callerBObservedA)
        XCTAssertEqual(resultA, .failure(.stateUnavailable))
        let savedA = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedA.id, observedA.id)
        XCTAssertFalse(savedA.finished)
        XCTAssertFalse(savedA.needsRepair)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedA.selectionData)
        XCTAssertTrue(allInventory().contains(savedA.activityName))

        // Subcase B (gate == .unavailable during .observeArmed repair):
        // Inconclusive repair due to gate == .unavailable must return .stateUnavailable
        // immediately instead of falling through to preservePass=1 and destroying Caller B's live arm.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case3GateRepair.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var callerBObservedB: FlintDelayedBlockStatus?
        var envB = makeEnv()
        var stageArmB = false
        var armedB = false
        var flickeredAndPoisonedB = false
        var sawGateUnavailableHealthB = false
        envB.ensureMonitor = { _, _ in false }
        envB.publishStatus = {
            if !armedB { stageArmB = true }
        }
        let baseNowB = envB.clock.now
        envB.clock.now = {
            if stageArmB {
                stageArmB = false
                armedB = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
                if case let .success(.alreadyActive(active)) = self.controller()
                    .trigger(scopeName: "CallerBGateB", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                    callerBObservedB = active
                } else {
                    XCTFail("Expected Caller B to observe .alreadyActive")
                }
            }
            return baseNowB()
        }
        envB.registeredActivities = {
            if armedB && !flickeredAndPoisonedB {
                flickeredAndPoisonedB = true
                _ = self.ledger().transaction { $0.pass.usage = .unknown }
                return self.unrelatedActivities
            }
            return self.allInventory()
        }
        envB.recordHealth = { _, report in
            if flickeredAndPoisonedB
                && report.failures.contains(where: { $0.reason.contains("Emergency Pass gate unavailable") }) {
                sawGateUnavailableHealthB = true
            }
        }
        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "Case3GateRepair", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(flickeredAndPoisonedB)
        XCTAssertTrue(sawGateUnavailableHealthB)
        let observedB = try XCTUnwrap(callerBObservedB)
        XCTAssertEqual(resultB, .failure(.stateUnavailable))
        let savedB = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedB.id, observedB.id)
        XCTAssertFalse(savedB.finished)
        XCTAssertFalse(savedB.needsRepair)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedB.selectionData)
        XCTAssertTrue(allInventory().contains(savedB.activityName))

        // Subcase C (Exhausted retries during .observeArmed repair + unconfirmed recheck):
        // When .observeArmed repair exhausts retries and post-repair verification cannot confirm,
        // retireCreated must return .stateUnavailable and never fall through to preservePass=1
        // to destroy Caller B's live .alreadyActive arm.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case3Exhaust.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var callerBObservedC: FlintDelayedBlockStatus?
        var envC = makeEnv()
        let ensureC = envC.ensureMonitor
        var stageArmC = false
        var armedC = false
        var flickersC = 0
        var repairConflictsC = 0
        envC.ensureMonitor = { spec, cal in
            if !armedC { return false }
            if flickersC > 0 && repairConflictsC < 3 {
                repairConflictsC += 1
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ConflictRepair \(repairConflictsC)" }
            }
            return ensureC(spec, cal)
        }
        envC.publishStatus = {
            if !armedC { stageArmC = true }
        }
        let baseNowC = envC.clock.now
        envC.clock.now = {
            if stageArmC {
                stageArmC = false
                armedC = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
                if case let .success(.alreadyActive(active)) = self.controller()
                    .trigger(scopeName: "CallerBExhaust", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                    callerBObservedC = active
                } else {
                    XCTFail("Expected Caller B to observe .alreadyActive")
                }
            }
            return baseNowC()
        }
        envC.registeredActivities = {
            if armedC && flickersC < 2 {
                flickersC += 1
                return self.unrelatedActivities
            }
            return self.allInventory()
        }
        let resultC = FlintDelayedBlockController(environment: envC)
            .trigger(scopeName: "Case3Exhaust", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(flickersC, 2)
        XCTAssertEqual(repairConflictsC, 3)
        let observedC = try XCTUnwrap(callerBObservedC)
        XCTAssertEqual(resultC, .failure(.stateUnavailable))
        let savedC = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedC.id, observedC.id)
        XCTAssertFalse(savedC.finished)
        XCTAssertFalse(savedC.needsRepair)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedC.selectionData)
        XCTAssertTrue(allInventory().contains(savedC.activityName))
    }

    func testRetireCreatedSecondPassPreservesConcurrentRearmAfterTransientRepairFailure() throws {
        // After .observeArmed repair commits a transient failure (confirmedNonViable == true)
        // and continues to preservePass == 1, another worker re-arms the same block before the
        // second retirement transaction locks. The second pass must preserve that live arm
        // untouched and return .stateUnavailable instead of retiring and clearing it.
        let callerBSelection = try nineAppsSelection()
        var callerBObserved: FlintDelayedBlockStatus?
        var env = makeEnv()
        var publishCount = 0
        var stageInitialArm = false
        var initialArmed = false
        var flickered = false
        var stageSecondRearm = false
        var clocksAfterRepair = 0
        var secondRearmed = false
        env.ensureMonitor = { _, _ in false }
        env.publishStatus = {
            publishCount += 1
            if publishCount == 1 {
                stageInitialArm = true
            } else if flickered && !secondRearmed {
                stageSecondRearm = true
            }
        }
        let baseNow = env.clock.now
        env.clock.now = {
            if stageInitialArm {
                stageInitialArm = false
                initialArmed = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
                if case let .success(.alreadyActive(active)) = self.controller()
                    .trigger(scopeName: "CallerBRearm", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                    callerBObserved = active
                } else {
                    XCTFail("Expected Caller B to observe .alreadyActive")
                }
            } else if stageSecondRearm {
                clocksAfterRepair += 1
                // Clock 1: verifiedAcceptedStatus; Clock 2: checkInterveningPassNow;
                // Clock 3: replacedOrFinished (right before preservePass == 1 locks).
                if clocksAfterRepair == 3 {
                    stageSecondRearm = false
                    secondRearmed = true
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                }
            }
            return baseNow()
        }
        env.registeredActivities = {
            if initialArmed && !flickered {
                flickered = true
                return self.unrelatedActivities
            }
            return self.allInventory()
        }
        let result = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "SecondPassRearm", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(initialArmed)
        XCTAssertTrue(flickered)
        XCTAssertTrue(secondRearmed)
        let observed = try XCTUnwrap(callerBObserved)
        XCTAssertEqual(result, .failure(.stateUnavailable))
        let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved.id, observed.id)
        XCTAssertFalse(saved.finished)
        XCTAssertFalse(saved.needsRepair)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved.selectionData)
        XCTAssertTrue(allInventory().contains(saved.activityName))
    }

    func testStickyExitShieldUncertaintySurvivesBusyRetryAndChangedOwnerUntilFreshProvenWrite() throws {
        // Subcase A (Sticky across ledger.transaction busy on next retry):
        // First reconcile fails exit verification (ledger hidden at exit, restored in recordHealth),
        // then next retry hits ledger.transaction .busy (no shield write), and lock releases right after.
        // Sticky uncertainty must block .started on nil shield and return .stateUnavailable.
        let ledgerURL = directory.appendingPathComponent("ledger.json")
        let hiddenURL = directory.appendingPathComponent("ledger.json.hidden")
        defer {
            if FileManager.default.fileExists(atPath: hiddenURL.path),
               !FileManager.default.fileExists(atPath: ledgerURL.path) {
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
            }
        }
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var envA = makeEnv()
        envA.ledger = { self.shortLockLedger() }
        let applyA = envA.applyShield
        let ensureA = envA.ensureMonitor
        var staleClearsA = 0
        var hidAtExitA = false
        var armedLockForRetryA = false
        var sawBusyRetryA = false
        envA.ensureMonitor = { spec, cal in
            if staleClearsA < 3 { return false }
            return ensureA(spec, cal)
        }
        envA.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsA < 3 {
                staleClearsA += 1
                if staleClearsA == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "StickyBusy \(staleClearsA)" }
                let ok = applyA(name, nil)
                if staleClearsA == 3 && !hidAtExitA {
                    hidAtExitA = true
                    try? FileManager.default.moveItem(at: ledgerURL, to: hiddenURL)
                }
                return ok
            }
            return applyA(name, data)
        }
        envA.recordHealth = { _, report in
            if hidAtExitA && !armedLockForRetryA {
                armedLockForRetryA = true
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
                do { heldFD = try self.holdLedgerLock() }
                catch { XCTFail("Expected lock for busy retry: \(error)") }
            } else if armedLockForRetryA && !sawBusyRetryA && report.recordUnreadable == true {
                sawBusyRetryA = true
                if let fd = heldFD { self.releaseLedgerLock(fd); heldFD = nil }
            }
        }
        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "StickyBusyA", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(hidAtExitA)
        XCTAssertTrue(sawBusyRetryA)
        XCTAssertEqual(resultA, .failure(.stateUnavailable))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let savedA = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertFalse(savedA.finished, "Sticky uncertainty must not destroy concurrent armed block")
        XCTAssertTrue(savedA.needsRepair, "Sticky uncertainty must mark needsRepair")

        // Subcase B (Sticky across next no-write exhausted retry + alreadySettled returns .stateUnavailable):
        // First reconcile fails exit verification; retry exhausts retries before applyShield (no write);
        // another worker settles created before retireCreated locks -> alreadySettled with sticky
        // uncertainty must return .stateUnavailable, NOT .registrationFailed.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case4NoWrite.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        let ledgerURLB = directory.appendingPathComponent("ledger.json")
        let hiddenURLB = directory.appendingPathComponent("ledger.json.hidden")
        defer {
            if FileManager.default.fileExists(atPath: hiddenURLB.path),
               !FileManager.default.fileExists(atPath: ledgerURLB.path) {
                try? FileManager.default.moveItem(at: hiddenURLB, to: ledgerURLB)
            }
        }
        var envB = makeEnv()
        let applyB = envB.applyShield
        let ensureB = envB.ensureMonitor
        var staleClearsB = 0
        var hidAtExitB = false
        var restoredB = false
        var noWriteConflictsB = 0
        var settledBeforeRetireB = false
        envB.ensureMonitor = { spec, cal in
            if staleClearsB < 3 { return false }
            if restoredB && noWriteConflictsB < 3 {
                noWriteConflictsB += 1
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "NoWriteConflict \(noWriteConflictsB)" }
            }
            return ensureB(spec, cal)
        }
        envB.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsB < 3 {
                staleClearsB += 1
                if staleClearsB == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "StickyNoWrite \(staleClearsB)" }
                let ok = applyB(name, nil)
                if staleClearsB == 3 && !hidAtExitB {
                    hidAtExitB = true
                    try? FileManager.default.moveItem(at: ledgerURLB, to: hiddenURLB)
                }
                return ok
            }
            return applyB(name, data)
        }
        envB.recordHealth = { _, _ in
            if hidAtExitB && !restoredB {
                restoredB = true
                try? FileManager.default.moveItem(at: hiddenURLB, to: ledgerURLB)
            } else if noWriteConflictsB == 3 && !settledBeforeRetireB {
                settledBeforeRetireB = true
                _ = self.ledger().transaction { state in
                    state.delayedBlock?.finished = true
                    state.delayedBlock?.needsRepair = false
                }
            }
        }
        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "StickyNoWriteB", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(noWriteConflictsB, 3)
        XCTAssertTrue(settledBeforeRetireB)
        XCTAssertEqual(resultB, .failure(.stateUnavailable), "alreadySettled while shield uncertainty is sticky must return .stateUnavailable")

        // Subcase C (Unverified cleanup with changed owner returns .stateUnavailable, not .registrationFailed):
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case4CleanupOwner.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var newerSelection = FamilyActivitySelection()
        newerSelection.applicationTokens = [try fictionalRuleToken("case4-newer-owner")]
        var newerID: UUID?
        var envC = makeEnv()
        let applyC = envC.applyShield
        var initialFailedC = false
        var cleanupClearCountC = 0
        var swappedToNewerC = false
        envC.ensureMonitor = { _, _ in false }
        envC.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if !initialFailedC {
                    initialFailedC = true
                    return applyC(name, data)
                }
                if data == nil, cleanupClearCountC < 3 {
                    cleanupClearCountC += 1
                    if cleanupClearCountC == 1 && !swappedToNewerC {
                        swappedToNewerC = true
                        _ = self.ledger().transaction { state in
                            state.delayedBlock?.finished = true
                            state.delayedBlock?.needsRepair = false
                        }
                        do {
                            let newer = try self.controller()
                                .trigger(scopeName: "Case4Newer", selection: newerSelection, graceMinutes: 0, blockMinutes: 15)
                                .get()
                            if case let .started(status) = newer { newerID = status.id }
                        } catch {
                            XCTFail("Expected newer owner during cleanup: \(error)")
                        }
                    } else {
                        _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "CleanupRace \(cleanupClearCountC)" }
                    }
                    return applyC(name, nil)
                }
                // Fail exit restore for newer owner so cleanup leaves shield unverified.
                return false
            }
            return applyC(name, data)
        }
        let resultC = FlintDelayedBlockController(environment: envC)
            .trigger(scopeName: "Case4CleanupOwner", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(swappedToNewerC)
        XCTAssertEqual(resultC, .failure(.stateUnavailable), "Unverified cleanup with changed owner must return .stateUnavailable")
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.id, newerID)
    }

    func testDelayedBlockExitReconcileDoesNotTrustCachedWriteAcrossInterveningClear() throws {
        // Subcase A (Transient failure after intervening clear):
        // Attempt 0 applies data (previously cached as .applied(data)); intervening concurrent clear
        // wipes flint.db and Attempt 1 hits .busy without writing. Exit reconciler must NOT trust
        // Attempt 0's cached write: it performs a fresh write, retries once on transient false, and restores shield.
        _ = try controller().trigger(scopeName: "Case5Transient", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        let blockA = try XCTUnwrap(ledger().peek().get().delayedBlock)
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var envA = makeEnv()
        envA.ledger = { self.shortLockLedger() }
        let applyA = envA.applyShield
        var stagedInterveningClearA = false
        var freshExitWritesA = 0
        envA.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == blockA.selectionData {
                if !stagedInterveningClearA {
                    stagedInterveningClearA = true
                    let ok = applyA(name, data)
                    // Intervening concurrent clear wipes the OS shield and mutates state so Attempt 0
                    // retries, then holds ledger.lock so Attempt 1 exits via .busy without writing.
                    self.shields.removeValue(forKey: FlintDelayedBlock.storeName)
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "InterveningClearA" }
                    do { heldFD = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for Attempt 1 busy: \(error)") }
                    return ok
                }
                freshExitWritesA += 1
                if freshExitWritesA == 1 {
                    return false // transient failure on first fresh exit write
                }
            }
            return applyA(name, data)
        }
        let reportA = FlintDelayedBlockController(environment: envA).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(stagedInterveningClearA)
        XCTAssertEqual(freshExitWritesA, 2, "Exit reconciler must issue fresh writes instead of trusting Attempt 0's cached apply")
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], blockA.selectionData)
        XCTAssertFalse(reportA.failures.contains(where: { $0.reason.contains("shield on exit") }))

        // Subcase B (Permanent failure after intervening clear):
        // Same intervening clear after Attempt 0's apply, but fresh exit writes persistently return false.
        // Exit reconciler must perform bounded retries (3), report exit failure, and mark needsRepair == true.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.case5Persist.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        _ = try controller().trigger(scopeName: "Case5Persist", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        let blockB = try XCTUnwrap(ledger().peek().get().delayedBlock)
        var envB = makeEnv()
        envB.ledger = { self.shortLockLedger() }
        let applyB = envB.applyShield
        var stagedInterveningClearB = false
        var freshExitWritesB = 0
        envB.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == blockB.selectionData {
                if !stagedInterveningClearB {
                    stagedInterveningClearB = true
                    let ok = applyB(name, data)
                    self.shields.removeValue(forKey: FlintDelayedBlock.storeName)
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "InterveningClearB" }
                    do { heldFD = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for Attempt 1 busy: \(error)") }
                    return ok
                }
                freshExitWritesB += 1
                if freshExitWritesB == 3, let fd = heldFD {
                    // Release lock before exit's needsRepair persistence so needsRepair can be recorded.
                    self.releaseLedgerLock(fd)
                    heldFD = nil
                }
                return false
            }
            return applyB(name, data)
        }
        let reportB = FlintDelayedBlockController(environment: envB).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(stagedInterveningClearB)
        XCTAssertEqual(freshExitWritesB, 3, "Exit reconciler must perform 3 bounded fresh writes before failing")
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(reportB.failures.contains(where: { $0.reason.contains("shield on exit") }))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, true)
    }

    func testExitReconcileTransientMonitorOrAuthLossMarksActiveBlockingRuleNeedsRepairAndNeverClaimsHealthyStart() throws {
        // Subcase A (Trigger path - transient monitor loss during exit reconcile):
        // Worker B arms `created` (needsRepair == false); Caller A runs 3 stale clears with scopeName
        // conflicts, then sees `unrelatedActivities` for the 2 registeredActivities() reads inside
        // reconcileTouchedShieldOnExit() and `allInventory()` thereafter. Must NOT return
        // `.started(needsRepair: false)` over `shields["flint.db"] == nil`.
        var envMon = makeEnv()
        let applyMon = envMon.applyShield
        var staleClearsMon = 0
        var monFlickersRemaining = 0
        var monFlickersApplied = 0
        var armedIDMon: UUID?
        envMon.ensureMonitor = { _, _ in false }
        envMon.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsMon < 3 {
                staleClearsMon += 1
                if staleClearsMon == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    armedIDMon = try? self.ledger().peek().get().delayedBlock?.id
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ExitMonFlicker \(staleClearsMon)" }
                let ok = applyMon(name, nil)
                if staleClearsMon == 3 { monFlickersRemaining = 2 }
                return ok
            }
            return applyMon(name, data)
        }
        envMon.registeredActivities = {
            if monFlickersRemaining > 0 {
                monFlickersRemaining -= 1
                monFlickersApplied += 1
                return self.unrelatedActivities
            }
            return self.allInventory()
        }
        let resultMon = FlintDelayedBlockController(environment: envMon)
            .trigger(scopeName: "TriggerMonFlicker", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(monFlickersApplied, 2)
        XCTAssertEqual(resultMon, .failure(.stateUnavailable), "Must fail closed rather than return .started(needsRepair: false) over nil shield")
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let savedMon = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedMon.id, armedIDMon)
        XCTAssertFalse(savedMon.finished)
        XCTAssertTrue(savedMon.needsRepair)
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedMon.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)

        // Subcase B (Trigger path - transient auth loss during exit reconcile):
        // Same setup, except isAuthorizedForEnforcement() returns false during exit reconcile then true.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.exitAuthTrigger.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var envAuth = makeEnv()
        let applyAuth = envAuth.applyShield
        var staleClearsAuth = 0
        var authFlickersRemaining = 0
        var authFlickersApplied = 0
        var armedIDAuth: UUID?
        envAuth.ensureMonitor = { _, _ in false }
        envAuth.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsAuth < 3 {
                staleClearsAuth += 1
                if staleClearsAuth == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    armedIDAuth = try? self.ledger().peek().get().delayedBlock?.id
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ExitAuthFlicker \(staleClearsAuth)" }
                let ok = applyAuth(name, nil)
                if staleClearsAuth == 3 { authFlickersRemaining = 2 }
                return ok
            }
            return applyAuth(name, data)
        }
        envAuth.isAuthorizedForEnforcement = {
            if authFlickersRemaining > 0 {
                authFlickersRemaining -= 1
                authFlickersApplied += 1
                return false
            }
            return self.authorizedEnforcement
        }
        let resultAuth = FlintDelayedBlockController(environment: envAuth)
            .trigger(scopeName: "TriggerAuthFlicker", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(authFlickersApplied, 2)
        XCTAssertEqual(resultAuth, .failure(.stateUnavailable), "Auth flicker during exit clear must fail closed rather than return .started(needsRepair: false)")
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let savedAuth = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedAuth.id, armedIDAuth)
        XCTAssertFalse(savedAuth.finished)
        XCTAssertTrue(savedAuth.needsRepair)
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedAuth.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)

        // Subcase C (Standalone reconcile() path - transient monitor loss and auth loss during exit reconcile):
        // Active enforcing blocking rule must end with needsRepair == true (never needsRepair == false over nil shield).
        for variant in ["monitor", "auth"] {
            try? FileManager.default.removeItem(at: directory)
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.exitStandalone.\(variant).\(UUID())")
            marker = nil
            shields = [:]
            registered = [:]
            _ = try controller().trigger(scopeName: "Standalone-\(variant)", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
            let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
            XCTAssertFalse(original.needsRepair)
            var envS = makeEnv()
            let applyS = envS.applyShield
            var conflicts = 0
            var flickersRemaining = 0
            var flickersApplied = 0
            envS.applyShield = { name, data in
                if name == FlintDelayedBlock.storeName, conflicts < 3 {
                    conflicts += 1
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "StandaloneConflict \(conflicts)" }
                    let ok = applyS(name, data)
                    if conflicts == 3 { flickersRemaining = 2 }
                    return ok
                }
                return applyS(name, data)
            }
            if variant == "monitor" {
                envS.registeredActivities = {
                    if flickersRemaining > 0 {
                        flickersRemaining -= 1
                        flickersApplied += 1
                        return self.unrelatedActivities
                    }
                    return self.allInventory()
                }
            } else {
                envS.isAuthorizedForEnforcement = {
                    if flickersRemaining > 0 {
                        flickersRemaining -= 1
                        flickersApplied += 1
                        return false
                    }
                    return self.authorizedEnforcement
                }
            }
            let reportS = FlintDelayedBlockController(environment: envS).reconcile()
            XCTAssertEqual(flickersApplied, 2, "Expected 2 exit \(variant) flickers")
            XCTAssertNil(shields[FlintDelayedBlock.storeName])
            XCTAssertTrue(reportS.failures.contains(where: { $0.reason.contains("shield on exit") }))
            XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, true, "Standalone \(variant) loss must mark needsRepair == true")
            XCTAssertEqual(controller().reconcile().armed, 1)
            XCTAssertEqual(shields[FlintDelayedBlock.storeName], original.selectionData)
            XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
        }
    }

    func testTriggerMarksReplacedActiveOwnerNeedsRepairWhenExitRestoreFailsAndExitLockIsBusy() throws {
        // Caller A's stale clear wipes newer owner Block B (id != created.id), fails exit restore
        // while ledger.lock is held across reconcileTouchedShieldOnExit()'s needsRepair write,
        // and releases the lock before retireCreated() runs. retireCreated() must mark Block B's
        // needsRepair == true and return .stateUnavailable (never needsRepair == false over nil shield).
        var newerSelection = FamilyActivitySelection()
        newerSelection.applicationTokens = [try fictionalRuleToken("changed-owner-busy-exit")]
        var blockBID: UUID?
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }

        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        let apply = env.applyShield
        var staleClears = 0
        var failedExitRestores = 0
        var releasedBeforeRetire = false
        env.ensureMonitor = { _, _ in false }
        env.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if data == nil, staleClears < 3 {
                    staleClears += 1
                    if staleClears == 1 {
                        _ = self.ledger().transaction { state in
                            state.delayedBlock?.finished = true
                            state.delayedBlock?.needsRepair = false
                        }
                        do {
                            let startedB = try self.controller()
                                .trigger(scopeName: "NewerBlockB", selection: newerSelection, graceMinutes: 0, blockMinutes: 15)
                                .get()
                            if case let .started(statusB) = startedB { blockBID = statusB.id }
                        } catch {
                            XCTFail("Expected newer owner Block B to start: \(error)")
                        }
                    } else {
                        _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "BlockBConflict \(staleClears)" }
                    }
                    return apply(name, nil)
                }
                if data != nil {
                    failedExitRestores += 1
                    if failedExitRestores == 3 {
                        do { heldFD = try self.holdLedgerLock() }
                        catch { XCTFail("Expected ledger lock during exit restore failure: \(error)") }
                    }
                    return false
                }
            }
            return apply(name, data)
        }
        env.recordHealth = { _, _ in
            if failedExitRestores == 3, let fd = heldFD {
                self.releaseLedgerLock(fd)
                heldFD = nil
                releasedBeforeRetire = true
            }
        }

        let result = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "CallerABusyExit", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }

        XCTAssertEqual(failedExitRestores, 3)
        XCTAssertTrue(releasedBeforeRetire)
        XCTAssertEqual(result, .failure(.stateUnavailable))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let savedB = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedB.id, blockBID)
        XCTAssertFalse(savedB.finished)
        XCTAssertTrue(savedB.needsRepair, "Changed active owner must be marked needsRepair == true when shield was left unverified")
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedB.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }

    func testTriggerPreservesConcurrentArmAcrossNonApplyFailureExitPaths() throws {
        // Subcase 1a: transient `.preserve` x3 during exitLoop (clock.monotonic() == .nan ->
        // FlintPassRecoveryGate == .unavailable), both unlocked and under a busy exit lock.
        // Caller A must preserve taint so retry + retireCreated() keep Worker B's live armed
        // block and monitor (returning .stateUnavailable) instead of destroying it.
        for busyExitLock in [false, true] {
            try? FileManager.default.removeItem(at: directory)
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("FlintDelayedBlockTests.taint1a.\(busyExitLock).\(UUID())")
            marker = nil
            shields = [:]
            registered = [:]
            var heldFD1a: Int32?
            defer { if let fd = heldFD1a { releaseLedgerLock(fd) } }

            var env1a = makeEnv()
            env1a.ledger = { self.shortLockLedger() }
            let apply1a = env1a.applyShield
            var staleClears1a = 0
            var preserveReadsRemaining1a = 0
            var returnNanNext1a = false
            var nanReads1a = 0
            var releasedLock1a = false
            var armedID1a: UUID?
            env1a.ensureMonitor = { _, _ in false }
            env1a.applyShield = { name, data in
                if name == FlintDelayedBlock.storeName, data == nil, staleClears1a < 3 {
                    staleClears1a += 1
                    if staleClears1a == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        armedID1a = try? self.ledger().peek().get().delayedBlock?.id
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "PreserveX3 \(staleClears1a)" }
                    let ok = apply1a(name, nil)
                    if staleClears1a == 3 {
                        preserveReadsRemaining1a = 3
                        if busyExitLock {
                            do { heldFD1a = try self.holdLedgerLock() }
                            catch { XCTFail("Expected ledger lock for 1a busy exit: \(error)") }
                        }
                    }
                    return ok
                }
                return apply1a(name, data)
            }
            env1a.isAuthorizedForEnforcement = {
                if preserveReadsRemaining1a > 0 {
                    preserveReadsRemaining1a -= 1
                    returnNanNext1a = true
                }
                return self.authorizedEnforcement
            }
            env1a.clock.monotonic = {
                if returnNanNext1a {
                    returnNanNext1a = false
                    nanReads1a += 1
                    return .nan
                }
                return self.monotonic
            }
            env1a.recordHealth = { _, _ in
                if let fd = heldFD1a {
                    self.releaseLedgerLock(fd)
                    heldFD1a = nil
                    releasedLock1a = true
                }
            }

            let result1a = FlintDelayedBlockController(environment: env1a)
                .trigger(scopeName: "Taint1aPreserveX3", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
            if let fd = heldFD1a { releaseLedgerLock(fd); heldFD1a = nil }

            XCTAssertEqual(staleClears1a, 3)
            XCTAssertEqual(nanReads1a, 3)
            if busyExitLock {
                XCTAssertTrue(releasedLock1a, "1a(busy=true) must release held exit lock in recordHealth")
            }
            XCTAssertEqual(result1a, .failure(.stateUnavailable))
            let saved1a = try XCTUnwrap(ledger().peek().get().delayedBlock)
            XCTAssertEqual(saved1a.id, armedID1a)
            XCTAssertFalse(saved1a.finished, "1a(busy=\(busyExitLock)) must not retire Worker B's live armed block")
            XCTAssertTrue(saved1a.needsRepair)
            XCTAssertNotNil(registered[saved1a.activityName], "Worker B's monitor must stay registered")
            XCTAssertEqual(controller().reconcile().armed, 1)
            XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved1a.selectionData)
            XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
        }

        // Subcase 1b: 1-read `.unhealthyClear(created.id, wasHealthy: true)` -> applyShield(nil)
        // succeeds -> 2nd read returns `.preserve` -> iter 1..2 return `.preserve` (both with
        // unlocked exit transaction and under busy exit lock). Must keep taintedHealthyBlockID
        // and preserve Worker B's live armed block.
        for busyExitLock in [false, true] {
            try? FileManager.default.removeItem(at: directory)
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("FlintDelayedBlockTests.taint1b.\(busyExitLock).\(UUID())")
            marker = nil
            shields = [:]
            registered = [:]
            var heldFD: Int32?
            defer { if let fd = heldFD { releaseLedgerLock(fd) } }

            var env1b = makeEnv()
            env1b.ledger = { self.shortLockLedger() }
            let apply1b = env1b.applyShield
            var staleClears1b = 0
            var exitActive1b = false
            var exitAuthChecks1b = 0
            var flickerMonitorOnce1b = false
            var returnNanNext1b = false
            var nanReads1b = 0
            var exitClears1b = 0
            var releasedLock1b = false
            var armedID1b: UUID?
            env1b.ensureMonitor = { _, _ in false }
            env1b.applyShield = { name, data in
                if name == FlintDelayedBlock.storeName, data == nil {
                    if staleClears1b < 3 {
                        staleClears1b += 1
                        if staleClears1b == 1 {
                            XCTAssertEqual(self.controller().reconcile().armed, 1)
                            armedID1b = try? self.ledger().peek().get().delayedBlock?.id
                        }
                        _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "UnhealthyThenPreserve \(staleClears1b)" }
                        let ok = apply1b(name, nil)
                        if staleClears1b == 3 { exitActive1b = true }
                        return ok
                    } else if exitActive1b {
                        exitClears1b += 1
                        if busyExitLock, heldFD == nil {
                            do { heldFD = try self.holdLedgerLock() }
                            catch { XCTFail("Expected ledger lock for 1b busy exit: \(error)") }
                        }
                        return apply1b(name, nil)
                    }
                }
                return apply1b(name, data)
            }
            env1b.isAuthorizedForEnforcement = {
                if exitActive1b {
                    exitAuthChecks1b += 1
                    if exitAuthChecks1b == 1 {
                        flickerMonitorOnce1b = true
                    } else if exitAuthChecks1b <= 4 {
                        returnNanNext1b = true
                    }
                    if exitAuthChecks1b == 4 { exitActive1b = false }
                }
                return self.authorizedEnforcement
            }
            env1b.registeredActivities = {
                if flickerMonitorOnce1b {
                    flickerMonitorOnce1b = false
                    return self.unrelatedActivities
                }
                return self.allInventory()
            }
            env1b.clock.monotonic = {
                if returnNanNext1b {
                    returnNanNext1b = false
                    nanReads1b += 1
                    return .nan
                }
                return self.monotonic
            }
            env1b.recordHealth = { _, _ in
                if let fd = heldFD {
                    self.releaseLedgerLock(fd)
                    heldFD = nil
                    releasedLock1b = true
                }
            }

            let result1b = FlintDelayedBlockController(environment: env1b)
                .trigger(scopeName: "Taint1b", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
            if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }

            XCTAssertEqual(staleClears1b, 3)
            XCTAssertEqual(exitClears1b, 1)
            XCTAssertEqual(nanReads1b, 3)
            if busyExitLock {
                XCTAssertTrue(releasedLock1b, "1b(busy=true) must release held exit lock in recordHealth")
            }
            XCTAssertEqual(result1b, .failure(.stateUnavailable))
            let saved1b = try XCTUnwrap(ledger().peek().get().delayedBlock)
            XCTAssertEqual(saved1b.id, armedID1b)
            XCTAssertFalse(saved1b.finished, "1b(busy=\(busyExitLock)) must preserve Worker B's live armed block")
            XCTAssertTrue(saved1b.needsRepair)
            XCTAssertNotNil(registered[saved1b.activityName])
            XCTAssertEqual(controller().reconcile().armed, 1)
            XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved1b.selectionData)
            XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
        }

        // Subcase 1c: `.unhealthyClear(created.id, wasHealthy: true)` -> applyShield(nil) succeeds ->
        // 2nd read returns `.unhealthyClear(nil, false)` (`!authorized` + unavailable gate) while
        // ledger.lock is busy across exit's needsRepair transaction. Must preserve blockID taint.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintDelayedBlockTests.taint1c.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var heldFD1c: Int32?
        defer { if let fd = heldFD1c { releaseLedgerLock(fd) } }

        var env1c = makeEnv()
        env1c.ledger = { self.shortLockLedger() }
        let apply1c = env1c.applyShield
        var staleClears1c = 0
        var exitActive1c = false
        var exitAuthChecks1c = 0
        var exitClears1c = 0
        var returnNanNext1c = false
        var nanReads1c = 0
        var releasedLock1c = false
        var armedID1c: UUID?
        env1c.ensureMonitor = { _, _ in false }
        env1c.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil {
                if staleClears1c < 3 {
                    staleClears1c += 1
                    if staleClears1c == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        armedID1c = try? self.ledger().peek().get().delayedBlock?.id
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "NilUnhealthy \(staleClears1c)" }
                    let ok = apply1c(name, nil)
                    if staleClears1c == 3 { exitActive1c = true }
                    return ok
                } else if exitActive1c {
                    exitClears1c += 1
                    if heldFD1c == nil {
                        do { heldFD1c = try self.holdLedgerLock() }
                        catch { XCTFail("Expected ledger lock for 1c busy exit: \(error)") }
                    }
                    return apply1c(name, nil)
                }
            }
            return apply1c(name, data)
        }
        env1c.isAuthorizedForEnforcement = {
            if exitActive1c {
                exitAuthChecks1c += 1
                if exitAuthChecks1c == 1 {
                    return false
                } else if exitAuthChecks1c == 2 {
                    returnNanNext1c = true
                    exitActive1c = false
                    return false
                }
            }
            return self.authorizedEnforcement
        }
        env1c.clock.monotonic = {
            if returnNanNext1c {
                returnNanNext1c = false
                nanReads1c += 1
                return .nan
            }
            return self.monotonic
        }
        env1c.recordHealth = { _, _ in
            if let fd = heldFD1c {
                self.releaseLedgerLock(fd)
                heldFD1c = nil
                releasedLock1c = true
            }
        }

        let result1c = FlintDelayedBlockController(environment: env1c)
            .trigger(scopeName: "Taint1cNilFollowup", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD1c { releaseLedgerLock(fd); heldFD1c = nil }

        XCTAssertEqual(staleClears1c, 3)
        XCTAssertEqual(exitClears1c, 1)
        XCTAssertEqual(exitAuthChecks1c, 2)
        XCTAssertEqual(nanReads1c, 1)
        XCTAssertTrue(releasedLock1c)
        XCTAssertEqual(result1c, .failure(.stateUnavailable))
        let saved1c = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved1c.id, armedID1c)
        XCTAssertFalse(saved1c.finished, "1c must preserve Worker B's live armed block across nil follow-up + busy lock")
        XCTAssertTrue(saved1c.needsRepair)
        XCTAssertNotNil(registered[saved1c.activityName])
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved1c.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }

    func testTriggerMarksFinishedOwnersNeedsRepairWhenStaleShieldExitClearFailsUnderBusyLock() throws {
        // Subcase 2a: Caller A's stale non-nil applyShield(data) overwrites flint.db after a
        // replacement Block B has already finished cleanly (finished == true, needsRepair == false),
        // then exit clear fails while ledger.lock is busy across exit's needsRepair write.
        // retireCreated() must persist needsRepair = true on finished replacement Block B.
        var replacementSelection = FamilyActivitySelection()
        replacementSelection.applicationTokens = [try fictionalRuleToken("finished-replacement-2a")]
        var createdSelectionData2a: Data?
        var blockBID2a: UUID?
        var staged2a = false
        var failedExitClears2a = 0
        var releasedBeforeRetire2a = false
        var heldFD2a: Int32?
        defer { if let fd = heldFD2a { releaseLedgerLock(fd) } }

        var env2a = makeEnv()
        env2a.ledger = { self.shortLockLedger() }
        let apply2a = env2a.applyShield
        env2a.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if !staged2a, let data {
                    staged2a = true
                    createdSelectionData2a = data
                    _ = self.ledger().transaction { state in
                        state.delayedBlock?.finished = true
                        state.delayedBlock?.needsRepair = false
                    }
                    do {
                        let startedB = try self.controller()
                            .trigger(scopeName: "FinishedReplacementB", selection: replacementSelection, graceMinutes: 0, blockMinutes: 15)
                            .get()
                        if case let .started(statusB) = startedB { blockBID2a = statusB.id }
                    } catch {
                        XCTFail("Expected replacement Block B to start: \(error)")
                    }
                    self.advance(seconds: 15 * 60 + 5)
                    XCTAssertTrue(self.controller().reconcile().failures.isEmpty)
                    let ok = apply2a(name, data)
                    do { heldFD2a = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for 2a busy exit: \(error)") }
                    return ok
                }
                if staged2a, data == nil {
                    failedExitClears2a += 1
                    return false
                }
            }
            return apply2a(name, data)
        }
        env2a.recordHealth = { _, _ in
            if failedExitClears2a == 3, let fd = heldFD2a {
                self.releaseLedgerLock(fd)
                heldFD2a = nil
                releasedBeforeRetire2a = true
            }
        }

        let result2a = FlintDelayedBlockController(environment: env2a)
            .trigger(scopeName: "CallerAFinishedReplacement", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD2a { releaseLedgerLock(fd); heldFD2a = nil }

        XCTAssertTrue(staged2a)
        XCTAssertEqual(failedExitClears2a, 3)
        XCTAssertTrue(releasedBeforeRetire2a)
        XCTAssertEqual(result2a, .failure(.stateUnavailable))
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], createdSelectionData2a)
        let savedB2a = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedB2a.id, blockBID2a)
        XCTAssertTrue(savedB2a.finished)
        XCTAssertTrue(savedB2a.needsRepair, "Finished replacement owner must be marked needsRepair == true when stale shield remains unverified")
        XCTAssertEqual(controller().statusResult(), .failure(.stateUnavailable))
        XCTAssertTrue(controller().reconcile().failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
        XCTAssertEqual(controller().statusResult(), .success(nil))

        // Subcase 2b: Same stale non-nil applyShield(data) + failed exit clear under busy exit lock,
        // except `created` itself finished cleanly (finished == true, needsRepair == false).
        // retireCreated() must persist needsRepair = true on `created` and return .stateUnavailable.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintDelayedBlockTests.finishedSelf2b.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var createdSelectionData2b: Data?
        var createdID2b: UUID?
        var staged2b = false
        var failedExitClears2b = 0
        var healthRecords2b = 0
        var releasedBeforeRetire2b = false
        var heldFD2b: Int32?
        defer { if let fd = heldFD2b { releaseLedgerLock(fd) } }

        var env2b = makeEnv()
        env2b.ledger = { self.shortLockLedger() }
        let apply2b = env2b.applyShield
        env2b.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if !staged2b, let data {
                    staged2b = true
                    createdSelectionData2b = data
                    createdID2b = try? self.ledger().peek().get().delayedBlock?.id
                    self.advance(seconds: 15 * 60 + 5)
                    XCTAssertTrue(self.controller().reconcile().failures.isEmpty)
                    let ok = apply2b(name, data)
                    do { heldFD2b = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for 2b busy exit: \(error)") }
                    return ok
                }
                if staged2b, data == nil {
                    failedExitClears2b += 1
                    return false
                }
            }
            return apply2b(name, data)
        }
        env2b.recordHealth = { _, _ in
            healthRecords2b += 1
            if healthRecords2b == 2, let fd = heldFD2b {
                self.releaseLedgerLock(fd)
                heldFD2b = nil
                releasedBeforeRetire2b = true
            }
        }

        let result2b = FlintDelayedBlockController(environment: env2b)
            .trigger(scopeName: "CallerAFinishedSelf", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD2b { releaseLedgerLock(fd); heldFD2b = nil }

        XCTAssertTrue(staged2b)
        XCTAssertEqual(failedExitClears2b, 3)
        XCTAssertEqual(healthRecords2b, 2)
        XCTAssertTrue(releasedBeforeRetire2b)
        XCTAssertEqual(result2b, .failure(.stateUnavailable))
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], createdSelectionData2b)
        let saved2b = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved2b.id, createdID2b)
        XCTAssertTrue(saved2b.finished)
        XCTAssertTrue(saved2b.needsRepair, "Cleanly-finished self must be marked needsRepair == true when stale shield remains unverified")
        XCTAssertEqual(controller().statusResult(), .failure(.stateUnavailable))
        XCTAssertTrue(controller().reconcile().failures.isEmpty)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
        XCTAssertEqual(controller().statusResult(), .success(nil))
    }

    func testTriggerPreservesConcurrentArmAcrossBusyExitLockUnreadablePreserveAndFailedUnhealthyClear() throws {
        // F1a: unreadable-ledger `.preserve` x3 under a busy exit lock where ledger remains
        // unreadable across trigger()'s pre-Pass-2 peekedState and recovers right as Pass 2 starts.
        // trigger() must conservatively latch taintedHealthyCreated before Pass 2 so Pass 2's
        // ensureMonitor == false commit cannot cause retireCreated() to destroy Worker B's live arm.
        let ledgerURL = directory.appendingPathComponent("ledger.json")
        let hiddenURL = directory.appendingPathComponent("ledger.json.hidden")
        var heldFDA: Int32?
        defer {
            if let fd = heldFDA { releaseLedgerLock(fd) }
            if FileManager.default.fileExists(atPath: hiddenURL.path),
               !FileManager.default.fileExists(atPath: ledgerURL.path) {
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
            }
        }

        var envA = makeEnv()
        let applyA = envA.applyShield
        var staleClearsA = 0
        var hidLedgerA = false
        var pass1HealthA = false
        var restoredForPass2A = false
        var releasedLockA = false
        var armedIDA: UUID?
        envA.ledger = {
            // Runs when Pass 2 enters reconcileInternal(), strictly after trigger()'s pre-Pass-2
            // peekedState observed nil (unreadable ledger).
            if pass1HealthA && !restoredForPass2A {
                restoredForPass2A = true
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
            }
            return self.shortLockLedger()
        }
        envA.ensureMonitor = { _, _ in false }
        envA.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsA < 3 {
                staleClearsA += 1
                if staleClearsA == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    armedIDA = try? self.ledger().peek().get().delayedBlock?.id
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "F1UnreadableBusy \(staleClearsA)" }
                let ok = applyA(name, nil)
                if staleClearsA == 3 {
                    hidLedgerA = true
                    try? FileManager.default.moveItem(at: ledgerURL, to: hiddenURL)
                    do { heldFDA = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for F1a busy exit: \(error)") }
                }
                return ok
            }
            return applyA(name, data)
        }
        envA.recordHealth = { _, _ in
            if hidLedgerA && !pass1HealthA {
                pass1HealthA = true
                if let fd = heldFDA {
                    self.releaseLedgerLock(fd)
                    heldFDA = nil
                    releasedLockA = true
                }
            }
        }

        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "F1aUnreadableBusy", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFDA { releaseLedgerLock(fd); heldFDA = nil }

        XCTAssertTrue(hidLedgerA)
        XCTAssertTrue(releasedLockA)
        XCTAssertTrue(restoredForPass2A)
        XCTAssertEqual(resultA, .failure(.stateUnavailable))
        let savedA = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedA.id, armedIDA)
        XCTAssertFalse(savedA.finished, "F1a must preserve Worker B's live armed block")
        XCTAssertTrue(savedA.needsRepair)
        XCTAssertNotNil(registered[savedA.activityName])
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedA.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)

        // F1b: `.unhealthyClear(created.id, wasHealthy: true)` with `applyShield(nil) == false`
        // under a busy exit lock. Must capture taintedHealthyBlockID before applyShield(nil)
        // and preserve Worker B's live armed block across Pass 2.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintDelayedBlockTests.f1bUnhealthyFail.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var heldFDB: Int32?
        defer { if let fd = heldFDB { releaseLedgerLock(fd) } }

        var envB = makeEnv()
        envB.ledger = { self.shortLockLedger() }
        let applyB = envB.applyShield
        var staleClearsB = 0
        var exitActiveB = false
        var failedExitClearsB = 0
        var releasedLockB = false
        var armedIDB: UUID?
        envB.ensureMonitor = { _, _ in false }
        envB.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil {
                if staleClearsB < 3 {
                    staleClearsB += 1
                    if staleClearsB == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        armedIDB = try? self.ledger().peek().get().delayedBlock?.id
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "F1UnhealthyFail \(staleClearsB)" }
                    let ok = applyB(name, nil)
                    if staleClearsB == 3 {
                        exitActiveB = true
                        do { heldFDB = try self.holdLedgerLock() }
                        catch { XCTFail("Expected ledger lock for F1b busy exit: \(error)") }
                    }
                    return ok
                } else if exitActiveB {
                    failedExitClearsB += 1
                    if failedExitClearsB == 3 { exitActiveB = false }
                    return false
                }
            }
            return applyB(name, data)
        }
        envB.isAuthorizedForEnforcement = {
            if exitActiveB { return false }
            return self.authorizedEnforcement
        }
        envB.recordHealth = { _, _ in
            if let fd = heldFDB {
                self.releaseLedgerLock(fd)
                heldFDB = nil
                releasedLockB = true
            }
        }

        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "F1bUnhealthyNilFalse", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFDB { releaseLedgerLock(fd); heldFDB = nil }

        XCTAssertEqual(staleClearsB, 3)
        XCTAssertEqual(failedExitClearsB, 3)
        XCTAssertTrue(releasedLockB)
        XCTAssertEqual(resultB, .failure(.stateUnavailable))
        let savedB = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedB.id, armedIDB)
        XCTAssertFalse(savedB.finished, "F1b must preserve Worker B's live armed block")
        XCTAssertTrue(savedB.needsRepair)
        XCTAssertNotNil(registered[savedB.activityName])
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedB.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }

    func testTriggerPreservesConcurrentArmAcrossClearFailureApplyThenPreserveAndPostWriteUnhealthyClear() throws {
        // F2a: grace-phase `.clear` x3 failure (shouldShield == false, transient applyShield(nil) == false)
        // without a busy lock. Post-loop tx must record taintedHealthyBlockID so Pass 2 + retireCreated()
        // preserve Worker B's live grace-phase arm.
        var env2a = makeEnv()
        let apply2a = env2a.applyShield
        var staleClears2a = 0
        var failedExitClears2a = 0
        var armedID2a: UUID?
        env2a.ensureMonitor = { _, _ in false }
        env2a.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil {
                if staleClears2a < 3 {
                    staleClears2a += 1
                    if staleClears2a == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        armedID2a = try? self.ledger().peek().get().delayedBlock?.id
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "F2aGraceClear \(staleClears2a)" }
                    return apply2a(name, nil)
                } else if failedExitClears2a < 3 {
                    failedExitClears2a += 1
                    return false
                }
            }
            return apply2a(name, data)
        }

        let result2a = FlintDelayedBlockController(environment: env2a)
            .trigger(scopeName: "F2aGraceClear", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15)
        XCTAssertEqual(staleClears2a, 3)
        XCTAssertEqual(failedExitClears2a, 3)
        XCTAssertEqual(result2a, .failure(.stateUnavailable))
        let saved2a = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved2a.id, armedID2a)
        XCTAssertFalse(saved2a.finished, "F2a grace-phase .clear x3 failure must preserve Worker B's live armed block")
        XCTAssertTrue(saved2a.needsRepair)
        XCTAssertNotNil(registered[saved2a.activityName])
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)

        // F2b: transient iter-0 `applyShield(data) == false` followed by `.preserve` x2 (unlocked).
        // Earlier apply failure must NOT suppress taint from the subsequent non-apply failure.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintDelayedBlockTests.f2bApplyThenPreserve.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]

        var env2b = makeEnv()
        let apply2b = env2b.applyShield
        var staleClears2b = 0
        var failedExitApplies2b = 0
        var preserveReadsRemaining2b = 0
        var returnNanNext2b = false
        var nanReads2b = 0
        var armedID2b: UUID?
        env2b.ensureMonitor = { _, _ in false }
        env2b.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if data == nil, staleClears2b < 3 {
                    staleClears2b += 1
                    if staleClears2b == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        armedID2b = try? self.ledger().peek().get().delayedBlock?.id
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "F2bApplyPreserve \(staleClears2b)" }
                    return apply2b(name, nil)
                }
                if data != nil, staleClears2b == 3, failedExitApplies2b == 0 {
                    failedExitApplies2b += 1
                    preserveReadsRemaining2b = 2
                    return false
                }
            }
            return apply2b(name, data)
        }
        env2b.isAuthorizedForEnforcement = {
            if preserveReadsRemaining2b > 0 {
                preserveReadsRemaining2b -= 1
                returnNanNext2b = true
            }
            return self.authorizedEnforcement
        }
        env2b.clock.monotonic = {
            if returnNanNext2b {
                returnNanNext2b = false
                nanReads2b += 1
                return .nan
            }
            return self.monotonic
        }

        let result2b = FlintDelayedBlockController(environment: env2b)
            .trigger(scopeName: "F2bApplyThenPreserve", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(staleClears2b, 3)
        XCTAssertEqual(failedExitApplies2b, 1)
        XCTAssertEqual(nanReads2b, 2)
        XCTAssertEqual(result2b, .failure(.stateUnavailable))
        let saved2b = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved2b.id, armedID2b)
        XCTAssertFalse(saved2b.finished, "F2b iter-0 apply failure + .preserve must preserve Worker B's live armed block")
        XCTAssertTrue(saved2b.needsRepair)
        XCTAssertNotNil(registered[saved2b.activityName])
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved2b.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)

        // F2c: post-write `.unhealthyClear(latestID, true)` after `.apply(data)` succeeds, followed
        // by iter 1..2 `applyShield(data) == false` (unlocked). Must capture latestID taint on the
        // post-write unhealthy clear and preserve Worker B's live armed block.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintDelayedBlockTests.f2cPostWriteUnhealthy.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]

        var env2c = makeEnv()
        let apply2c = env2c.applyShield
        var staleClears2c = 0
        var exitApplyCalls2c = 0
        var flickerAfterApply2c = false
        var flickered2c = false
        var armedID2c: UUID?
        env2c.ensureMonitor = { _, _ in false }
        env2c.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if data == nil, staleClears2c < 3 {
                    staleClears2c += 1
                    if staleClears2c == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        armedID2c = try? self.ledger().peek().get().delayedBlock?.id
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "F2cPostWrite \(staleClears2c)" }
                    return apply2c(name, nil)
                }
                if data != nil, staleClears2c == 3 {
                    exitApplyCalls2c += 1
                    if exitApplyCalls2c == 1 {
                        let ok = apply2c(name, data)
                        flickerAfterApply2c = true
                        return ok
                    }
                    return false
                }
            }
            return apply2c(name, data)
        }
        env2c.registeredActivities = {
            if flickerAfterApply2c {
                flickerAfterApply2c = false
                flickered2c = true
                return self.unrelatedActivities
            }
            return self.allInventory()
        }

        let result2c = FlintDelayedBlockController(environment: env2c)
            .trigger(scopeName: "F2cPostWriteUnhealthy", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(staleClears2c, 3)
        XCTAssertEqual(exitApplyCalls2c, 3)
        XCTAssertTrue(flickered2c)
        XCTAssertEqual(result2c, .failure(.stateUnavailable))
        let saved2c = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved2c.id, armedID2c)
        XCTAssertFalse(saved2c.finished, "F2c post-write .unhealthyClear must preserve Worker B's live armed block")
        XCTAssertTrue(saved2c.needsRepair)
        XCTAssertNotNil(registered[saved2c.activityName])
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved2c.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }

    func testRetireCreatedPersistsNeedsRepairOnGateUnavailableAndPendingRecoveryWhenShieldUnverified() throws {
        // F3a: `gate == .unavailable` in retireCreated() while shieldUnverified == true and
        // pending.needsRepair == false (exit post-loop tx was skipped under busy lock).
        // Must persist needsRepair = true before returning .unavailable so statusResult()
        // never reports .success(needsRepair: false) over an empty shield.
        var heldFDA: Int32?
        defer { if let fd = heldFDA { releaseLedgerLock(fd) } }

        var envA = makeEnv()
        envA.ledger = { self.shortLockLedger() }
        let applyA = envA.applyShield
        var staleClearsA = 0
        var poisonedGateA = false
        var releasedLockA = false
        var armedIDA: UUID?
        envA.ensureMonitor = { _, _ in false }
        envA.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsA < 3 {
                staleClearsA += 1
                if staleClearsA == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    armedIDA = try? self.ledger().peek().get().delayedBlock?.id
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "F3aGate \(staleClearsA)" }
                let ok = applyA(name, nil)
                if staleClearsA == 3 {
                    poisonedGateA = true
                    _ = self.ledger().transaction { $0.pass.usage = .unknown }
                    do { heldFDA = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for F3a busy exit: \(error)") }
                }
                return ok
            }
            return applyA(name, data)
        }
        envA.recordHealth = { _, _ in
            if poisonedGateA, let fd = heldFDA {
                self.releaseLedgerLock(fd)
                heldFDA = nil
                releasedLockA = true
            }
        }

        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "F3aGateUnavailable", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFDA { releaseLedgerLock(fd); heldFDA = nil }

        XCTAssertTrue(poisonedGateA)
        XCTAssertTrue(releasedLockA)
        XCTAssertEqual(resultA, .failure(.stateUnavailable))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let savedA = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedA.id, armedIDA)
        XCTAssertFalse(savedA.finished)
        XCTAssertTrue(savedA.needsRepair, "F3a must persist needsRepair = true on gate == .unavailable")
        let statusA = try XCTUnwrap(try controller().statusResult().get())
        XCTAssertTrue(statusA.needsRepair, "statusResult() must never return needsRepair: false over an empty shield")

        try ledger().transaction { $0.pass.usage = .neverUsed }.get()
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], savedA.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)

        // F3b: `pendingRecoveryApp == true` in retireCreated() while shieldUnverified == true and
        // pending.needsRepair == false (same prior pass operationID with resumePending flipped true).
        // Must persist needsRepair = true before returning .unavailable.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintDelayedBlockTests.f3bPendingRecovery.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]

        let healthy = FlintScheduleRule(
            id: "f3b-anchor",
            name: "Workday",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18),
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let passB = emergencyPass()
        let previewB = try passB.preview().get()
        _ = try passB.use(previewRevision: previewB.revision, operationID: "f3b-prior-pass").get()
        _ = try passB.resumeNow().get()
        advance(seconds: 3700)
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.needsApplication(isRecovering: false), false)

        var heldFDB: Int32?
        defer { if let fd = heldFDB { releaseLedgerLock(fd) } }
        var envB = makeEnv()
        envB.ledger = { self.shortLockLedger() }
        let applyB = envB.applyShield
        var staleClearsB = 0
        var preserveReadsRemainingB = 0
        var returnNanNextB = false
        var healthCallsAfterExitB = 0
        var flippedRecoveryPendingB = false
        var armedIDB: UUID?
        envB.ensureMonitor = { _, _ in false }
        envB.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil, staleClearsB < 3 {
                staleClearsB += 1
                if staleClearsB == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    armedIDB = try? self.ledger().peek().get().delayedBlock?.id
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "F3bPending \(staleClearsB)" }
                let ok = applyB(name, nil)
                if staleClearsB == 3 {
                    preserveReadsRemainingB = 3
                    do { heldFDB = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for F3b busy exit: \(error)") }
                }
                return ok
            }
            return applyB(name, data)
        }
        envB.isAuthorizedForEnforcement = {
            if preserveReadsRemainingB > 0 {
                preserveReadsRemainingB -= 1
                returnNanNextB = true
            }
            return self.authorizedEnforcement
        }
        envB.clock.monotonic = {
            if returnNanNextB {
                returnNanNextB = false
                return .nan
            }
            return self.monotonic
        }
        envB.recordHealth = { _, _ in
            if staleClearsB == 3 {
                healthCallsAfterExitB += 1
                // Keep lock held across Pass 2 so Pass 2 fails transaction (.busy) without touching shield,
                // then release lock and flip resumePending = true before retireCreated() runs.
                if healthCallsAfterExitB == 2, let fd = heldFDB {
                    self.releaseLedgerLock(fd)
                    heldFDB = nil
                    flippedRecoveryPendingB = true
                    _ = self.ledger().transaction { $0.emergencyRecovery?.resumePending = true }
                }
            }
        }

        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "F3bPendingRecovery", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFDB { releaseLedgerLock(fd); heldFDB = nil }

        XCTAssertTrue(flippedRecoveryPendingB)
        XCTAssertEqual(resultB, .failure(.stateUnavailable))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let savedB = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(savedB.id, armedIDB)
        XCTAssertFalse(savedB.finished)
        XCTAssertTrue(savedB.needsRepair, "F3b must persist needsRepair = true on pendingRecoveryApp")
        let statusB = try XCTUnwrap(try controller().statusResult().get())
        XCTAssertTrue(statusB.needsRepair, "statusResult() must never return needsRepair: false over an empty shield")
    }

    func testRunRetirementCleanupLatchesNeedsRepairOnReplacementTakeoverUnderBusyExitLock() throws {
        // R1: During runRetirementCleanup(), a replacement owner takes over cleanly while Caller A's
        // stale clear wipes flint.db and cleanup's exit restore fails under a busy exit lock (skipping
        // exit's post-loop needsRepair write). Before returning .unconfirmed, runRetirementCleanup()
        // must latch needsRepair = true on the replacement owner.
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var newerSelection = FamilyActivitySelection()
        newerSelection.applicationTokens = [try fictionalRuleToken("r1-newer-owner")]
        var newerID: UUID?

        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        let apply = env.applyShield
        var initialWriteDone = false
        var swappedDuringCleanup = false
        var failedExitRestores = 0
        var releasedLock = false
        env.ensureMonitor = { _, _ in false }
        env.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if !initialWriteDone {
                    initialWriteDone = true
                    return apply(name, data)
                }
                if data == nil, !swappedDuringCleanup {
                    swappedDuringCleanup = true
                    _ = self.ledger().transaction { state in
                        state.delayedBlock?.finished = true
                        state.delayedBlock?.needsRepair = false
                    }
                    do {
                        let newer = try self.controller()
                            .trigger(scopeName: "R1Newer", selection: newerSelection, graceMinutes: 0, blockMinutes: 15)
                            .get()
                        if case let .started(status) = newer { newerID = status.id }
                    } catch {
                        XCTFail("Expected replacement owner during cleanup: \(error)")
                    }
                    let ok = apply(name, nil)
                    do { heldFD = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for R1 busy exit: \(error)") }
                    return ok
                }
                if swappedDuringCleanup, data != nil {
                    failedExitRestores += 1
                    return false
                }
            }
            return apply(name, data)
        }
        env.recordHealth = { _, _ in
            if swappedDuringCleanup, let fd = heldFD {
                self.releaseLedgerLock(fd)
                heldFD = nil
                releasedLock = true
            }
        }

        let result = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "R1CallerA", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }

        XCTAssertTrue(swappedDuringCleanup)
        XCTAssertEqual(failedExitRestores, 3)
        XCTAssertTrue(releasedLock)
        XCTAssertEqual(result, .failure(.stateUnavailable))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved.id, newerID)
        XCTAssertFalse(saved.finished)
        XCTAssertTrue(saved.needsRepair, "R1 must latch needsRepair = true on replacement owner when shieldUnverified")
        let status = try XCTUnwrap(try controller().statusResult().get())
        XCTAssertTrue(status.needsRepair, "statusResult() must report needsRepair: true over empty shield")
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }

    func testObserveArmedRepairBusyExitLockLatchesNeedsRepair() throws {
        // Sister site to R1: Pass 1 commits needsRepair = true (skipping Pass 2), Worker B arms
        // created cleanly before retireCreated(), confirmLiveStart misses on a 1-shot monitor
        // flicker, and repairOutcome wipes flint.db then fails exit restore under a busy ledger
        // lock (skipping exit's post-loop needsRepair write). Before returning .unconfirmed from
        // .observeArmed, retireCreated() must latch needsRepair = true on the unshielded block.
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }

        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        let apply = env.applyShield
        let readMonitors = env.registeredActivities
        var recordHealthCalls = 0
        var workerBArmed = false
        var flickerCount = 0
        var wipedInRepair = false
        var failedExitRestores = 0
        var releasedLock = false

        env.ensureMonitor = { _, _ in false }
        env.registeredActivities = {
            if workerBArmed && flickerCount < 2 {
                flickerCount += 1
                return []
            }
            return readMonitors()
        }
        env.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, workerBArmed {
                if data == nil, !wipedInRepair {
                    wipedInRepair = true
                    let ok = apply(name, nil)
                    do { heldFD = try self.holdLedgerLock() }
                    catch { XCTFail("Expected ledger lock for observeArmed busy exit: \(error)") }
                    return ok
                }
                if wipedInRepair, data != nil {
                    failedExitRestores += 1
                    return false
                }
            }
            return apply(name, data)
        }
        env.recordHealth = { _, _ in
            recordHealthCalls += 1
            if recordHealthCalls == 1 {
                let bReport = self.controller().reconcile()
                XCTAssertEqual(bReport.armed, 1)
                workerBArmed = true
            } else if wipedInRepair, let fd = heldFD {
                self.releaseLedgerLock(fd)
                heldFD = nil
                releasedLock = true
            }
        }

        let result = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "ObserveArmedSister", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }

        XCTAssertTrue(workerBArmed)
        XCTAssertEqual(flickerCount, 2)
        XCTAssertTrue(wipedInRepair)
        XCTAssertEqual(failedExitRestores, 3)
        XCTAssertTrue(releasedLock)
        XCTAssertEqual(result, .failure(.stateUnavailable))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertFalse(saved.finished)
        XCTAssertTrue(saved.needsRepair, "retireCreated .observeArmed .unconfirmed must latch needsRepair = true")
        let status = try XCTUnwrap(try controller().statusResult().get())
        XCTAssertTrue(status.needsRepair, "statusResult() must never report needsRepair: false over an empty shield")
        XCTAssertEqual(controller().reconcile().armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }

    func testTriggerPreservesConcurrentArmAcrossTransientRecheckFailureAndRetiresOnPersistentMonitorLoss() throws {
        // Subcase A (RB-2a transient monitor flicker when report.armed == 0):
        // Caller A exhausts retries while Worker B arms `created` and Caller B observes `.alreadyActive`.
        // One transient monitor flicker during Caller A's recheck must still preserve Caller B's live block.
        var envA = makeEnv()
        let applyA = envA.applyShield
        let inventoryA = envA.registeredActivities
        var racedWritesA = 0
        var flickerPending = false
        var flickered = false
        let callerBSelection = try nineAppsSelection()
        var callerBObservedA: FlintDelayedBlockStatus?
        envA.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data != nil, racedWritesA < 3 {
                racedWritesA += 1
                if racedWritesA == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    if case let .success(.alreadyActive(active)) = self.controller()
                        .trigger(scopeName: "CallerB", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                        callerBObservedA = active
                    } else {
                        XCTFail("Expected Caller B to observe .alreadyActive")
                    }
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ArmedFlicker \(racedWritesA)" }
            }
            return applyA(name, data)
        }
        envA.publishStatus = {
            if racedWritesA == 3 && !flickered {
                flickerPending = true
            }
        }
        envA.registeredActivities = {
            self.assertLedgerUnlockedForMonitorWork()
            if flickerPending {
                flickerPending = false
                flickered = true
                return self.unrelatedActivities
            }
            return inventoryA()
        }

        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "TransientRecheck", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(flickered)
        let observedA = try XCTUnwrap(callerBObservedA)
        guard case let .success(.started(startedA)) = resultA else {
            return XCTFail("Transient recheck failure must preserve Caller B's live block: \(resultA)")
        }
        XCTAssertEqual(startedA.id, observedA.id)
        XCTAssertFalse(startedA.needsRepair)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.count, 1)

        // Subcase A2 (RB-2a transient ledger.peek() failure when report.armed == 0):
        // Temporarily hide ledger.json right after Caller A's reconcile() exhausts retries so
        // verifiedAcceptedStatus()'s peek fails transiently, then restore on repair's recordHealth.
        // Caller A must still preserve Caller B's live block instead of tearing it down.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.rb2aPeek.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        let ledgerURL = directory.appendingPathComponent("ledger.json")
        let hiddenURL = directory.appendingPathComponent("ledger.json.hidden")
        defer {
            if FileManager.default.fileExists(atPath: hiddenURL.path),
               !FileManager.default.fileExists(atPath: ledgerURL.path) {
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
            }
        }
        var envPeek = makeEnv()
        let applyPeek = envPeek.applyShield
        var racedWritesPeek = 0
        var hidLedgerOnce = false
        var restoredLedgerOnce = false
        var callerBObservedPeek: FlintDelayedBlockStatus?
        envPeek.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data != nil, racedWritesPeek < 3 {
                racedWritesPeek += 1
                if racedWritesPeek == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    if case let .success(.alreadyActive(active)) = self.controller()
                        .trigger(scopeName: "CallerBPeek", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                        callerBObservedPeek = active
                    } else {
                        XCTFail("Expected Caller B to observe .alreadyActive before transient peek failure")
                    }
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ArmedPeek \(racedWritesPeek)" }
            }
            return applyPeek(name, data)
        }
        envPeek.publishStatus = {
            if racedWritesPeek == 3 && !hidLedgerOnce {
                hidLedgerOnce = true
                try? FileManager.default.moveItem(at: ledgerURL, to: hiddenURL)
            }
        }
        envPeek.recordHealth = { _, report in
            if hidLedgerOnce && !restoredLedgerOnce && report.recordUnreadable == true {
                restoredLedgerOnce = true
                try? FileManager.default.moveItem(at: hiddenURL, to: ledgerURL)
            }
        }
        let resultPeek = FlintDelayedBlockController(environment: envPeek)
            .trigger(scopeName: "TransientPeek", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(hidLedgerOnce)
        XCTAssertTrue(restoredLedgerOnce)
        let observedPeek = try XCTUnwrap(callerBObservedPeek)
        guard case let .success(.started(startedPeek)) = resultPeek else {
            return XCTFail("Transient ledger.peek() failure must preserve Caller B's live block: \(resultPeek)")
        }
        XCTAssertEqual(startedPeek.id, observedPeek.id)
        XCTAssertFalse(startedPeek.needsRepair)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.count, 1)

        // Subcase B (RB-2a persistent monitor loss when report.armed == 0):
        // Monitor disappears after Caller A's reconcile() and repair cannot re-register it ->
        // must retire cleanly rather than return false .started with needsRepair == true.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.rb2aPersist.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var envB = makeEnv()
        let applyB = envB.applyShield
        let ensureB = envB.ensureMonitor
        var racedWritesB = 0
        var dropAndBlock = false
        envB.ensureMonitor = { spec, cal in
            self.assertLedgerUnlockedForMonitorWork()
            if dropAndBlock { return false }
            return ensureB(spec, cal)
        }
        envB.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data != nil, racedWritesB < 3 {
                racedWritesB += 1
                if racedWritesB == 1 {
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                }
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ArmedPersistDrop \(racedWritesB)" }
            }
            return applyB(name, data)
        }
        envB.publishStatus = {
            if racedWritesB == 3 && !dropAndBlock {
                dropAndBlock = true
                self.registered = self.registered.filter { !$0.key.hasPrefix(FlintDelayedBlock.activityPrefix) }
            }
        }
        envB.registeredActivities = {
            self.assertLedgerUnlockedForMonitorWork()
            return self.allInventory()
        }

        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "PersistentDropRB2a", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(dropAndBlock)
        XCTAssertEqual(resultB, .failure(.registrationFailed))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        XCTAssertNil(controller().status())
    }

    func testTriggerPreservesConcurrentArmAcrossTOCTOUWithoutMonitorWorkUnderLockAndRetiresOnSuspension() throws {
        // Subcase A (RB-2b TOCTOU race): Caller A's reconcile() commits needsRepair == true (armed == 0)
        // so verifiedAcceptedStatus() returns nil. Before retireCreated() locks, Worker B arms `created`
        // and Caller B observes `.alreadyActive`. retireCreated() must preserve it with zero monitor IPC under lock.
        var envA = makeEnv()
        var armBeforeRetire = false
        var armedInRace = false
        let callerBSelection = try nineAppsSelection()
        var callerBObserved: FlintDelayedBlockStatus?
        envA.ensureMonitor = { _, _ in
            self.assertLedgerUnlockedForMonitorWork()
            return false
        }
        envA.registeredActivities = {
            self.assertLedgerUnlockedForMonitorWork()
            return self.allInventory()
        }
        envA.stopMonitors = { names in
            self.assertLedgerUnlockedForMonitorWork()
            for name in names { self.registered.removeValue(forKey: name) }
        }
        envA.publishStatus = {
            if !armedInRace {
                armBeforeRetire = true
            }
        }
        let baseNow = envA.clock.now
        envA.clock.now = {
            if armBeforeRetire {
                armBeforeRetire = false
                armedInRace = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
                if case let .success(.alreadyActive(active)) = self.controller()
                    .trigger(scopeName: "CallerB", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                    callerBObserved = active
                } else {
                    XCTFail("Expected Caller B to observe .alreadyActive during TOCTOU race")
                }
            }
            return baseNow()
        }

        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "TOCTOUArm", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(armedInRace)
        let observed = try XCTUnwrap(callerBObserved)
        guard case let .success(.started(started)) = resultA else {
            return XCTFail("RB-2b TOCTOU race must preserve Caller B's live block: \(resultA)")
        }
        XCTAssertEqual(started.id, observed.id)
        XCTAssertFalse(started.needsRepair)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.count, 1)

        // Subcase B (Suspension during TOCTOU / resume after suspended reconcile):
        // Emergency Pass activates during trigger()'s reconcile() (setting suspendedUntil and leaving shield empty),
        // then resumes right before retireCreated(). trigger() must still retire and return .recoverySuspended,
        // never returning a false .started over an empty shield or leaving the block silently armed.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.rb2bSuspend.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        let healthy = FlintScheduleRule(
            id: "rb2b-pass-anchor",
            name: "Workday",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18),
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let pass = emergencyPass()
        var envB = makeEnv()
        let ensureB = envB.ensureMonitor
        var activatedPass = false
        var resumedBeforeRetire = false
        envB.ensureMonitor = { spec, cal in
            self.assertLedgerUnlockedForMonitorWork()
            if !activatedPass, spec.name.hasPrefix(FlintDelayedBlock.activityPrefix) {
                activatedPass = true
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "rb2b-suspend-race").get()
                } catch {
                    XCTFail("Expected Emergency Pass to activate: \(error)")
                }
            }
            return ensureB(spec, cal)
        }
        envB.publishStatus = {
            if activatedPass && !resumedBeforeRetire {
                resumedBeforeRetire = true
                do {
                    _ = try pass.resumeNow().get()
                } catch {
                    XCTFail("Expected Emergency Pass to resume: \(error)")
                }
            }
        }
        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "SuspendThenResume", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(activatedPass)
        XCTAssertTrue(resumedBeforeRetire)
        XCTAssertEqual(resultB, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        XCTAssertNil(controller().status())
        let savedB = try ledger().peek().get().delayedBlock
        XCTAssertEqual(savedB?.finished, true)
        XCTAssertEqual(savedB?.needsRepair, false)

        // Subcase C (Emergency Pass activates during post-lock monitor check after .observeArmed):
        // Worker B arms `created` before retireCreated() locks; .observeArmed returns outside the lock;
        // Emergency Pass activates during registeredActivities() before confirmPreservedArmed finishes.
        // trigger() must refuse false .started, retire `created`, and return .recoverySuspended.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.rb2bMidObserve.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let passC = emergencyPass()
        var envC = makeEnv()
        var armBeforeRetireC = false
        var armedInRaceC = false
        var suspendedDuringObserveC = false
        envC.ensureMonitor = { _, _ in
            self.assertLedgerUnlockedForMonitorWork()
            return false
        }
        envC.publishStatus = {
            if !armedInRaceC {
                armBeforeRetireC = true
            }
        }
        let baseNowC = envC.clock.now
        envC.clock.now = {
            if armBeforeRetireC {
                armBeforeRetireC = false
                armedInRaceC = true
                XCTAssertEqual(self.controller().reconcile().armed, 1)
            }
            return baseNowC()
        }
        envC.registeredActivities = {
            self.assertLedgerUnlockedForMonitorWork()
            if armedInRaceC && !suspendedDuringObserveC {
                suspendedDuringObserveC = true
                do {
                    let preview = try passC.preview().get()
                    _ = try passC.use(previewRevision: preview.revision, operationID: "rb2b-mid-observe-pass").get()
                } catch {
                    XCTFail("Expected Emergency Pass to activate during post-lock monitor check: \(error)")
                }
            }
            return self.allInventory()
        }
        let resultC = FlintDelayedBlockController(environment: envC)
            .trigger(scopeName: "MidObserveSuspend", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(armedInRaceC)
        XCTAssertTrue(suspendedDuringObserveC)
        XCTAssertEqual(resultC, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        XCTAssertNil(controller().status())
        let savedC = try ledger().peek().get().delayedBlock
        XCTAssertEqual(savedC?.finished, true)
        XCTAssertEqual(savedC?.needsRepair, false)
    }

    func testDelayedBlockExitShieldRestoreHandlesTransientAndPersistentWriteFailuresTruthfully() throws {
        // Subcase A (RB-3 transient exit applyShield failure):
        // Caller A's stale clear wipes flint.db (lastShieldWrite == .cleared) after Worker B armed `created`
        // (needsRepair == false). Exit reconciler's first applyShield(data) returns false; bounded retry restores it.
        var envA = makeEnv()
        let applyA = envA.applyShield
        let ensureA = envA.ensureMonitor
        var staleClearCountA = 0
        var restoreAttemptsA = 0
        envA.ensureMonitor = { spec, cal in
            if staleClearCountA < 3 {
                return false
            }
            return ensureA(spec, cal)
        }
        envA.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if data == nil, staleClearCountA < 3 {
                    staleClearCountA += 1
                    if staleClearCountA == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        XCTAssertNotNil(self.shields[FlintDelayedBlock.storeName])
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ArmedBeforeStaleClear \(staleClearCountA)" }
                    return applyA(name, nil)
                }
                if data != nil, staleClearCountA == 3 {
                    restoreAttemptsA += 1
                    if restoreAttemptsA == 1 {
                        return false // transient failure on exit pass 0
                    }
                }
            }
            return applyA(name, data)
        }

        let resultA = FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "RB3Transient", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(staleClearCountA, 3)
        XCTAssertEqual(restoreAttemptsA, 2, "Exit reconciler must retry once after a transient applyShield == false")
        guard case let .success(.started(startedA)) = resultA else {
            return XCTFail("Transient exit write failure should recover via bounded retry: \(resultA)")
        }
        XCTAssertFalse(startedA.needsRepair)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Shield must be restored before reporting .started")

        // Subcase B (RB-3 persistent exit applyShield failure):
        // Same stale clear wipes flint.db (lastShieldWrite == .cleared) while Worker B committed needsRepair == false,
        // but applyShield(data) persistently returns false. trigger() must NEVER return .started(needsRepair: false)
        // over an empty shield.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.rb3Persist.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var envB = makeEnv()
        let applyB = envB.applyShield
        let ensureB = envB.ensureMonitor
        var staleClearCountB = 0
        var failedRestoreAttemptsB = 0
        envB.ensureMonitor = { spec, cal in
            if staleClearCountB < 3 { return false }
            return ensureB(spec, cal)
        }
        envB.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if data == nil, staleClearCountB < 3 {
                    staleClearCountB += 1
                    if staleClearCountB == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                        XCTAssertNotNil(self.shields[FlintDelayedBlock.storeName])
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ArmedPersistFail \(staleClearCountB)" }
                    return applyB(name, nil)
                }
                if data != nil, staleClearCountB == 3 {
                    failedRestoreAttemptsB += 1
                    return false
                }
            }
            return applyB(name, data)
        }

        let resultB = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "RB3Persistent", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(staleClearCountB, 3)
        XCTAssertGreaterThanOrEqual(failedRestoreAttemptsB, 3, "Exit reconciler must perform bounded retries before failing")
        XCTAssertLessThanOrEqual(failedRestoreAttemptsB, 6, "Exit retries must stay strictly bounded")
        XCTAssertEqual(resultB, .failure(.registrationFailed))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertNil(controller().status())
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)

        // Subcase C (RB-3 persistent failure on both apply and clear):
        // Cleanup clear also fails -> trigger() reports .stateUnavailable and keeps needsRepair == true truthfully.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.rb3AllFail.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var envC = makeEnv()
        let applyC = envC.applyShield
        let ensureC = envC.ensureMonitor
        var staleClearCountC = 0
        envC.ensureMonitor = { spec, cal in
            if staleClearCountC < 3 { return false }
            return ensureC(spec, cal)
        }
        envC.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName {
                if data == nil, staleClearCountC < 3 {
                    staleClearCountC += 1
                    if staleClearCountC == 1 {
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                    }
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "ArmedAllFail \(staleClearCountC)" }
                    return applyC(name, nil)
                }
                if staleClearCountC == 3 {
                    return false
                }
            }
            return applyC(name, data)
        }

        let resultC = FlintDelayedBlockController(environment: envC)
            .trigger(scopeName: "RB3AllFail", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(staleClearCountC, 3)
        XCTAssertEqual(resultC, .failure(.stateUnavailable))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, true)
    }

    func testTriggerTreatsDamagedOwnBlockDuringRetirementAsStateUnavailable() throws {
        // RB-4a: If our own created block becomes structurally damaged before retireCreated() locks,
        // trigger() must return .stateUnavailable (not .registrationFailed or .recoverySuspended)
        // and leave the damaged record untouched for recovery.
        var env = makeEnv()
        var damagedCreated = false
        var createdID: UUID?
        env.ensureMonitor = { _, _ in false }
        env.publishStatus = {
            if !damagedCreated {
                damagedCreated = true
                _ = self.ledger().transaction { state in
                    createdID = state.delayedBlock?.id
                    state.delayedBlock?.blockSeconds = 86_400
                }
            }
        }

        let result = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "RB4aDamaged", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(damagedCreated)
        XCTAssertEqual(result, .failure(.stateUnavailable))
        let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved.id, createdID)
        XCTAssertFalse(saved.hasValidStructure)
        XCTAssertEqual(saved.blockSeconds, 86_400)
        XCTAssertFalse(saved.finished)
    }

    func testTriggerProtectsValidConcurrentArmObservedAsAlreadyActive() throws {
        var env = makeEnv()
        let apply = env.applyShield
        var racedWrites = 0
        let callerBSelection = try nineAppsSelection()
        var callerBObserved: FlintDelayedBlockStatus?
        env.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data != nil, racedWrites < 3 {
                racedWrites += 1
                if racedWrites == 1 {
                    // Concurrent healthy reconcile arms `created` and clears `needsRepair`,
                    // and Caller B observes `.alreadyActive` for the live Hardcore block.
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    if case let .success(.alreadyActive(active)) = self.controller()
                        .trigger(scopeName: "CallerB", selection: callerBSelection, graceMinutes: 3, blockMinutes: 15) {
                        callerBObserved = active
                    } else {
                        XCTFail("Expected Caller B to observe .alreadyActive for armed block")
                    }
                }
                // Force Caller A's own reconcile() to exhaust retries and return armed == 0.
                _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "Armed \(racedWrites)" }
            }
            return apply(name, data)
        }

        let result = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "ConcurrentArmed", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(racedWrites, 3)
        let observedByB = try XCTUnwrap(callerBObserved)
        guard case let .success(.started(started)) = result else {
            return XCTFail("Caller A must protect the valid concurrent arm instead of tearing down Caller B's block: \(result)")
        }
        XCTAssertEqual(started.id, observedByB.id)
        XCTAssertFalse(started.needsRepair)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName], "Live concurrent arm shield must remain applied")
        XCTAssertEqual(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.count, 1)
        XCTAssertEqual(controller().status()?.id, observedByB.id)
    }

    func testTriggerFailureDoesNotRetireUnrelatedSuccessfulTrigger() throws {
        var secondSelection = FamilyActivitySelection()
        secondSelection.applicationTokens = [try fictionalRuleToken("unrelated-second-trigger")]
        var secondBlockID: UUID?
        var secondActivityName: String?
        var env = makeEnv()
        let ensure = env.ensureMonitor
        env.ensureMonitor = { spec, calendar in
            if let secondActivityName, spec.name == secondActivityName {
                return ensure(spec, calendar)
            }
            if secondBlockID == nil, spec.name.hasPrefix(FlintDelayedBlock.activityPrefix) {
                // First trigger's record expires/finishes and an unrelated second trigger succeeds.
                _ = self.ledger().transaction { state in
                    if var first = state.delayedBlock {
                        first.displaced.insert(first.activityName)
                        first.finished = true
                        first.needsRepair = false
                        state.delayedBlock = first
                    }
                }
                do {
                    let second = try self.controller()
                        .trigger(scopeName: "Second", selection: secondSelection, graceMinutes: 0, blockMinutes: 15)
                        .get()
                    if case let .started(status) = second {
                        secondBlockID = status.id
                        secondActivityName = try self.ledger().peek().get().delayedBlock?.activityName
                    } else {
                        XCTFail("Expected unrelated second trigger to start")
                    }
                } catch {
                    XCTFail("Unrelated second trigger failed: \(error)")
                }
            }
            return false
        }

        let failed = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "First", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(failed, .failure(.registrationFailed))
        let expectedID = try XCTUnwrap(secondBlockID)
        let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved.id, expectedID)
        XCTAssertFalse(saved.finished)
        XCTAssertFalse(saved.needsRepair)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], saved.selectionData)
        XCTAssertTrue(allInventory().contains(saved.activityName))
    }

    func testDelayedBlockReconcileReportsSuspendedUntilAndZeroArmedDuringEmergencyPass() throws {
        var recorded: FlintArmingHealth.DomainReport?
        var env = makeEnv()
        env.recordHealth = { domain, report in
            if domain == "delayedBlock" { recorded = report }
        }
        let dbCtrl = FlintDelayedBlockController(environment: env)
        _ = try dbCtrl.trigger(scopeName: "Quiet", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()

        // Active blocking before Emergency Pass: armed == 1, suspendedUntil == nil.
        advance(seconds: 180)
        let blockingReport = dbCtrl.reconcile(edge: .start)
        XCTAssertEqual(blockingReport.armed, 1)
        XCTAssertNil(blockingReport.suspendedUntil)
        XCTAssertTrue(blockingReport.failures.isEmpty)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // During Emergency Pass: armed == 0, suspendedUntil set, shield cleared, zero failures.
        let pass = emergencyPass()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "p2-1-delayed-pass").get()
        let expectedUntil = now.addingTimeInterval(FlintProtectionConstants.passRecovery)

        let suspendedReport = dbCtrl.reconcile()
        XCTAssertEqual(suspendedReport.enabled, 1)
        XCTAssertEqual(suspendedReport.armed, 0)
        XCTAssertTrue(suspendedReport.failures.isEmpty)
        let until = try XCTUnwrap(suspendedReport.suspendedUntil)
        XCTAssertEqual(until.timeIntervalSince1970, expectedUntil.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(recorded?.suspendedUntil, suspendedReport.suspendedUntil)
        XCTAssertEqual(recorded?.armed, 0)
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        // After resuming Emergency Pass: armed == 1, suspendedUntil == nil, shield restored.
        _ = try pass.resumeNow().get()
        let resumedReport = dbCtrl.reconcile()
        XCTAssertEqual(resumedReport.armed, 1)
        XCTAssertNil(resumedReport.suspendedUntil)
        XCTAssertTrue(resumedReport.failures.isEmpty)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
    }

    func testRevocationTransactionsRecheckAuthorizationBeforeOverwritingRestoredState() throws {
        // Cooldown controller (P2-3): access restores + concurrent reconcile commits identical
        // usageCooldowns between the pre-transaction check and `marked` transaction body.
        let original = try XCTUnwrap(startCooldowns(1).first)
        authorizedEnforcement = false
        var cdEnv = makeEnv()
        var cdAuthChecks = 0
        cdEnv.isAuthorizedForEnforcement = {
            cdAuthChecks += 1
            if cdAuthChecks == 2 {
                defer {
                    self.authorizedEnforcement = true
                    XCTAssertTrue(self.cooldownController().reconcile().failures.isEmpty)
                }
                return false
            }
            return self.authorizedEnforcement
        }

        let cdReport = FlintUsageCooldownController(environment: cdEnv).reconcile()
        XCTAssertGreaterThanOrEqual(cdAuthChecks, 3)
        XCTAssertTrue(cdReport.failures.isEmpty)
        XCTAssertEqual(cdReport.armed, 1)
        XCTAssertEqual(shields[original.storeName], original.selectionData)
        let savedRule = try XCTUnwrap(cooldownController().rules().first)
        XCTAssertFalse(savedRule.needsRepair)
        XCTAssertTrue(savedRule.usageRegistered)

        // Delayed block controller: access restores + concurrent reconcile commits healthy
        // state between the post-clear check and `persisted` transaction body.
        _ = try controller().trigger(scopeName: "AuthRace", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        let originalBlock = try XCTUnwrap(ledger().peek().get().delayedBlock)
        authorizedEnforcement = false
        var dbEnv = makeEnv()
        var dbAuthChecks = 0
        dbEnv.isAuthorizedForEnforcement = {
            dbAuthChecks += 1
            if dbAuthChecks == 3 {
                defer {
                    self.authorizedEnforcement = true
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                }
                return false
            }
            return self.authorizedEnforcement
        }

        let dbReport = FlintDelayedBlockController(environment: dbEnv).reconcile()
        XCTAssertGreaterThanOrEqual(dbAuthChecks, 4)
        XCTAssertTrue(dbReport.failures.isEmpty)
        XCTAssertEqual(dbReport.armed, 1)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], originalBlock.selectionData)
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, false)
    }
}

extension FlintDelayedBlockTests {
    func testDamagedBlockGraceUsesUptimeAcrossFallbackBootTimeShift() throws {
        bootID = "boottime:20000"
        _ = try controller().trigger(scopeName: "Reading", selection: nineAppsSelection()).get()
        advance(seconds: 60)
        bootID = "boottime:19400"
        now = now.addingTimeInterval(-600)
        try ledger().transaction { $0.delayedBlock?.graceSeconds = -1 }.get()
        let commitment = try XCTUnwrap(emergencyPass().preview().get().scope.rules.first)
        XCTAssertFalse(commitment.wasEnforcing)
        XCTAssertEqual(commitment.trustedRuleTime?.wall, now.addingTimeInterval(600))
    }

    func testInvalidCarriedDoesNotInvalidateIndependentSavedBlockDeadline() throws {
        _ = try controller().trigger(scopeName: "Study", selection: nineAppsSelection(), graceMinutes: 0).get()
        try ledger().transaction { $0.delayedBlock?.carried = -1 }.get()
        let preview = try emergencyPass().preview().get()
        XCTAssertEqual(preview.scope.rules.first?.naturalEnd, now.addingTimeInterval(900))
        advance(seconds: 901)
        _ = controller().reconcile()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.finished, true)
    }

    func testHealthySiblingExpiresDuringLongerDamagedLock() throws {
        let rules = try startCooldowns(2)
        try ledger().transaction { state in
            state.usageCooldowns?.rules[0].cooldownMinutes = 0
            state.usageCooldowns?.rules[0].cooldownEnd = self.now.addingTimeInterval(1800)
        }.get()
        advance(seconds: 1501)
        let report = cooldownController().reconcile()
        XCTAssertEqual(report.recordUnreadable, true)
        XCTAssertNotNil(shields[rules[0].storeName])
        XCTAssertNil(shields[rules[1].storeName])
        XCTAssertEqual(try ledger().peek().get().usageCooldowns?.rules[1].cooling, false)
        XCTAssertEqual(report.armed, 1)
    }

    func testPassResumeVerifiesHealthySiblingEvenWhenFirstCooldownIsDamaged() throws {
        let rules = try startCooldowns(2)
        try ledger().transaction { $0.usageCooldowns?.rules[0].cooldownMinutes = 0 }.get()
        let pass = emergencyPass { state, _ in
            try FlintEmergencyPassRuleEffects.resumeProtection(state: state,
                current: { try? self.ledger().peek().get() }, rules: {},
                cooldowns: { self.cooldownController().reconcile() },
                delayedBlock: { self.controller().reconcile() }, finalize: { true })
        }
        _ = try pass.use(previewRevision: pass.preview().get().revision, operationID: "mixed-validity").get()
        XCTAssertNil(shields[rules[1].storeName])
        monitorShouldFail = true
        _ = pass.resumeNow()
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, true)
        monitorShouldFail = false
        _ = try pass.reconcile().get()
        XCTAssertNotNil(shields[rules[1].storeName])
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, false)
    }
}

// MARK: - 9. Stale-Clear, Rollback-Clobber, Trigger & Damaged-Owner Regressions (P1-1, P1-2, P1-6, P2-A/B)

extension FlintDelayedBlockTests {
    func testCooldownStaleClearOnFinalRetryAndRevocationRestoresResumedShield() throws {
        // Subcase A (P1-1): Active cooldown under Emergency Pass. On attempt 2's clear,
        // user resumes protection and Worker B restores the shield, then Worker A's stale clear lands last.
        let original = try XCTUnwrap(startCooldowns(1).first)
        let pass = emergencyPass()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "stale-clear-cd-a").get()
        XCTAssertNil(shields[original.storeName])

        var env = makeEnv()
        let apply = env.applyShield
        var clearCalls = 0
        env.applyShield = { name, data in
            if name == original.storeName, data == nil {
                clearCalls += 1
                if clearCalls <= 2 {
                    _ = self.ledger().transaction { $0.usageCooldowns?.rules[0].name = "Suspended \(clearCalls)" }
                } else if clearCalls == 3 {
                    do {
                        _ = try pass.resumeNow().get()
                        XCTAssertTrue(self.cooldownController().reconcile().failures.isEmpty)
                        XCTAssertEqual(self.shields[original.storeName], original.selectionData)
                    } catch {
                        XCTFail("Resume should succeed during attempt-2 clear: \(error)")
                    }
                }
            }
            return apply(name, data)
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(clearCalls, 3)
        XCTAssertEqual(report.armed, 0)
        XCTAssertEqual(
            shields[original.storeName],
            original.selectionData,
            "Final-retry stale clear must restore the resumed cooldown shield"
        )

        // Subcase B (P1-1 revocation): Access is restored and Worker B re-shields during attempt 2's
        // revocation clear; exit reconciler must restore the shield instead of leaving it cleared.
        var revEnv = makeEnv()
        let revApply = revEnv.applyShield
        var revCalls = 0
        authorizedEnforcement = false
        revEnv.applyShield = { name, data in
            if name == original.storeName, data == nil {
                revCalls += 1
                if revCalls <= 2 {
                    _ = self.ledger().transaction { $0.usageCooldowns?.rules[0].name = "Revoke \(revCalls)" }
                } else if revCalls == 3 {
                    self.authorizedEnforcement = true
                    XCTAssertTrue(self.cooldownController().reconcile().failures.isEmpty)
                    XCTAssertEqual(self.shields[original.storeName], original.selectionData)
                }
            }
            return revApply(name, data)
        }

        let revReport = FlintUsageCooldownController(environment: revEnv).reconcile()
        XCTAssertEqual(revCalls, 3)
        XCTAssertEqual(revReport.armed, 0)
        XCTAssertEqual(
            shields[original.storeName],
            original.selectionData,
            "Final-retry revocation stale clear must restore the re-authorized cooldown shield"
        )
    }

    func testDelayedBlockStaleClearBeforeBusyAndFinalRetryRestoresResumedShield() throws {
        // Subcase A (P1-1 busy): Active 0m/15m delayed block under Emergency Pass. During attempt 0's clear,
        // pass resumes + Worker B restores flint.db and holds ledger.lock -> attempt 1 hits .busy.
        _ = try controller().trigger(scopeName: "BusyClear", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let pass = emergencyPass()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "stale-clear-db-busy").get()
        XCTAssertNil(shields[FlintDelayedBlock.storeName])

        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        let apply = env.applyShield
        var raced = false
        env.applyShield = { name, data in
            if !raced, name == FlintDelayedBlock.storeName, data == nil {
                raced = true
                do {
                    _ = try pass.resumeNow().get()
                    XCTAssertEqual(self.controller().reconcile().armed, 1)
                    XCTAssertEqual(self.shields[FlintDelayedBlock.storeName], original.selectionData)
                    heldFD = try self.holdLedgerLock()
                } catch {
                    XCTFail("Failed to stage busy stale-clear race: \(error)")
                }
            }
            return apply(name, data)
        }

        let busyReport = FlintDelayedBlockController(environment: env).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(raced)
        XCTAssertEqual(busyReport.armed, 0)
        XCTAssertEqual(
            shields[FlintDelayedBlock.storeName],
            original.selectionData,
            "Busy exit after stale clear must restore the resumed delayed-block shield"
        )

        // Subcase B (P1-1 final retry): Stale clear lands on attempt 2 after 2 benign retries.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.staleClearDB.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        _ = try controller().trigger(scopeName: "RetryClear", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        let block2 = try XCTUnwrap(ledger().peek().get().delayedBlock)
        let pass2 = emergencyPass()
        let preview2 = try pass2.preview().get()
        _ = try pass2.use(previewRevision: preview2.revision, operationID: "stale-clear-db-retry").get()

        var env2 = makeEnv()
        let apply2 = env2.applyShield
        var clearCalls = 0
        env2.applyShield = { name, data in
            if name == FlintDelayedBlock.storeName, data == nil {
                clearCalls += 1
                if clearCalls <= 2 {
                    _ = self.ledger().transaction { $0.delayedBlock?.scopeName = "RetryClear \(clearCalls)" }
                } else if clearCalls == 3 {
                    do {
                        _ = try pass2.resumeNow().get()
                        XCTAssertEqual(self.controller().reconcile().armed, 1)
                    } catch {
                        XCTFail("Resume failed on attempt 2: \(error)")
                    }
                }
            }
            return apply2(name, data)
        }

        let retryReport = FlintDelayedBlockController(environment: env2).reconcile()
        XCTAssertEqual(clearCalls, 3)
        XCTAssertEqual(retryReport.armed, 0)
        XCTAssertEqual(shields[FlintDelayedBlock.storeName], block2.selectionData)
    }

    func testRollbackClearVerifiesPostClearAndRestoresConcurrentlyResumedOrNewerShield() throws {
        // Subcase A (P1-2 cooldown): Attempt 0 applies shield, Emergency Pass redeems + ledger.lock held
        // -> exit rollback calls applyShield(store, nil). Right before that clear executes, pass resumes
        // and Worker B restores the shield; rollback's post-clear check must restore it.
        let original = try XCTUnwrap(startCooldowns(1).first)
        let pass = emergencyPass()
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        let apply = env.applyShield
        var stagedBusy = false
        var clobbered = false
        env.applyShield = { name, data in
            if !stagedBusy, name == original.storeName, data != nil {
                stagedBusy = true
                let ok = apply(name, data)
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "p1-2-cd-clobber").get()
                    self.shields[name] = data
                    heldFD = try self.holdLedgerLock()
                } catch {
                    XCTFail("Failed to stage cooldown rollback race: \(error)")
                }
                return ok
            }
            if stagedBusy, !clobbered, name == original.storeName, data == nil {
                clobbered = true
                // Resume right before rollback's clear executes, then let the clear clobber the shield.
                if let fd = heldFD { self.releaseLedgerLock(fd); heldFD = nil }
                do {
                    _ = try pass.resumeNow().get()
                    XCTAssertTrue(self.cooldownController().reconcile().failures.isEmpty)
                    XCTAssertEqual(self.shields[original.storeName], original.selectionData)
                } catch {
                    XCTFail("Failed to resume before rollback clear: \(error)")
                }
            }
            return apply(name, data)
        }

        _ = FlintUsageCooldownController(environment: env).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(clobbered)
        XCTAssertEqual(
            shields[original.storeName],
            original.selectionData,
            "Rollback post-clear verification must restore a shield resumed during rollback clear"
        )

        // Subcase B (P1-2 delayed block): Rollback clear races with a newer triggered delayed block;
        // post-clear verification must restore the newer block's shield.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.p12db.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        _ = try controller().trigger(scopeName: "Old", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15).get()
        var newerSelection = FamilyActivitySelection()
        newerSelection.applicationTokens = [try fictionalRuleToken("p1-2-newer-db")]
        var newerData: Data?
        var dbEnv = makeEnv()
        dbEnv.ledger = { self.shortLockLedger() }
        let dbApply = dbEnv.applyShield
        var dbStaged = false
        var dbClobbered = false
        dbEnv.applyShield = { name, data in
            if !dbStaged, name == FlintDelayedBlock.storeName, data != nil {
                dbStaged = true
                let ok = dbApply(name, data)
                self.advance(seconds: 15 * 60 + 1)
                do { heldFD = try self.holdLedgerLock() }
                catch { XCTFail("Failed to lock ledger: \(error)") }
                return ok
            }
            if dbStaged, !dbClobbered, name == FlintDelayedBlock.storeName, data == nil {
                dbClobbered = true
                if let fd = heldFD { self.releaseLedgerLock(fd); heldFD = nil }
                // Cleanly retire expired Old and trigger Newer right before rollback clear lands.
                XCTAssertTrue(self.controller().reconcile().failures.isEmpty)
                do {
                    _ = try self.controller()
                        .trigger(scopeName: "Newer", selection: newerSelection, graceMinutes: 0, blockMinutes: 15)
                        .get()
                    newerData = try self.ledger().peek().get().delayedBlock?.selectionData
                    XCTAssertEqual(self.shields[FlintDelayedBlock.storeName], newerData)
                } catch {
                    XCTFail("Failed to trigger newer block before rollback clear: \(error)")
                }
            }
            return dbApply(name, data)
        }

        _ = FlintDelayedBlockController(environment: dbEnv).reconcile()
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(dbClobbered)
        XCTAssertNotNil(newerData)
        XCTAssertEqual(
            shields[FlintDelayedBlock.storeName],
            newerData,
            "Rollback post-clear verification must restore a newer delayed block clobbered by rollback clear"
        )
    }

    func testTriggerTreatsFailedOrBusyRetirementAsStateUnavailable() throws {
        // Subcase A (P1-6b busy): Emergency Pass activates during trigger()'s reconcile() and
        // ledger.lock is held across retireCreated() -> must return .stateUnavailable, not .recoverySuspended.
        let healthy = FlintScheduleRule(
            id: "busy-retire-anchor",
            name: "Workday",
            schedule: .init(daysOfWeek: Set(1...7), startHour: 8, endHour: 18),
            protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([healthy], key: .schedules, to: defaults))
        let pass = emergencyPass()
        var heldFD: Int32?
        defer { if let fd = heldFD { releaseLedgerLock(fd) } }
        var env = makeEnv()
        env.ledger = { self.shortLockLedger() }
        var activatedAndLocked = false
        env.publishStatus = {
            if !activatedAndLocked {
                activatedAndLocked = true
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "busy-retire-pass").get()
                    heldFD = try self.holdLedgerLock()
                } catch {
                    XCTFail("Failed to stage busy retirement race: \(error)")
                }
            }
        }

        let busyResult = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "BusyRetire", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        if let fd = heldFD { releaseLedgerLock(fd); heldFD = nil }
        XCTAssertTrue(activatedAndLocked)
        XCTAssertEqual(
            busyResult,
            .failure(.stateUnavailable),
            "Failed/busy retirement must be reported as unconfirmed (.stateUnavailable), not clean .recoverySuspended"
        )

        // Subcase B (P1-6b failed cleanup): Registration fails and cleanup applyShield(nil) fails
        // -> retirement cleanup is unconfirmed, must return .stateUnavailable.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.failCleanup.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var failEnv = makeEnv()
        failEnv.ensureMonitor = { _, _ in false }
        failEnv.applyShield = { _, _ in false }
        let unconfirmed = FlintDelayedBlockController(environment: failEnv)
            .trigger(scopeName: "FailCleanup", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertEqual(unconfirmed, .failure(.stateUnavailable))
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.needsRepair, true)
    }

    func testTriggerRepairsExpiredDamagedOwnerFirstAndStartsFreshBlock() throws {
        // P2-A: Active damaged owner must still fail closed with .stateUnavailable and zero shield writes.
        _ = try controller().trigger(scopeName: "Damaged", selection: nineAppsSelection(), graceMinutes: 3, blockMinutes: 15).get()
        advance(seconds: 180)
        XCTAssertEqual(controller().reconcile(edge: .start).armed, 1)
        let original = try XCTUnwrap(ledger().peek().get().delayedBlock)
        var damaged = original
        damaged.blockSeconds = 86_400
        try ledger().transaction { $0.delayedBlock = damaged }.get()
        let writesBeforeActive = shieldWriteCount

        XCTAssertEqual(
            controller().trigger(scopeName: "WhileActive", selection: try nineAppsSelection(), graceMinutes: 3, blockMinutes: 15),
            .failure(.stateUnavailable)
        )
        XCTAssertEqual(shieldWriteCount, writesBeforeActive)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])

        // Once the damaged owner has expired, trigger() must retire it first (even without prior reconcile())
        // and start a fresh delayed block cleanly.
        advance(seconds: 20 * 60)
        let started = try controller()
            .trigger(scopeName: "FreshAfterDamaged", selection: nineAppsSelection(), graceMinutes: 3, blockMinutes: 15)
            .get()
        guard case let .started(fresh) = started else {
            return XCTFail("Expected .started after retiring expired damaged owner, got \(started)")
        }
        XCTAssertNotEqual(fresh.id, original.id)
        XCTAssertFalse(fresh.needsRepair)
        XCTAssertNil(shields[FlintDelayedBlock.storeName], "Fresh 3m grace must start unshielded after clearing expired damaged shield")
        XCTAssertFalse(registered.keys.contains(original.activityName))
        let saved = try XCTUnwrap(ledger().peek().get().delayedBlock)
        XCTAssertEqual(saved.id, fresh.id)
        XCTAssertTrue(registered.keys.contains(saved.activityName))
    }

    func testTriggerVerifiesAcceptedStatusAndNeverReturnsStartedWithNeedsRepair() throws {
        // Subcase A (P2-B transient drop): Monitor disappears right after reconcile() commits armed == 1;
        // bounded repair re-registers it and trigger() returns verified .started with needsRepair == false.
        var envA = makeEnv()
        var droppedOnce = false
        envA.publishStatus = {
            if !droppedOnce {
                droppedOnce = true
                self.registered = self.registered.filter { !$0.key.hasPrefix(FlintDelayedBlock.activityPrefix) }
            }
        }
        let repaired = try FlintDelayedBlockController(environment: envA)
            .trigger(scopeName: "TransientDrop", selection: nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
            .get()
        XCTAssertTrue(droppedOnce)
        guard case let .started(statusA) = repaired else {
            return XCTFail("Expected bounded repair to return verified .started")
        }
        XCTAssertFalse(statusA.needsRepair)
        XCTAssertNotNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.count, 1)

        // Subcase B (P2-B persistent drop): Monitor disappears right after reconcile() and repair cannot
        // re-register it -> must NEVER return .started with needsRepair == true; retires created cleanly.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.p2bPersist.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        var envB = makeEnv()
        let ensureB = envB.ensureMonitor
        var blockEnsure = false
        envB.ensureMonitor = { spec, cal in
            if blockEnsure { return false }
            return ensureB(spec, cal)
        }
        envB.publishStatus = {
            if !blockEnsure {
                blockEnsure = true
                self.registered = self.registered.filter { !$0.key.hasPrefix(FlintDelayedBlock.activityPrefix) }
            }
        }
        let failed = FlintDelayedBlockController(environment: envB)
            .trigger(scopeName: "PersistentDrop", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(blockEnsure)
        XCTAssertEqual(failed, .failure(.registrationFailed))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertTrue(registered.keys.filter { $0.hasPrefix(FlintDelayedBlock.activityPrefix) }.isEmpty)
        XCTAssertNil(controller().status())
    }
}

extension FlintDelayedBlockTests {
    private func checkReleaseRetry(_ rule: FlintUsageCooldownRule, deleted: Bool = false) throws {
        var env = makeEnv()
        let apply = env.applyShield
        let heartbeat = FlintUsageCooldownRule.heartbeatActivity
        env.applyShield = { store, data in
            if store == rule.storeName && data == nil { return false }
            return apply(store, data)
        }
        let failed = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertFalse(failed.failures.isEmpty)
        XCTAssertNotNil(shields[rule.storeName])
        XCTAssertNotNil(registered[rule.meterActivity])
        XCTAssertNotNil(registered[heartbeat])
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        if deleted {
            XCTAssertTrue(saved.retiredStores.contains(rule.storeName))
            XCTAssertTrue(saved.retiredActivities.contains(rule.meterActivity))
        } else {
            let pending = try XCTUnwrap(saved.rules.first)
            XCTAssertFalse(pending.enabled)
            XCTAssertTrue(pending.needsRepair)
            XCTAssertTrue(pending.pending)
            XCTAssertTrue(pending.displaced.contains(rule.meterActivity))
        }

        let retried = cooldownController().reconcile(activity: heartbeat)
        XCTAssertTrue(retried.failures.isEmpty)
        XCTAssertNil(shields[rule.storeName])
        XCTAssertNil(registered[rule.meterActivity])
        XCTAssertNil(registered[heartbeat])
        let completed = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(completed.retiredStores.isEmpty)
        XCTAssertTrue(completed.retiredActivities.isEmpty)
        XCTAssertTrue(completed.rules.allSatisfy { !$0.pending && !$0.needsRepair && $0.ownedNames.isEmpty })
    }

    func testExpiredDamagedCooldownKeepsWakeUntilReleaseIsVerified() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        try ledger().transaction { $0.usageCooldowns?.rules[0].cooldownMinutes = 0 }.get()
        advance(seconds: 1501)
        try checkReleaseRetry(rule)
    }

    func testScheduledDisableKeepsWakeUntilReleaseIsVerified() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        _ = try cooldownController().queueRemovalAfterCooldown(id: rule.id).get()
        advance(seconds: 1501)
        try checkReleaseRetry(rule)
    }

    func testRemovedCooldownKeepsWakeUntilRetiredStoreIsClear() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        advance(seconds: 1501)
        try ledger().transaction {
            $0.usageCooldowns = .init(retiredActivities: rule.ownedNames, retiredStores: [rule.storeName])
        }.get()
        try checkReleaseRetry(rule, deleted: true)
    }

    private func assertResumeDeferred() throws {
        let saved = try ledger().peek().get()
        XCTAssertThrowsError(try FlintEmergencyPassRuleEffects.resumeProtection(state: saved,
            current: { try? self.ledger().peek().get() }, rules: {},
            cooldowns: { self.cooldownController().reconcile() },
            delayedBlock: { self.controller().reconcile() }, finalize: { true })) { error in
                XCTAssertEqual(error as? FlintEmergencyPassError, .applying)
            }
    }

    func testSoleDamagedCooldownPreservesPassPauseAndRetriesAfterRevocation() throws {
        _ = try startCooldowns()
        try ledger().transaction { $0.usageCooldowns?.rules[0].cooldownMinutes = 0 }.get()
        let pass = emergencyPass { state, _ in
            try FlintEmergencyPassRuleEffects.resumeProtection(state: state,
                current: { try? self.ledger().peek().get() }, rules: {},
                cooldowns: { self.cooldownController().reconcile() },
                delayedBlock: { self.controller().reconcile() }, finalize: { true })
        }
        _ = try pass.use(previewRevision: pass.preview().get().revision, operationID: "isolated-pause").get()
        let report = cooldownController().reconcile()
        XCTAssertEqual(report.recordUnreadable, true)
        XCTAssertEqual(report.suspendedUntil, now.addingTimeInterval(FlintProtectionConstants.passRecovery))
        try assertResumeDeferred()

        authorizedEnforcement = false
        _ = pass.resumeNow()
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, true)
        XCTAssertEqual(cooldownController().reconcile().notAuthorized, true)
        authorizedEnforcement = true
        _ = try pass.reconcile().get()
        XCTAssertEqual(try ledger().peek().get().emergencyRecovery?.resumePending, false)
    }

    func testSoleDamagedCooldownCannotMaskUnknownPassState() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        try ledger().transaction {
            $0.usageCooldowns?.rules[0].cooldownMinutes = 0
            $0.pass.usage = .unknown
        }.get()
        let report = cooldownController().reconcile()
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertEqual(report.recordUnreadable, true)
        XCTAssertEqual(report.enabled, 1)
        try assertResumeDeferred()
        XCTAssertNotNil(shields[rule.storeName])
    }

    func testRevocationCountsBothDamagedAndHealthyCooldowns() throws {
        let rules = try startCooldowns(2)
        try ledger().transaction { $0.usageCooldowns?.rules[0].cooldownMinutes = 0 }.get()
        authorizedEnforcement = false
        let report = cooldownController().reconcile()
        XCTAssertEqual(report.enabled, 2)
        XCTAssertEqual(report.armed, 0)
        XCTAssertEqual(report.notAuthorized, true)
        XCTAssertEqual(report.recordUnreadable, true)
        XCTAssertNil(shields[rules[1].storeName])
    }
}

extension FlintDelayedBlockTests {
    func testRemovedCooldownReleasesOnlyTheVerifiedOwnersMeter() throws {
        let rules = try startCooldowns(2)
        advance(seconds: 1501)
        try ledger().transaction {
            $0.usageCooldowns = .init(retiredActivities: Set(rules.map(\.meterActivity)),
                                     retiredStores: Set(rules.map(\.storeName)))
        }.get()
        var env = makeEnv()
        let apply = env.applyShield
        env.applyShield = { store, data in
            if store == rules[0].storeName && data == nil { return false }
            return apply(store, data)
        }
        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertNotNil(registered[rules[0].meterActivity])
        XCTAssertNil(registered[rules[1].meterActivity])
        XCTAssertNotNil(registered[FlintUsageCooldownRule.heartbeatActivity])
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(saved.retiredActivities, [rules[0].meterActivity])
        XCTAssertEqual(saved.retiredStores, [rules[0].storeName])
        XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
        XCTAssertTrue(registered.isEmpty)
        XCTAssertTrue(shields.isEmpty)
    }
}

extension FlintDelayedBlockTests {
    private func checkCleanupAfterConcurrentRemoval(damagedSibling: Bool, failedClears: Int) throws {
        let rules = try startCooldowns(damagedSibling ? 2 : 1)
        let removed = try XCTUnwrap(rules.last)
        if damagedSibling {
            try ledger().transaction { $0.usageCooldowns?.rules[0].cooldownMinutes = 0 }.get()
        }
        var env = makeEnv()
        let apply = env.applyShield
        var removedWhileWriting = false
        var clears = 0
        env.applyShield = { store, data in
            if store == removed.storeName {
                if data != nil && !removedWhileWriting {
                    // Another reconciler completed removal, then the old apply lands last.
                    removedWhileWriting = true
                    _ = self.ledger().transaction { state in
                        state.usageCooldowns?.rules.removeAll { $0.id == removed.id }
                    }
                    self.registered.removeValue(forKey: removed.meterActivity)
                    _ = apply(store, nil)
                } else if data == nil {
                    clears += 1
                    if clears <= failedClears { return false }
                }
            }
            return apply(store, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(removedWhileWriting)
        XCTAssertEqual(clears, min(2, failedClears + 1))
        if failedClears >= 2 {
            XCTAssertFalse(result.failures.isEmpty)
            XCTAssertNotNil(registered[FlintUsageCooldownRule.heartbeatActivity])
            XCTAssertEqual(try ledger().peek().get().usageCooldowns?.retiredStores, [removed.storeName])
            XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
        } else {
            XCTAssertTrue(result.failures.isEmpty)
        }
        XCTAssertNil(shields[removed.storeName])
        if damagedSibling {
            XCTAssertNotNil(shields[rules[0].storeName])
            XCTAssertEqual(result.recordUnreadable, true)
        }
    }

    func testStaleApplyAfterCompletedDeletionIsClearedOnNextCommit() throws {
        try checkCleanupAfterConcurrentRemoval(damagedSibling: false, failedClears: 0)
    }

    func testStaleApplyAfterCompletedDeletionRetriesClearWithDamagedSibling() throws {
        try checkCleanupAfterConcurrentRemoval(damagedSibling: true, failedClears: 1)
    }

    func testFailedOrphanReleaseRetainsAnExactReceiptAndHeartbeatForRetry() throws {
        try checkCleanupAfterConcurrentRemoval(damagedSibling: false, failedClears: 2)
    }

    func testExitRestoreRetriesAfterFirstWriteFailsAndFlagsPersistentFailure() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        for failureCount in [1, 2] {
            var env = makeEnv()
            let apply = env.applyShield
            var clears = 0
            var restores = 0
            authorizedEnforcement = false
            env.applyShield = { name, data in
                if name == rule.storeName {
                    if data == nil {
                        clears += 1
                        if clears < 3 {
                            _ = self.ledger().transaction { $0.usageCooldowns?.rules[0].name = "Conflict \(clears)" }
                        } else {
                            self.authorizedEnforcement = true
                            XCTAssertTrue(self.cooldownController().reconcile().failures.isEmpty)
                        }
                    } else {
                        restores += 1
                        if restores <= failureCount { return false }
                    }
                }
                return apply(name, data)
            }
            let report = FlintUsageCooldownController(environment: env).reconcile()
            XCTAssertEqual(restores, 2)
            if failureCount == 2 {
                XCTAssertFalse(report.failures.isEmpty)
                XCTAssertEqual(try ledger().peek().get().usageCooldowns?.rules[0].needsRepair, true)
                XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
            }
            XCTAssertEqual(shields[rule.storeName], rule.selectionData)
        }
    }
}

extension FlintDelayedBlockTests {
    func testCooldownExitComparesSelectionEvenWhenBothWritesApplyAShield() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        var replacement = FamilyActivitySelection()
        replacement.applicationTokens = [try fictionalRuleToken("replacement")]
        let selection = try JSONEncoder().encode(replacement)
        var env = makeEnv()
        let apply = env.applyShield
        var attempts = 0
        env.applyShield = { store, data in
            if store == rule.storeName && data == rule.selectionData {
                attempts += 1
                _ = self.ledger().transaction { state in
                    state.usageCooldowns?.rules[0].name = "Edited \(attempts)"
                    if attempts == 3 { state.usageCooldowns?.rules[0].selectionData = selection }
                }
            }
            return apply(store, data)
        }
        _ = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(shields[rule.storeName], selection)
    }
}

extension FlintDelayedBlockTests {
    func testVerifiedCleanupFreesLastSlotForCoolingSiblingInSameReconcile() throws {
        let pair = try startCooldowns(2)
        let removed = pair[0]
        let active = pair[1]
        try ledger().transaction {
            $0.usageCooldowns = .init(rules: [active], retiredActivities: [removed.meterActivity],
                                      retiredStores: [removed.storeName])
        }.get()
        registered.removeValue(forKey: active.meterActivity)
        unrelatedActivities = Set((0..<(monitorCapacityLimit - registered.count)).map { "other.\($0)" })
        XCTAssertEqual(allInventory().count, monitorCapacityLimit)

        var env = makeEnv()
        let apply = env.applyShield
        env.applyShield = { name, data in
            if name == active.storeName { XCTAssertEqual(data, active.selectionData) }
            return apply(name, data)
        }
        let stop = env.stopMonitors
        env.stopMonitors = { names in
            XCTAssertEqual(names, [removed.meterActivity])
            XCTAssertNil(self.shields[removed.storeName])
            stop(names)
        }
        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.armed, 1)
        XCTAssertNil(registered[removed.meterActivity])
        XCTAssertNotNil(registered[active.meterActivity])
        XCTAssertEqual(shields[active.storeName], active.selectionData)
        XCTAssertEqual(allInventory().count, monitorCapacityLimit)
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(saved.retiredStores.isEmpty && saved.retiredActivities.isEmpty)
        XCTAssertEqual(saved.rules.first?.generation, active.generation)
        XCTAssertEqual(saved.rules.first?.anchor, active.anchor)
    }

    func testStaleApplyAfterClearedStorePreservesLastSurvivingMeterAndReleasesOnRetry() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        registered.removeValue(forKey: FlintUsageCooldownRule.heartbeatActivity)
        XCTAssertNotNil(registered[rule.meterActivity])

        var env = makeEnv()
        // The platform cannot re-register the heartbeat. The deleted rule's meter
        // must be the only available callback, even during the first attempt.
        let ensure = env.ensureMonitor
        env.ensureMonitor = { spec, calendar in
            guard spec.name != FlintUsageCooldownRule.heartbeatActivity else { return false }
            return ensure(spec, calendar)
        }
        let apply = env.applyShield
        var raced = false
        var failedClears = 0
        env.applyShield = { store, data in
            if store == rule.storeName {
                if data != nil && !raced {
                    // Worker B deleted the rule, cleared the store, and committed Step 5
                    // before stopping the last surviving meter; Worker A's stale apply lands last.
                    XCTAssertNil(self.registered[FlintUsageCooldownRule.heartbeatActivity])
                    raced = true
                    _ = apply(store, nil)
                    _ = self.ledger().transaction { state in
                        state.usageCooldowns = .init(
                            rules: [],
                            retiredActivities: [rule.meterActivity],
                            retiredStores: []
                        )
                    }
                } else if data == nil {
                    failedClears += 1
                    if failedClears <= 2 { return false }
                }
            }
            return apply(store, data)
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(raced)
        XCTAssertEqual(failedClears, 2)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertEqual(shields[rule.storeName], rule.selectionData)
        XCTAssertNotNil(registered[rule.meterActivity])
        XCTAssertNil(registered[FlintUsageCooldownRule.heartbeatActivity])
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(saved.retiredStores, [rule.storeName])
        XCTAssertEqual(saved.retiredActivities, [rule.meterActivity])

        let retried = cooldownController().reconcile(activity: rule.meterActivity)
        XCTAssertTrue(retried.failures.isEmpty)
        XCTAssertNil(shields[rule.storeName])
        XCTAssertNil(registered[rule.meterActivity])
        let finished = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(finished.retiredStores.isEmpty)
        XCTAssertTrue(finished.retiredActivities.isEmpty)
    }

    func testStaleApplyAfterClearedStoreReleasesLastMeterWhenExitRetrySucceeds() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        registered.removeValue(forKey: FlintUsageCooldownRule.heartbeatActivity)

        var env = makeEnv()
        let apply = env.applyShield
        var raced = false
        var clears = 0
        env.applyShield = { store, data in
            if store == rule.storeName {
                if data != nil && !raced {
                    XCTAssertNotNil(self.registered[FlintUsageCooldownRule.heartbeatActivity])
                    raced = true
                    _ = apply(store, nil)
                    _ = self.ledger().transaction { state in
                        state.usageCooldowns = .init(
                            rules: [],
                            retiredActivities: [rule.meterActivity],
                            retiredStores: []
                        )
                    }
                } else if data == nil {
                    clears += 1
                    if clears == 1 { return false }
                }
            }
            return apply(store, data)
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(raced)
        XCTAssertEqual(clears, 2)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertNil(shields[rule.storeName])
        XCTAssertNil(registered[rule.meterActivity])
        XCTAssertNil(registered[FlintUsageCooldownRule.heartbeatActivity])
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(saved.retiredStores.isEmpty)
        XCTAssertTrue(saved.retiredActivities.isEmpty)
    }

    func testStaleApplyPreservesOnlyExactOwnedMeterWithHealthySiblingAndCleanOrphan() throws {
        let rules = try startCooldowns(3)
        let healthy = rules[0]
        let staleOrphan = rules[1]
        let cleanOrphan = rules[2]

        var env = makeEnv()
        let apply = env.applyShield
        var raced = false
        var failedClears = 0
        env.applyShield = { store, data in
            if store == staleOrphan.storeName {
                if data != nil && !raced {
                    raced = true
                    _ = apply(staleOrphan.storeName, nil)
                    _ = apply(cleanOrphan.storeName, nil)
                    _ = self.ledger().transaction { state in
                        state.usageCooldowns = .init(
                            rules: [healthy],
                            retiredActivities: [staleOrphan.meterActivity, cleanOrphan.meterActivity],
                            retiredStores: []
                        )
                    }
                } else if data == nil {
                    failedClears += 1
                    if failedClears <= 2 { return false }
                }
            }
            return apply(store, data)
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(raced)
        XCTAssertEqual(failedClears, 2)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertEqual(report.enabled, 1)
        XCTAssertEqual(report.armed, 1)
        XCTAssertEqual(shields[healthy.storeName], healthy.selectionData)
        XCTAssertNotNil(registered[healthy.meterActivity])
        XCTAssertEqual(shields[staleOrphan.storeName], staleOrphan.selectionData)
        XCTAssertNotNil(registered[staleOrphan.meterActivity])
        XCTAssertNil(shields[cleanOrphan.storeName])
        XCTAssertNil(registered[cleanOrphan.meterActivity])
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(saved.retiredStores, [staleOrphan.storeName])
        XCTAssertEqual(saved.retiredActivities, [staleOrphan.meterActivity])

        let retried = cooldownController().reconcile(activity: staleOrphan.meterActivity)
        XCTAssertTrue(retried.failures.isEmpty)
        XCTAssertNil(shields[staleOrphan.storeName])
        XCTAssertNil(registered[staleOrphan.meterActivity])
        XCTAssertEqual(shields[healthy.storeName], healthy.selectionData)
        XCTAssertNotNil(registered[healthy.meterActivity])
        let finished = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(finished.retiredStores.isEmpty)
        XCTAssertTrue(finished.retiredActivities.isEmpty)
    }

    func testConcurrentWorkerRetirementPreservesLastMeterAfterReinstatedReceipt() throws {
        // Part A: Step-6 retirement in Worker B after Worker A reinstates `retiredStores`.
        let rules = try startCooldowns(2)
        let target = rules[0]
        let clean = rules[1]
        registered.removeValue(forKey: FlintUsageCooldownRule.heartbeatActivity)

        var envB = makeEnv()
        let applyB = envB.applyShield
        var deletedDuringAttempt0 = false
        var reinstatedBeforeStop = false
        envB.applyShield = { store, data in
            if store == clean.storeName && data != nil && !deletedDuringAttempt0 {
                deletedDuringAttempt0 = true
                _ = applyB(clean.storeName, nil)
                _ = self.ledger().transaction { state in
                    state.usageCooldowns = .init(
                        rules: [],
                        retiredActivities: [target.meterActivity, clean.meterActivity],
                        retiredStores: [target.storeName]
                    )
                }
            } else if store == clean.storeName && data == nil && !reinstatedBeforeStop {
                // Runs during Worker B's Step-6 exit shield reconciliation, strictly after
                // Worker B committed `retiredStores = []` and before `stopMonitors`.
                reinstatedBeforeStop = true
                _ = applyB(target.storeName, target.selectionData)
                _ = self.ledger().transaction { state in
                    state.usageCooldowns?.retiredStores.insert(target.storeName)
                }
            }
            return applyB(store, data)
        }

        let reportB = FlintUsageCooldownController(environment: envB).reconcile()
        XCTAssertTrue(deletedDuringAttempt0)
        XCTAssertTrue(reinstatedBeforeStop)
        XCTAssertTrue(reportB.failures.isEmpty)
        XCTAssertEqual(shields[target.storeName], target.selectionData)
        XCTAssertNotNil(registered[target.meterActivity])
        XCTAssertNil(shields[clean.storeName])
        XCTAssertNil(registered[clean.meterActivity])
        let savedAfterStep6 = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(savedAfterStep6.retiredStores, [target.storeName])
        XCTAssertEqual(savedAfterStep6.retiredActivities, [target.meterActivity])
        XCTAssertTrue(cooldownController().reconcile(activity: target.meterActivity).failures.isEmpty)
        XCTAssertNil(shields[target.storeName])
        XCTAssertNil(registered[target.meterActivity])

        // Part B: `preCleanup` in Worker B after Worker A reinstates `retiredStores`.
        let ruleC = try XCTUnwrap(startCooldowns().first)
        registered.removeValue(forKey: FlintUsageCooldownRule.heartbeatActivity)
        _ = makeEnv().applyShield(ruleC.storeName, nil)
        try ledger().transaction { state in
            state.usageCooldowns = .init(
                rules: [],
                retiredActivities: [ruleC.meterActivity],
                retiredStores: []
            )
        }.get()

        var envPre = makeEnv()
        let applyPre = envPre.applyShield
        let readInventory = envPre.registeredActivities
        var reinstatedBeforePreCleanup = false
        envPre.registeredActivities = {
            if !reinstatedBeforePreCleanup {
                reinstatedBeforePreCleanup = true
                _ = applyPre(ruleC.storeName, ruleC.selectionData)
                _ = self.ledger().transaction { state in
                    state.usageCooldowns?.retiredStores.insert(ruleC.storeName)
                }
            }
            return readInventory()
        }
        envPre.applyShield = { store, data in
            if store == ruleC.storeName && data == nil { return false }
            return applyPre(store, data)
        }

        let reportPre = FlintUsageCooldownController(environment: envPre).reconcile()
        XCTAssertTrue(reinstatedBeforePreCleanup)
        XCTAssertFalse(reportPre.failures.isEmpty)
        XCTAssertEqual(shields[ruleC.storeName], ruleC.selectionData)
        XCTAssertNotNil(registered[ruleC.meterActivity])
        let savedAfterPre = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(savedAfterPre.retiredStores, [ruleC.storeName])
        XCTAssertEqual(savedAfterPre.retiredActivities, [ruleC.meterActivity])

        let recoveredPre = cooldownController().reconcile(activity: ruleC.meterActivity)
        XCTAssertTrue(recoveredPre.failures.isEmpty)
        XCTAssertNil(shields[ruleC.storeName])
        XCTAssertNil(registered[ruleC.meterActivity])
    }

    func testLostWakeFailedClearReverifiesShieldWhenMonitorReappearsBeforeExit() throws {
        let rule = try XCTUnwrap(startCooldowns().first)
        let savedSpec = try XCTUnwrap(registered[rule.meterActivity])

        for failExitRestore in [false, true] {
            var env = makeEnv()
            let apply = env.applyShield
            var lostClearAttempts = 0
            var exitRestoreAttempts = 0
            env.applyShield = { store, data in
                if store == rule.storeName {
                    if data == rule.selectionData {
                        if lostClearAttempts == 3 {
                            exitRestoreAttempts += 1
                            if failExitRestore { return false }
                            return apply(store, data)
                        }
                        let ok = apply(store, data)
                        // Drop the meter right after Step-4 shield write so Step 5 enters `lostDuringWrite`.
                        self.registered.removeValue(forKey: rule.meterActivity)
                        return ok
                    } else if data == nil {
                        lostClearAttempts += 1
                        // Simulate a failed clear that disturbed the store without verified readback.
                        self.shields.removeValue(forKey: store)
                        _ = self.ledger().transaction { state in
                            state.usageCooldowns?.rules[0].name = "LostWakeConflict \(lostClearAttempts)"
                        }
                        if lostClearAttempts == 3 {
                            // Monitor reappears before exit reconciliation.
                            self.registered[rule.meterActivity] = savedSpec
                        }
                        return false
                    }
                }
                return apply(store, data)
            }

            let report = FlintUsageCooldownController(environment: env).reconcile()
            XCTAssertFalse(report.failures.isEmpty)
            XCTAssertEqual(lostClearAttempts, 3)
            if failExitRestore {
                XCTAssertEqual(exitRestoreAttempts, 2)
                XCTAssertNil(shields[rule.storeName])
                XCTAssertEqual(try ledger().peek().get().usageCooldowns?.rules[0].needsRepair, true)
                XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
                XCTAssertEqual(shields[rule.storeName], rule.selectionData)
            } else {
                XCTAssertEqual(exitRestoreAttempts, 1)
                XCTAssertEqual(shields[rule.storeName], rule.selectionData)
            }
        }
    }

    func testRetryExhaustionWithDamagedSiblingReportsEnabledCountAndUnreadable() throws {
        let rules = try startCooldowns(2)
        let damaged = rules[0]
        let healthy = rules[1]
        try ledger().transaction { $0.usageCooldowns?.rules[0].cooldownMinutes = 0 }.get()

        var env = makeEnv()
        let apply = env.applyShield
        var conflicts = 0
        env.applyShield = { store, data in
            if store == healthy.storeName && data == healthy.selectionData {
                conflicts += 1
                _ = self.ledger().transaction { state in
                    state.usageCooldowns?.rules[1].name = "Busy \(conflicts)"
                }
            }
            return apply(store, data)
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(conflicts, 3)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertEqual(report.enabled, 2)
        XCTAssertEqual(report.armed, 0)
        XCTAssertEqual(report.recordUnreadable, true)
        XCTAssertEqual(shields[damaged.storeName], damaged.selectionData)
        XCTAssertEqual(shields[healthy.storeName], healthy.selectionData)
    }
}

extension FlintDelayedBlockTests {
    func testTriggerCannotClaimSuccessIfPassStartsWhileConfirmingFirstMonitor() throws {
        let pass = emergencyPass()
        var env = makeEnv()
        var committed = false
        var redeemed = false
        env.publishStatus = { committed = true }
        env.registeredActivities = {
            let observed = self.allInventory()
            if committed && !redeemed {
                redeemed = true
                do {
                    let preview = try pass.preview().get()
                    _ = try pass.use(previewRevision: preview.revision, operationID: "during-monitor-readback").get()
                } catch {
                    XCTFail("Expected pass during monitor confirmation: \(error)")
                }
            }
            return observed
        }
        let result = FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "Readback", selection: try nineAppsSelection(), graceMinutes: 0, blockMinutes: 15)
        XCTAssertTrue(redeemed)
        XCTAssertEqual(result, .failure(.recoverySuspended))
        XCTAssertNil(shields[FlintDelayedBlock.storeName])
        XCTAssertEqual(try ledger().peek().get().delayedBlock?.finished, true)
        XCTAssertTrue(registered.keys.allSatisfy { !$0.hasPrefix(FlintDelayedBlock.activityPrefix) })
    }
}

extension FlintDelayedBlockTests {
    func testCooldownStateDecodesLegacyJSONWithoutRevision() throws {
        let legacyJSON = Data("""
        {"rules":[],"retiredActivities":["flint.cooldown.m.deadbeef.11111111-1111-1111-1111-111111111111"],"retiredStores":["flint.cd.deadbeef"]}
        """.utf8)
        let decoded = try JSONDecoder().decode(FlintUsageCooldownState.self, from: legacyJSON)
        XCTAssertTrue(decoded.rules.isEmpty)
        XCTAssertEqual(decoded.retiredStores, ["flint.cd.deadbeef"])
        XCTAssertEqual(decoded.revision, 0)
        XCTAssertTrue(decoded.hasValidStructure)
    }

    func testLostCounterCapacityClearAndCooldownExpirySucceedWithoutExhaustingRetries() throws {
        // Finding 1: 1 metering rule (lost OS event) + 1 cooling rule (1s left) + 1 deleted
        // rule in retiredStores/retiredActivities, filled to 20/20; clock advances 2s inside
        // ensureMonitor for the rotated metering rule so cooling expires before Step 3 matches.
        let normal = cooldownController()
        var meterSel = FamilyActivitySelection()
        meterSel.applicationTokens = [try fictionalRuleToken("f1-meter")]
        var coolSel = FamilyActivitySelection()
        coolSel.applicationTokens = [try fictionalRuleToken("f1-cool")]
        var removedSel = FamilyActivitySelection()
        removedSel.applicationTokens = [try fictionalRuleToken("f1-removed")]

        let metering = try normal.addRule(name: "Metering", selection: meterSel, usageMinutes: 10, cooldownMinutes: 25).get()
        let coolingInit = try normal.addRule(name: "Cooling", selection: coolSel, usageMinutes: 5, cooldownMinutes: 25).get()
        let removedInit = try normal.addRule(name: "Removed", selection: removedSel, usageMinutes: 5, cooldownMinutes: 25).get()

        advance(seconds: 300)
        XCTAssertTrue(normal.reconcile(activity: coolingInit.meterActivity, event: coolingInit.thresholdEvent).failures.isEmpty)
        XCTAssertTrue(normal.reconcile(activity: removedInit.meterActivity, event: removedInit.thresholdEvent).failures.isEmpty)
        // Advance to 1s before `cooling`'s 25m (1500s) cooldown expires.
        advance(seconds: 1499)

        let active = try XCTUnwrap(normal.rulesIfAvailable())
        let meterRule = try XCTUnwrap(active.first { $0.id == metering.id })
        let coolRule = try XCTUnwrap(active.first { $0.id == coolingInit.id })
        let removedRule = try XCTUnwrap(active.first { $0.id == removedInit.id })
        XCTAssertTrue(coolRule.cooling && coolRule.isActiveCooldown(at: instant()))
        XCTAssertFalse(meterRule.cooling)

        try ledger().transaction {
            $0.usageCooldowns = .init(
                rules: [meterRule, coolRule],
                retiredActivities: [removedRule.meterActivity],
                retiredStores: [removedRule.storeName]
            )
        }.get()
        unrelatedActivities = Set((0..<(monitorCapacityLimit - registered.count)).map { "f1.other.\($0)" })
        XCTAssertEqual(allInventory().count, monitorCapacityLimit)

        var env = makeEnv()
        let hasEvent = env.hasMonitorEvent
        var droppedEventOnce = false
        env.hasMonitorEvent = { activity, event in
            if activity == meterRule.meterActivity && event == meterRule.thresholdEvent && !droppedEventOnce {
                droppedEventOnce = true
                return false
            }
            return hasEvent(activity, event)
        }
        let ensure = env.ensureMonitor
        var advancedPastDeadline = false
        env.ensureMonitor = { spec, cal in
            let ok = ensure(spec, cal)
            if ok && spec.ruleID == meterRule.id && spec.name != meterRule.meterActivity && !advancedPastDeadline {
                advancedPastDeadline = true
                self.advance(seconds: 2)
            }
            return ok
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(droppedEventOnce)
        XCTAssertTrue(advancedPastDeadline)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.armed, 2)
        XCTAssertNil(shields[coolRule.storeName])
        XCTAssertNil(shields[removedRule.storeName])
        XCTAssertNil(registered[removedRule.meterActivity])
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(saved.retiredStores.isEmpty)
        XCTAssertTrue(saved.retiredActivities.isEmpty)
    }

    func testCapacityClearCommitSurvivesTwoPriorContentionRetriesAndSkipsNoSlotPartialClear() throws {
        // Part A (Finding 2): Attempt 2 must still run inline capacity clear-commit after 2
        // concurrent edits before capacity clear-commit so the healthy cooling sibling keeps its shield.
        let pair = try startCooldowns(2)
        let removed = pair[0]
        let active = pair[1]
        try ledger().transaction {
            $0.usageCooldowns = .init(
                rules: [active],
                retiredActivities: [removed.meterActivity],
                retiredStores: [removed.storeName]
            )
        }.get()
        registered.removeValue(forKey: active.meterActivity)
        unrelatedActivities = Set((0..<(monitorCapacityLimit - registered.count)).map { "f2a.other.\($0)" })
        XCTAssertEqual(allInventory().count, monitorCapacityLimit)

        var env = makeEnv()
        let readInventory = env.registeredActivities
        var injectedEdits = 0
        env.registeredActivities = {
            let observed = readInventory()
            if injectedEdits < 2 {
                injectedEdits += 1
                _ = self.ledger().transaction { state in
                    state.usageCooldowns?.rules[0].name = "ConcurrentEdit \(injectedEdits)"
                }
            }
            return observed
        }
        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(injectedEdits, 2)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.armed, 1)
        XCTAssertEqual(shields[active.storeName], active.selectionData)
        XCTAssertNotNil(registered[active.meterActivity])
        XCTAssertNil(registered[removed.meterActivity])
        let savedA = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(savedA.retiredStores.isEmpty && savedA.retiredActivities.isEmpty)

        // Part B (Finding 2 imprecise predicate): when `clearedStores` unblocks 0 activities in
        // `preInventory`, do NOT trigger a pointless capacity clear-commit retry.
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.f2b.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        unrelatedActivities = ["flint.rule.sample-schedule"]

        let trio = try startCooldowns(3)
        let failedRemoved = trio[0]
        let absentRemoved = trio[1]
        let activeB = trio[2]
        // `absentRemoved`'s meter is already gone from OS inventory; `failedRemoved`'s meter is still registered.
        registered.removeValue(forKey: absentRemoved.meterActivity)
        registered.removeValue(forKey: activeB.meterActivity)
        try ledger().transaction {
            $0.usageCooldowns = .init(
                rules: [activeB],
                retiredActivities: [failedRemoved.meterActivity, absentRemoved.meterActivity],
                retiredStores: [failedRemoved.storeName, absentRemoved.storeName]
            )
        }.get()
        unrelatedActivities = Set((0..<(monitorCapacityLimit - registered.count)).map { "f2b.other.\($0)" })
        XCTAssertEqual(allInventory().count, monitorCapacityLimit)

        var envB = makeEnv()
        let applyB = envB.applyShield
        var failedClearAttempts = 0
        envB.applyShield = { store, data in
            if store == failedRemoved.storeName && data == nil {
                failedClearAttempts += 1
                return false
            }
            return applyB(store, data)
        }
        let reportB = FlintUsageCooldownController(environment: envB).reconcile()
        XCTAssertFalse(reportB.failures.isEmpty)
        // Without a spurious capacity clear-commit retry, `failedRemoved.storeName` is attempted only once.
        XCTAssertEqual(failedClearAttempts, 1)
        let savedB = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(savedB.retiredStores, [failedRemoved.storeName])
        XCTAssertEqual(savedB.retiredActivities, [failedRemoved.meterActivity])
        XCTAssertNotNil(registered[failedRemoved.meterActivity])
    }

    func testRevisionPreventsRetiredStoreAndDisabledRuleRepairABA() throws {
        // Part A (Finding 3, at-capacity `retiredStores` ABA before capacity clear-commit):
        // Worker B clears `removed.storeName`, then before Worker B's capacity clear-commit
        // Worker A's stale apply re-shields `removed.storeName` and fails to clear it.
        let pair = try startCooldowns(2)
        let removed = pair[0]
        var active = pair[1]
        active.usageRegistered = false
        active.wakeUnavailable = true
        active.needsRepair = true
        try ledger().transaction {
            $0.usageCooldowns = .init(
                rules: [active],
                retiredActivities: [removed.meterActivity],
                retiredStores: [removed.storeName]
            )
        }.get()
        registered.removeValue(forKey: active.meterActivity)
        unrelatedActivities = Set((0..<(monitorCapacityLimit - registered.count)).map { "f3a.other.\($0)" })
        XCTAssertEqual(allInventory().count, monitorCapacityLimit)

        var envBAtCap = makeEnv()
        let applyBAtCap = envBAtCap.applyShield
        let readInvAtCap = envBAtCap.registeredActivities
        var racedAtCap = false
        envBAtCap.registeredActivities = {
            if !racedAtCap {
                racedAtCap = true
                // Stale apply lands and Worker A fails to clear the reinstated store.
                _ = applyBAtCap(removed.storeName, removed.selectionData)
                var envA = self.makeEnv()
                let applyA = envA.applyShield
                envA.applyShield = { store, data in
                    if store == removed.storeName && data == nil { return false }
                    return applyA(store, data)
                }
                _ = FlintUsageCooldownController(environment: envA).reconcile()
            }
            return readInvAtCap()
        }
        envBAtCap.applyShield = { store, data in
            if racedAtCap && store == removed.storeName && data == nil { return false }
            return applyBAtCap(store, data)
        }
        let reportAtCap = FlintUsageCooldownController(environment: envBAtCap).reconcile()
        XCTAssertTrue(racedAtCap)
        XCTAssertFalse(reportAtCap.failures.isEmpty)
        let savedAtCap = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(
            shields[removed.storeName] == nil
                || (savedAtCap.retiredStores.contains(removed.storeName) && registered[removed.meterActivity] != nil)
        )
        XCTAssertEqual(savedAtCap.retiredStores, [removed.storeName])
        XCTAssertNotNil(registered[removed.meterActivity])
        XCTAssertTrue(cooldownController().reconcile().failures.isEmpty)
        XCTAssertNil(shields[removed.storeName])
        XCTAssertNil(registered[removed.meterActivity])

        // Part B (Finding 3, below-capacity `retiredStores` ABA before Step 5):
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.f3b.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        unrelatedActivities = ["flint.rule.sample-schedule"]

        let solo = try XCTUnwrap(startCooldowns(1).first)
        registered.removeValue(forKey: FlintUsageCooldownRule.heartbeatActivity)
        try ledger().transaction {
            $0.usageCooldowns = .init(
                rules: [],
                retiredActivities: [solo.meterActivity],
                retiredStores: [solo.storeName]
            )
        }.get()

        var envBBelow = makeEnv()
        let applyBBelow = envBBelow.applyShield
        let readInvBelow = envBBelow.registeredActivities
        var racedBelow = false
        envBBelow.registeredActivities = {
            if !racedBelow {
                racedBelow = true
                _ = applyBBelow(solo.storeName, solo.selectionData)
                var envA = self.makeEnv()
                let applyA = envA.applyShield
                envA.applyShield = { store, data in
                    if store == solo.storeName && data == nil { return false }
                    return applyA(store, data)
                }
                _ = FlintUsageCooldownController(environment: envA).reconcile()
            }
            return readInvBelow()
        }
        envBBelow.applyShield = { store, data in
            if racedBelow && store == solo.storeName && data == nil { return false }
            return applyBBelow(store, data)
        }
        let reportBelow = FlintUsageCooldownController(environment: envBBelow).reconcile()
        XCTAssertTrue(racedBelow)
        XCTAssertFalse(reportBelow.failures.isEmpty)
        let savedBelow = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(savedBelow.retiredStores, [solo.storeName])
        XCTAssertNotNil(registered[solo.meterActivity])
        XCTAssertTrue(cooldownController().reconcile(activity: solo.meterActivity).failures.isEmpty)
        XCTAssertNil(shields[solo.storeName])
        XCTAssertNil(registered[solo.meterActivity])

        // Part C (Finding 3, disabled rule already at `needsRepair == true` ABA before Step 5):
        try? FileManager.default.removeItem(at: directory)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlintDelayedBlockTests.f3c.\(UUID())")
        marker = nil
        shields = [:]
        registered = [:]
        unrelatedActivities = ["flint.rule.sample-schedule"]

        let disabledInit = try XCTUnwrap(startCooldowns(1).first)
        registered.removeValue(forKey: FlintUsageCooldownRule.heartbeatActivity)
        try ledger().transaction { state in
            state.usageCooldowns?.rules[0].retireForCleanup(at: instant())
            state.usageCooldowns?.rules[0].needsRepair = true
        }.get()

        var envBDisabled = makeEnv()
        let applyBDisabled = envBDisabled.applyShield
        let readInvDisabled = envBDisabled.registeredActivities
        var clearedOnce = false
        var racedDisabled = false
        envBDisabled.applyShield = { store, data in
            if store == disabledInit.storeName && data == nil {
                if racedDisabled { return false }
                clearedOnce = true
            }
            return applyBDisabled(store, data)
        }
        envBDisabled.registeredActivities = {
            if clearedOnce && !racedDisabled {
                racedDisabled = true
                _ = applyBDisabled(disabledInit.storeName, disabledInit.selectionData)
                var envA = self.makeEnv()
                let applyA = envA.applyShield
                envA.applyShield = { store, data in
                    if store == disabledInit.storeName && data == nil { return false }
                    return applyA(store, data)
                }
                _ = FlintUsageCooldownController(environment: envA).reconcile()
            }
            return readInvDisabled()
        }
        let reportDisabled = FlintUsageCooldownController(environment: envBDisabled).reconcile()
        XCTAssertTrue(racedDisabled)
        XCTAssertFalse(reportDisabled.failures.isEmpty)
        let savedDisabled = try XCTUnwrap(ledger().peek().get().usageCooldowns?.rules.first)
        XCTAssertTrue(savedDisabled.needsRepair)
        XCTAssertTrue(savedDisabled.pending)
        XCTAssertNotNil(registered[disabledInit.meterActivity])
        XCTAssertTrue(cooldownController().reconcile(activity: disabledInit.meterActivity).failures.isEmpty)
        XCTAssertNil(shields[disabledInit.storeName])
        XCTAssertNil(registered[disabledInit.meterActivity])
    }

    func testPreserveOnUnavailablePassGatePersistsOrphanReceiptForRecovery() throws {
        // Finding 4: cooling rule deleted with `retiredStores == []` while `pass.usage = .unknown`
        // and a stale apply lands last; exit reconcile must persist `retiredStores` (never drop
        // the receipt on `.preserve`) so the next reconcile after pass recovery clears the shield.
        let rule = try XCTUnwrap(startCooldowns().first)
        registered.removeValue(forKey: FlintUsageCooldownRule.heartbeatActivity)

        var env = makeEnv()
        let ensure = env.ensureMonitor
        env.ensureMonitor = { spec, cal in
            guard spec.name != FlintUsageCooldownRule.heartbeatActivity else { return false }
            return ensure(spec, cal)
        }
        let apply = env.applyShield
        var raced = false
        env.applyShield = { store, data in
            if store == rule.storeName && data != nil && !raced {
                raced = true
                _ = apply(store, nil)
                _ = self.ledger().transaction { state in
                    state.usageCooldowns = .init(
                        rules: [],
                        retiredActivities: [rule.meterActivity],
                        retiredStores: []
                    )
                    state.pass.usage = .unknown
                }
            }
            return apply(store, data)
        }

        let report = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertTrue(raced)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertEqual(shields[rule.storeName], rule.selectionData)
        XCTAssertNotNil(registered[rule.meterActivity])
        let saved = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertEqual(saved.retiredStores, [rule.storeName])
        XCTAssertEqual(saved.retiredActivities, [rule.meterActivity])

        // Once Emergency Pass state recovers, the next reconcile must clear the orphaned shield
        // and retire the surviving meter cleanly.
        try ledger().transaction { $0.pass.usage = .neverUsed }.get()
        let recovered = cooldownController().reconcile(activity: rule.meterActivity)
        XCTAssertTrue(recovered.failures.isEmpty)
        XCTAssertNil(shields[rule.storeName])
        XCTAssertNil(registered[rule.meterActivity])
        let finished = try XCTUnwrap(ledger().peek().get().usageCooldowns)
        XCTAssertTrue(finished.retiredStores.isEmpty)
        XCTAssertTrue(finished.retiredActivities.isEmpty)
    }

    // MARK: - 3B-6 / 3B5-06: Expiry-boundary TOCTOU bounded single reconcile() retry

    func test3B6_TriggerRetriesReconcileOnceWhenPriorBlockExpiresBetweenPreCheckAndTransaction() throws {
        // 1. Start a 3m grace + 15m lock (1080s total) delayed block and advance to T+1079.8s.
        let initialSelection = try nineAppsSelection()
        let first = try controller().trigger(scopeName: "Social", selection: initialSelection, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .started(firstStatus) = first else {
            return XCTFail("Expected initial delayed block to start")
        }
        advance(seconds: 1_079.8)

        // 2. Advance the clock by +0.5s (across blockEnd at 1080s) right after pre-check's
        //    `ledger.read()` observes `isActive == true`, inside `registeredActivities()` before `ledger.transaction`.
        var env = makeEnv()
        let baseRegistered = env.registeredActivities
        var crossedBoundary = false
        env.registeredActivities = {
            if !crossedBoundary {
                crossedBoundary = true
                self.advance(seconds: 0.5)
            }
            return baseRegistered()
        }

        let second = try FlintDelayedBlockController(environment: env)
            .trigger(scopeName: "Social", selection: initialSelection, graceMinutes: 3, blockMinutes: 15)
            .get()
        XCTAssertTrue(crossedBoundary)
        guard case let .started(secondStatus) = second else {
            return XCTFail("3B-6: boundary-crossing trigger must reconcile once and start cleanly, got \(second)")
        }
        XCTAssertNotEqual(secondStatus.id, firstStatus.id)
        if case .grace = secondStatus.phase {} else {
            XCTFail("Expected fresh delayed block to start in .grace phase, got \(secondStatus.phase)")
        }

        // 3. Corrupt delayedBlock structure must NEVER retry and must fail closed with .stateUnavailable
        //    (and generic Open Flint recovery guidance).
        try ledger().transaction { state in
            state.delayedBlock?.graceSeconds = -60
        }.get()
        let corruptResult = controller().trigger(scopeName: "Social", selection: initialSelection, graceMinutes: 3, blockMinutes: 15)
        XCTAssertEqual(corruptResult, .failure(.stateUnavailable))
        XCTAssertEqual(
            FlintDelayedBlockError.stateUnavailable.errorDescription,
            "Flint couldn’t read its protection state, so nothing was changed. Open Flint to check."
        )

        // 4. Emergency Pass recovery suspended must NEVER retry and must fail closed with .recoverySuspended.
        try ledger().transaction { state in
            state.delayedBlock = nil
            let at = instant()
            let commitment = FlintPassCommitment(
                id: FlintDelayedBlock.commitmentID,
                name: "Social",
                kind: .delayedBlock,
                naturalStart: at.wall,
                naturalEnd: at.wall.addingTimeInterval(15 * 60),
                storeName: FlintDelayedBlock.storeName,
                activityName: FlintDelayedBlock.activityPrefix + secondStatus.id.uuidString,
                wasEnforcing: true,
                tier: .hardcore
            )
            let scope = FlintPassScope(
                revision: "rev-db",
                sessions: [],
                rules: [commitment],
                stores: [FlintDelayedBlock.storeName]
            )
            let recovery = FlintPassRecovery(
                operationID: "op-db-pass",
                at: at,
                scope: scope,
                carrierName: FlintEmergencyPassController.carrierPrefix + "db"
            )
            _ = try state.consumePass(operationID: recovery.operationID, hasActiveCommitment: true, at: at).get()
            state.emergencyRecovery = recovery
            state.passLimitThresholds = [:]
            state.passSuppressedFocusOwners = []
        }.get()
        let suspendedResult = controller().trigger(scopeName: "Social", selection: initialSelection, graceMinutes: 3, blockMinutes: 15)
        XCTAssertEqual(suspendedResult, .failure(.recoverySuspended))
    }
}
