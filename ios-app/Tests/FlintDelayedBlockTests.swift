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
            self.authorizedEnforcement.toggle()
            writes += 1
            return apply(name, data)
        }
        let result = FlintUsageCooldownController(environment: env).reconcile()
        XCTAssertEqual(result.armed, 0)
        XCTAssertFalse(result.failures.isEmpty)
        XCTAssertEqual(writes, 3)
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

    private func emergencyPass() -> FlintEmergencyPassController {
        FlintEmergencyPassController(environment: .init(
            ledger: { self.ledger() },
            clock: clock,
            scope: { s, at in
                try FlintEmergencyPassScope.load(state: s, at: at, defaults: self.defaults,
                                                 calendar: self.calendar, hasThresholdShield: { _ in false })
            },
            registerCarrier: { _, _, _ in },
            terminate: { _, _ in },
            release: { sc in for store in sc.stores { self.shields.removeValue(forKey: store) } },
            resume: { _, _ in },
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
}
