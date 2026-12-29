import XCTest
import CryptoKit
import Darwin
import FamilyControls
@testable import Flint
@testable import FlintCore

final class FlintSleepRuleArbiterTests: XCTestCase {
    @MainActor
    func testFirstSaveCompetitionNeverRebasesAnOpenDraftOrRetry() throws {
        for hour in [21, 22] {
            for retry in [false, true] {
                let h = try RuleHarness(); defer { h.clean() }
                let rules = FlintSleepRulesController(environment: h.environment)
                let vm = SleepModeViewModel(controller: .init(rules: rules), snapshot: rules.editorSnapshot,
                                            groups: { [] }, health: { nil })
                let original = vm.config
                XCTAssertEqual(original.origin, .absent)
                if retry {
                    h.saveAllowed = false
                    vm.applyNow()
                    XCTAssertEqual(vm.flow.result, .unavailable)
                    h.saveAllowed = true
                }
                let other = FlintSleepRulesController(environment: h.environment)
                var competing = try XCTUnwrap(other.editorSnapshot()).config
                competing.schedule.startHour = hour
                XCTAssertEqual(other.save(competing), .applied)
                let file = h.directory.appendingPathComponent("flint-sleep-pair.v2")
                let winner = try Data(contentsOf: file)
                vm.refresh()
                if retry { vm.flow.checkAgain() } else { vm.applyNow() }
                XCTAssertEqual(vm.flow.result, .staleRevision)
                XCTAssertEqual(vm.config, original)
                XCTAssertEqual(rules.save(original), .staleRevision)
                XCTAssertEqual(try Data(contentsOf: file), winner)
                let reopened = try XCTUnwrap(other.editorSnapshot()).config
                XCTAssertEqual(reopened.origin, .stored(1))
                XCTAssertEqual(reopened.schedule.startHour, hour)
                XCTAssertEqual(other.save(reopened), .applied)
                XCTAssertEqual(other.editorSnapshot()?.config.revision, 2)
                var edited = reopened
                edited.revision = 2
                XCTAssertEqual(other.save(edited), .staleRevision)
            }
        }
    }

    func testIdenticalDecodedFirstRevisionRequiresAnExistingRecord() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let rules = FlintSleepRulesController(environment: h.environment)
        let draft = try XCTUnwrap(rules.editorSnapshot()).config
        let bytes = try JSONEncoder().encode(draft)
        let decoded = try JSONDecoder().decode(FlintSleepConfig.self, from: bytes)
        XCTAssertEqual(decoded, draft)
        XCTAssertEqual(draft.origin, .absent)
        XCTAssertEqual(decoded.origin, .stored(1))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["enabled", "schedule", "sleepAssist", "morningAssist",
                                          "morningAssistMinutes", "revision", "contractVersion"])
        XCTAssertEqual(rules.save(decoded), .staleRevision)
        XCTAssertTrue(FlintSleepRulesController.persist(bytes, in: h.defaults))
        XCTAssertEqual(rules.save(draft), .staleRevision)
        XCTAssertEqual(rules.save(decoded), .applied)
        XCTAssertEqual(rules.editorSnapshot()?.config.revision, 2)
    }

    func testFirstSaveConfirmationCannotOverwriteAnotherFirstPublication() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let rules = FlintSleepRulesController(environment: h.environment)
        var draft = try XCTUnwrap(rules.editorSnapshot()).config
        draft.enabled = true
        draft.sleepAssist = .windDown
        draft.nightBreakLevel = .hardcore
        guard case let .confirmationRequired(ticket, _) = rules.save(draft) else { return XCTFail() }
        XCTAssertEqual(rules.save(.default), .applied)
        XCTAssertEqual(rules.save(draft, confirmation: ticket, origin: .interactive), .staleRevision)
        XCTAssertEqual(rules.editorSnapshot()?.rules.count, 0)
        XCTAssertEqual(rules.editorSnapshot()?.config.revision, 1)
    }

    #if DEBUG
    private final class UnflushedSuite: UserDefaults, FlintRuleIndexFixture {
        var directory: URL!
        var pairDirectory: URL { directory }
        var failure: FlintSleepPair.Step?
        var permitsPublishedRead = true
        override func synchronize() -> Bool { false }
        func permits(_ step: FlintSleepPair.Step) -> Bool { step != failure }
    }

    @MainActor
    func testUnchangedSleepReceiptRetryAndUncertainReadback() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let suite = try XCTUnwrap(UnflushedSuite(suiteName: h.suite))
        suite.directory = h.directory
        var env = h.environment; env.defaults = suite
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: env))
        let rules = FlintSleepRulesController(environment: env)
        let vm = SleepModeViewModel(controller: .init(rules: rules), snapshot: rules.editorSnapshot,
                                    groups: { [] }, health: { nil })
        XCTAssertEqual(vm.config, .default)
        vm.applyNow()
        XCTAssertEqual(vm.saveMessage, SleepModeViewModel.savedConfirmationMessage)
        XCTAssertEqual(vm.config.revision, 1)
        XCTAssertEqual(vm.config, rules.editorSnapshot()?.config)
        let file = h.directory.appendingPathComponent("flint-sleep-pair.v2")
        let first = try Data(contentsOf: file)
        suite.failure = .replace
        vm.applyNow()
        XCTAssertEqual(vm.flow.result, .unavailable)
        XCTAssertEqual(try Data(contentsOf: file), first)
        XCTAssertEqual(vm.saveMessage, "Sleep wasn’t saved. Your draft is here.")
        vm.flow.checkAgain()
        XCTAssertNotNil(vm.flow.retry.message)
        suite.failure = nil
        vm.flow.checkAgain()
        XCTAssertNil(vm.flow.retry.message)
        XCTAssertEqual(vm.saveMessage, SleepModeViewModel.savedConfirmationMessage)
        XCTAssertEqual(vm.config.revision, 2)
        XCTAssertEqual(rules.editorSnapshot()?.rules.count, 0)
        vm.config.schedule.startHour = 21
        XCTAssertNil(vm.saveMessage)
        let draft = vm.config
        suite.permitsPublishedRead = false
        vm.applyNow()
        XCTAssertTrue(vm.needsReopen)
        XCTAssertEqual(vm.config, draft)
        XCTAssertEqual(vm.saveMessage, FlintSleepRulesController.unconfirmedSave)
        vm.applyNow()
        XCTAssertEqual(rules.editorSnapshot()?.config.revision, 3)
    }

    @MainActor
    func testSleepRejectsMissingOrMismatchedEditorReadback() throws {
        for missing in [true, false] {
            let h = try RuleHarness(); defer { h.clean() }
            let rules = FlintSleepRulesController(environment: h.environment)
            var checking = false
            let vm = SleepModeViewModel(controller: .init(rules: rules), snapshot: {
                guard checking else { return rules.editorSnapshot() }
                guard !missing, var stale = rules.editorSnapshot() else { return nil }
                stale.config.schedule.startHour = 20
                return stale
            }, groups: { [] }, health: { nil })
            let draft = vm.config
            checking = true
            vm.applyNow()
            XCTAssertEqual(vm.config, draft)
            XCTAssertEqual(vm.flow.result, .invalid(FlintSleepRulesController.unconfirmedSave))
            XCTAssertTrue(vm.needsReopen)
        }
    }

    func testUnflushedGuardAndWebStateSurviveReopenAndFailedReplacement() throws {
        let h = try RuleHarness(); defer { h.clean() }
        func reopen() throws -> UserDefaults {
            let suite = try XCTUnwrap(UnflushedSuite(suiteName: h.suite))
            suite.directory = h.directory
            return suite
        }
        let first = try reopen()
        let consent = FlintRemovalGuardPreference(enabled: true, disclosedAt: h.now, disclosureVersion: 1)
        try FlintRemovalGuardPreference.Store(defaults: first).save(consent)
        try FlintRemovalGuardReconciler.markMigration(defaults: first)
        let config = FlintWebRestrictions(enabled: true, applyDuringSchedules: true)
        let envelope = FlintWebRestrictionChildren.Envelope()
        XCTAssertTrue(FlintWebRestrictions.writeStorage(to: first, config: config,
            children: try JSONEncoder().encode(envelope)))
        XCTAssertNil(h.defaults.object(forKey: FlintRemovalGuardPreference.key))
        XCTAssertNil(h.defaults.object(forKey: FlintRemovalGuardReconciler.migrationKey))
        XCTAssertNil(h.defaults.object(forKey: FlintWebRestrictions.storageKey))

        let stage = h.directory.appendingPathComponent("flint-rule-index.v1.stage")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        XCTAssertThrowsError(try FlintRemovalGuardPreference.Store(defaults: first).save(.init()))
        XCTAssertFalse(FlintWebRestrictions.default.save(to: first))
        let second = try reopen()
        XCTAssertTrue(FlintRemovalGuardSettings.capture(defaults: second))
        XCTAssertTrue(try FlintRemovalGuardReconciler.migrationComplete(defaults: second))
        XCTAssertEqual(FlintWebRestrictions.loadForEnforcement(from: second), config)
        XCTAssertEqual(FlintWebRestrictionChildren(defaults: second).read(), .available(envelope))
        try FileManager.default.removeItem(at: h.directory.appendingPathComponent("flint-rule-index.v1"))
        XCTAssertThrowsError(try FlintRemovalGuardReconciler.migrationComplete(defaults: second))
        XCTAssertEqual(FlintRemovalGuardPreference.Store(defaults: second).load(), .unavailable)
        XCTAssertNil(FlintWebRestrictions.loadForEnforcement(from: second))
    }

    func testUnflushedLegacyUndoSurvivesColdReadAndRejectsConflictingIntent() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let key = FlintRuleStoreKey.schedules.rawValue
        let before = try JSONEncoder().encode([h.schedule(tier: .hardcore)])
        let after = Data("[]".utf8)
        let payload = try PropertyListSerialization.data(fromPropertyList: [
            "version": 1, "before": ["rules": before], "after": ["rules": after]
        ], format: .binary, options: 0)
        let journal = Data(SHA256.hash(data: payload)) + payload
        h.defaults.set(journal, forKey: FlintSleepPair.pending)
        h.defaults.set(after, forKey: key)
        let first = try XCTUnwrap(UnflushedSuite(suiteName: h.suite))
        first.directory = h.directory
        first.failure = .replace
        XCTAssertFalse(FlintSleepPair.ready(first, recover: true))
        first.failure = nil
        XCTAssertTrue(FlintSleepPair.ready(first, recover: true))
        let second = try XCTUnwrap(UnflushedSuite(suiteName: h.suite))
        second.directory = h.directory
        XCTAssertEqual(FlintSleepPair.object(key, in: second) as? Data, before)
        XCTAssertEqual(h.defaults.data(forKey: FlintSleepPair.pending), journal)
        XCTAssertEqual(h.defaults.data(forKey: key), after)
        second.set(Data("third".utf8), forKey: key)
        XCTAssertFalse(FlintSleepPair.ready(second, recover: true))
    }

    func testFocusProjectionRejectsFailedStartClearAndUnreadableIndex() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let suite = try XCTUnwrap(UnflushedSuite(suiteName: h.suite))
        suite.directory = h.directory
        let store = FlintGroupStore(fixture: suite)
        let session = FlintActiveSession(id: "active", name: "Focus", startedAt: h.now,
            endsAt: h.now.addingTimeInterval(900), breakLevel: .easy, monitorName: "flint.session.active")
        let index = h.directory.appendingPathComponent("flint-rule-index.v1")
        let stage = index.appendingPathExtension("stage")
        let selection = FamilyActivitySelection()
        let fm = FileManager.default
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        XCTAssertFalse(store.persistProjection(session, selection: selection))
        XCTAssertNil(store.sessionSelectionOwner())
        try fm.removeItem(at: stage)
        XCTAssertTrue(store.persistProjection(session, selection: selection))
        let before = try Data(contentsOf: index)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        XCTAssertFalse(store.retireProjection())
        XCTAssertEqual(try Data(contentsOf: index), before)
        XCTAssertEqual(store.loadActiveSession(), session)
        XCTAssertEqual(store.sessionSelectionOwner(), session.id)
        try fm.removeItem(at: stage)
        try Data("bad".utf8).write(to: index)
        XCTAssertTrue(store.hasActiveSessionRecord())
        XCTAssertFalse(store.retireProjection())
        XCTAssertFalse(store.persistProjection(session, selection: selection))
        try before.write(to: index)
        XCTAssertTrue(store.retireProjection())
        XCTAssertFalse(store.hasActiveSessionRecord())
        XCTAssertNil(store.sessionSelectionOwner())
    }

    func testFileBackedBootstrapAndReopenWithoutPreferenceFlush() throws {
        let h = try RuleHarness(); defer { h.clean() }
        func environment() throws -> FlintRuleReloadEnvironment {
            let suite = try XCTUnwrap(UnflushedSuite(suiteName: h.suite))
            suite.directory = h.directory
            var env = h.environment; env.defaults = suite
            return env
        }
        let first = try environment()
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: first))
        XCTAssertEqual(FlintRuleInitialization.receipt(in: try XCTUnwrap(first.defaults)), .complete)
        XCTAssertNil(h.defaults.object(forKey: FlintRuleInitialization.receiptKey))
        let controller = FlintSleepRulesController(environment: first)
        XCTAssertEqual(controller.editorSnapshot()?.rules.count, 0)
        XCTAssertEqual(controller.save(.init(enabled: true, sleepAssist: .windDown)), .applied)
        let other = try environment()
        XCTAssertEqual(FlintSleepRulesController(environment: other).editorSnapshot()?.rules.count, 1)
        XCTAssertEqual(other.observedRules(FlintLimitRule.self)?.count, 0)
        XCTAssertEqual(other.observedRules(FlintOpenLimitRule.self)?.count, 0)
        try FileManager.default.removeItem(at: h.directory.appendingPathComponent("flint-rule-index.v1"))
        XCTAssertNil(other.observedRules(FlintScheduleRule.self))
        XCTAssertNil(other.observedRules(FlintLimitRule.self))
    }
    #endif

    func testCancelQueuedSleepDeletionCommitsSettingAndRuleTogether() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var night = h.schedule(tier: .hardcore); night.id = FlintSleepRulesController.nightID
        let active = h.install(night)
        let config = FlintSleepConfig(enabled: true, schedule: night.schedule, sleepAssist: .windDown,
                                      nightBreakLevel: .hardcore)
        XCTAssertTrue(FlintSleepRulesController.persist(try JSONEncoder().encode(config), in: h.defaults))
        let writer = try XCTUnwrap(TransientDefaults(suiteName: h.suite))
        var env = h.environment; env.defaults = writer
        let editor = FlintSleepRulesController(environment: env)
        var next = try XCTUnwrap(editor.editorSnapshot()).config; next.enabled = false
        guard case .deletionBlocked = editor.save(next) else { return XCTFail() }
        // Seed a pre-upgrade deletion directly; new saves can never create one.
        var seeded = active
        var metadata = try XCTUnwrap(seeded.protection)
        metadata.revision += 1
        metadata.queuedChange = .init(action: .delete, baseRevision: metadata.revision,
            window: try XCTUnwrap(metadata.occurrence), snapshot: nil, fingerprint: "delete:sleep.night")
        metadata.queuedChange?.previousNightAssist = .windDown
        seeded.protection = metadata
        next.revision = 2; next.sleepAssist = .off
        XCTAssertTrue(FlintDesiredRules.save([seeded], key: .schedules, to: writer, sleepData: try JSONEncoder().encode(next)))
        let expected = try XCTUnwrap(editor.editorSnapshot()?.rules.first?.protection)
        let file = h.directory.appendingPathComponent("flint-sleep-pair.v2")
        let before = try Data(contentsOf: file)
        let arbiter = FlintRuleArbiter(environment: env)
        for step in FlintSleepPair.Step.allCases {
            writer.fault = step
            XCTAssertEqual(arbiter.cancelQueued(FlintScheduleRule.self, id: night.id, expected: expected), .unavailable)
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
        writer.fault = nil
        XCTAssertEqual(arbiter.cancelQueued(FlintScheduleRule.self, id: night.id, expected: expected), .applied)
        let saved = try XCTUnwrap(FlintSleepRulesController(environment: h.environment).editorSnapshot())
        XCTAssertTrue(saved.config.enabled)
        XCTAssertEqual(saved.config.sleepAssist, .windDown)
        XCTAssertEqual(saved.config.revision, 3)
        XCTAssertEqual(saved.rules.first?.activityName, active.activityName)
        XCTAssertNil(saved.rules.first?.protection?.queuedChange)
        XCTAssertEqual(arbiter.cancelQueued(FlintScheduleRule.self, id: night.id, expected: expected), .staleRevision)
    }
    func testAmbiguousSleepCannotBootstrapOrMigrateSchedules() throws {
        let legacy = FlintSleepConfig(enabled: true, sleepAssist: .windDown, revision: nil, contractVersion: nil)
        let key = FlintRuleStoreKey.schedules
        for source in [nil, Data("[]".utf8), Data("invalid".utf8)] as [Data?] {
            let h = try RuleHarness(); defer { h.clean() }
            let bytes = try JSONEncoder().encode(legacy)
            h.defaults.set(bytes, forKey: FlintSleepRulesController.key)
            if let source { h.defaults.set(source, forKey: key.rawValue) }
            for _ in 0..<2 {
                XCTAssertFalse(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
                XCTAssertNil(h.environment.rulesForDisplay(FlintScheduleRule.self))
                XCTAssertNil(FlintSleepRulesController(environment: h.environment).editorSnapshot())
                XCTAssertNil(h.defaults.object(forKey: key.marker))
                XCTAssertNil(h.defaults.object(forKey: key.ownership))
                XCTAssertNil(h.defaults.object(forKey: FlintRuleStoreKey.limits.marker))
                XCTAssertEqual(h.defaults.data(forKey: key.rawValue), source)
                XCTAssertEqual(h.defaults.data(forKey: FlintSleepRulesController.key), bytes)
                XCTAssertFalse(FileManager.default.fileExists(atPath: h.directory.appendingPathComponent("flint-sleep-pair.v2").path))
            }
        }
    }

    func testExistingEmptyOrUnrelatedPairCannotReplaceRequiredSleep() throws {
        for work in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            let config = FlintSleepConfig(enabled: true, morningAssist: .fullAssist)
            let rows = work ? [h.schedule(tier: .easy)] : []
            XCTAssertTrue(FlintDesiredRules.save(rows, key: .schedules, to: h.defaults,
                sleepData: try JSONEncoder().encode(config)))
            let file = h.directory.appendingPathComponent("flint-sleep-pair.v2")
            let original = try Data(contentsOf: file)
            XCTAssertNil(h.environment.observedRules(FlintScheduleRule.self))
            XCTAssertEqual(FlintSleepRulesController(environment: h.environment).save(.default), .unavailable)
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertTrue(h.cleared.isEmpty && h.center.stops.isEmpty)
        }
    }

    func testLegacySleepMigrationBacksUpOnlyMatchingEnabledWindow() throws {
        for enabled in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            var night = h.schedule(tier: .easy)
            night.id = FlintSleepRulesController.nightID
            night.enabled = enabled
            night.protection = nil
            let config = FlintSleepConfig(enabled: true, schedule: night.schedule, sleepAssist: .windDown,
                                          revision: nil, contractVersion: nil)
            let source = try JSONEncoder().encode([night])
            let key = FlintRuleStoreKey.schedules
            h.defaults.set(source, forKey: key.rawValue)
            h.defaults.set(try JSONEncoder().encode(config), forKey: FlintSleepRulesController.key)
            let snapshot = FlintSleepRulesController(environment: h.environment).editorSnapshot()
            XCTAssertEqual(snapshot?.rules.first?.id, enabled ? night.id : nil)
            XCTAssertEqual(h.backup(key.original), enabled ? source : nil)
            XCTAssertEqual(h.defaults.data(forKey: key.rawValue), source)
        }
    }

    func testSameSleepControllerResolvesAgainForRetrySaveAndReopen() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var available = false
        let controller = FlintSleepRulesController(resolve: {
            var env = h.environment
            if !available { env.defaults = nil; env.lockDirectory = nil }
            return env
        })
        XCTAssertNil(controller.editorSnapshot())
        XCTAssertEqual(controller.save(.default), .unavailable)
        available = true
        var draft = try XCTUnwrap(controller.editorSnapshot()).config
        draft.enabled = true; draft.sleepAssist = .windDown
        XCTAssertEqual(controller.save(draft), .applied)
        let reopened = try XCTUnwrap(FlintSleepRulesController(environment: h.environment).editorSnapshot())
        XCTAssertEqual(reopened.rules.map(\.id), [FlintSleepRulesController.nightID])
        XCTAssertEqual(reopened.config.revision, 1)
    }

    #if DEBUG
    func testRecoveryFailureAndAmbiguousInitializationHavePrivateStages() throws {
        let h = try RuleHarness(); defer { h.clean() }
        try Data().write(to: h.recoveryDirectory)
        let failure = FlintStorageDiagnostics.capture {
            XCTAssertFalse(FlintRuleRecovery.retain(Data([1]), key: "secret", defaults: h.defaults, directory: h.recoveryDirectory))
        }
        XCTAssertTrue(failure.contains("Recovery file creation"))
        XCTAssertFalse(failure.contains("secret") || failure.contains("/"))
        h.defaults.set(Data("unknown".utf8), forKey: FlintSleepRulesController.key)
        let detail = FlintStorageDiagnostics.capture {
            XCTAssertFalse(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        }
        XCTAssertTrue(detail.contains("Sleep configuration validation failed"))
    }
    #endif

    func testUnavailableSuiteCanRetryAndPinsOnlySuccessfulIdentity() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let suite = UserDefaults.FlintSuite()
        XCTAssertNil(suite.resolve { nil })
        XCTAssertTrue(suite.resolve { h.defaults } === h.defaults)
        XCTAssertTrue(suite.resolve { XCTFail("Already resolved"); return nil } === h.defaults)
    }

    func testNestedRuleLockReusesAliasedContainerAndDefersNotification() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let link = h.directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: h.directory)
        var nested = h.environment
        nested.lockDirectory = link.appendingPathComponent("rules", isDirectory: true)
        var notified = false
        let held = FlintRuleStoreLock.withLock(environment: h.environment) {
            let entered = FlintRuleStoreLock.withLock(environment: nested) {
                FlintRuleStoreLock.afterUnlock(environment: nested) { notified = true }
                return true
            }
            XCTAssertFalse(notified)
            return entered == true
        }
        XCTAssertEqual(held, true)
        XCTAssertTrue(notified)
    }

    #if DEBUG
    func testRetryDiagnosticIsScopedAndReportsOnlyStageAndErrno() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let lock = h.directory.appendingPathComponent("flint-sleep-pair.lock")
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: h.directory.appendingPathComponent("private"))
        let detail = FlintStorageDiagnostics.capture { XCTAssertFalse(FlintSleepPair.ready(h.defaults)) }
        XCTAssertEqual(detail, "Pair lock open, errno \(ELOOP)")
        XCTAssertEqual(FlintStorageDiagnostics.capture {}, "No storage failure captured.")
    }
    #endif

    func testMixedAllowListShowsOnlyAppsAndBlockListKeepsSites() throws {
        var picks = FamilyActivitySelection()
        picks.applicationTokens = [try fictionalRuleToken("allowed")]
        picks.categoryTokens = [try fictionalRuleToken("category")]
        picks.webDomainTokens = [try fictionalRuleToken("site")]
        let allowed = picks.scheduleSelection(allowList: true)
        XCTAssertEqual(allowed.applicationTokens, picks.applicationTokens)
        XCTAssertTrue(allowed.categoryTokens.isEmpty)
        XCTAssertTrue(allowed.webDomainTokens.isEmpty)
        XCTAssertEqual(allowed.flintPickedTargets.count, 1)
        XCTAssertEqual(picks.scheduleSelection(allowList: false).flintPickedTargets.count, 2)
    }

    func testContendedSleepFencesScheduleButAppliesIndependentLimitThreshold() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(h.schedule(tier: .easy))
        let limit = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 30,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")))
        let fd = open(h.directory.appendingPathComponent("flint-sleep-pair.lock").path, O_RDWR)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        var env = h.environment
        var marked: [String] = []
        env.markLimitThreshold = { marked.append($0.id); _ = $1 }
        let monitor = FlintRuleMonitor(environment: env)
        XCTAssertTrue(monitor.handle(.end, activity: schedule.activityName))
        XCTAssertTrue(h.center.stops.isEmpty)
        XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertNil(FlintSleepRulesController(environment: env).editorSnapshot())
        XCTAssertTrue(monitor.handle(.threshold(limit.eventName), activity: limit.activityName))
        XCTAssertEqual(marked, [limit.id])
        XCTAssertEqual(h.appliedLimits, [limit])
    }

    private final class TransientDefaults: UserDefaults, FlintPairFixture {
        var failReads = false
        var rejectSleepWrite = false
        var fault: FlintSleepPair.Step?
        var pairDirectory: URL {
            FileManager.default.temporaryDirectory.appendingPathComponent(string(forKey: "flint.fixture.pairDirectory")!)
        }
        func permits(_ step: FlintSleepPair.Step) -> Bool {
            if rejectSleepWrite, step == .replace {
                rejectSleepWrite = false
                return false
            }
            return step != fault
        }
        override func synchronize() -> Bool {
            if failReads { return false }
            return super.synchronize()
        }
    }

    func testEveryPrecommitFailurePreservesBothValuesAndRetryPreservesSiblings() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var night = h.schedule(tier: .easy)
        night.id = FlintSleepRulesController.nightID
        let previous = h.install(night)
        let config = FlintSleepConfig(enabled: true, schedule: previous.schedule, sleepAssist: .windDown)
        let writer = try XCTUnwrap(TransientDefaults(suiteName: h.suite))
        let key = FlintRuleStoreKey.schedules
        let original = try JSONEncoder().encode(config)
        XCTAssertTrue(FlintSleepRulesController.persist(original, in: writer))
        let next = try JSONEncoder().encode(FlintSleepConfig(revision: 2))
        for step in FlintSleepPair.Step.allCases {
            writer.fault = step
            XCTAssertFalse(FlintDesiredRules.save([FlintScheduleRule](), key: key, to: writer, sleepData: next))
            let reopened = try XCTUnwrap(UserDefaults(suiteName: h.suite))
            XCTAssertEqual(FlintSleepConfig.load(from: reopened), config)
            XCTAssertEqual(FlintGroupStore(suiteName: h.suite)?.loadRules(), [previous])
        }
        writer.fault = nil
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: key, to: writer))
        XCTAssertEqual(FlintSleepPair.configData(in: h.defaults), original)
        XCTAssertTrue(FlintSleepRulesController.persist(next, in: writer))
        XCTAssertEqual(FlintGroupStore(suiteName: h.suite)?.loadRules(), [])
        XCTAssertNil(h.defaults.object(forKey: FlintSleepPair.pending))
    }

    func testRecoveryNeverOverwritesNewerScheduleOrUnknownJournal() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let old = h.schedule(tier: .easy)
        let before = try JSONEncoder().encode([old])
        let payload = try PropertyListSerialization.data(fromPropertyList: [
            "version": 1, "before": ["rules": before], "after": ["rules": Data("[]".utf8)]
        ], format: .binary, options: 0)
        let record = Data(SHA256.hash(data: payload)) + payload
        var newer = old
        newer.name = "Newer"
        let bytes = try JSONEncoder().encode([newer])
        h.defaults.set(bytes, forKey: FlintRuleStoreKey.schedules.rawValue)
        for journal in [record, Data("unknown".utf8)] {
            h.defaults.set(journal, forKey: FlintSleepPair.pending)
            XCTAssertNil(FlintSleepRulesController(environment: h.environment).editorSnapshot())
            FlintSchedulesController(environment: h.environment).reload()
            XCTAssertTrue(h.center.stops.isEmpty)
            XCTAssertTrue(h.cleared.isEmpty)
            XCTAssertEqual(h.defaults.data(forKey: FlintRuleStoreKey.schedules.rawValue), bytes)
            XCTAssertEqual(h.defaults.data(forKey: FlintSleepPair.pending), journal)
        }
        h.defaults.set(record, forKey: FlintSleepPair.pending)
        h.defaults.set(Data("[]".utf8), forKey: FlintRuleStoreKey.schedules.rawValue)
        XCTAssertFalse(FlintSleepPair.ready(h.defaults))
        XCTAssertTrue(FlintSleepPair.ready(h.defaults, recover: true))
        XCTAssertEqual(h.defaults.data(forKey: FlintRuleStoreKey.schedules.rawValue), before)
    }

    @MainActor
    func testSleepReadFailureHidesPreviousProtectionAndRetainsDraftUntilRetry() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var night = h.schedule(tier: .easy)
        night.id = FlintSleepRulesController.nightID
        var readable = true
        let vm = SleepModeViewModel(snapshot: { readable ? (.default, [night]) : nil },
                                    groups: { [] }, health: { nil })
        XCTAssertTrue(vm.nightArmed)
        vm.config.schedule.startHour = 20
        readable = false
        vm.refresh()
        XCTAssertTrue(vm.hasDraft)
        XCTAssertTrue(vm.effectiveRules.isEmpty)
        XCTAssertFalse(vm.nightArmed)
        XCTAssertEqual(vm.retryLabel, "Retry loading Sleep settings")
        XCTAssertNil(vm.retry.message)
        vm.retryRegistration()
        let first = vm.retry.message
        vm.retryRegistration()
        XCTAssertNotEqual(first, vm.retry.message)
        XCTAssertEqual(vm.retry.attempt, 2)
        vm.refresh()
        XCTAssertEqual(vm.retry.attempt, 2)
        readable = true
        vm.retryRegistration()
        XCTAssertEqual(vm.retry.attempt, 3)
        XCTAssertTrue(vm.nightArmed)
        XCTAssertEqual(vm.config.schedule.startHour, 20)
    }

    @MainActor
    func testRulesRetrySeparatesReadFailureFromProtectionFailure() {
        let failure = FlintArmingHealth.Failure(activityName: "schedules", reason: "Protection failed")
        var feedback = RetryFeedback()
        var posts: [String] = []
        for (missing, failures, expected) in [
            (true, [failure], "Saved schedules are still unavailable."),
            (false, [failure], "Schedules still need attention."),
            (false, [], "Schedules reloaded.")
        ] {
            let health = FlintArmingHealth(domains: ["schedules": .init(attempted: 1, failures: failures)])
            for _ in 0..<2 {
                let attempt = posts.count + 1
                feedback.report(TodayView.retryOutcome(readFailed: missing, health: health)) { posts.append($0) }
                XCTAssertEqual(feedback.message, "Retry \(attempt): \(expected)")
                XCTAssertEqual(posts.last, feedback.message)
                feedback.clear()
                XCTAssertNil(feedback.message)
                XCTAssertEqual(posts.count, attempt)
            }
        }
    }

    @MainActor
    func testRepeatedTodayAndSaveRetryFeedbackIsPerTap() {
        var feedback = RetryFeedback()
        var spoken: [String] = []
        for attempt in 1...2 {
            feedback.report(TodayView.retryOutcome(readFailed: true, health: .init())) { spoken.append($0) }
            XCTAssertEqual(spoken.count, attempt)
            XCTAssertEqual(spoken.last, feedback.message)
        }
        XCTAssertNotEqual(spoken.first, spoken.last)
        feedback.clear()
        XCTAssertNil(feedback.message)
        XCTAssertEqual(spoken.count, 2)
        feedback.report("Recovered") { spoken.append($0) }
        XCTAssertEqual(spoken.last, "Retry 3: Recovered")
        XCTAssertEqual(spoken.count, 3)
        let flow = RuleMutationFlow()
        var available = false
        flow.run(scope: "Sleep", canRetrySave: true, operation: { _ in available ? .applied : .unavailable })
        XCTAssertNil(flow.retry.message)
        flow.checkAgain()
        let first = flow.retry.message
        flow.checkAgain()
        XCTAssertNotEqual(flow.retry.message, first)
        XCTAssertEqual(flow.retry.attempt, 2)
        available = true
        flow.checkAgain()
        XCTAssertEqual(flow.retry.attempt, 3)
        XCTAssertEqual(flow.result, .applied)
    }

    func testOnlyConfirmedAppGroupFlushCanRecoverAFalseResult() {
        func confirmed(_ version: Int, group: Bool, container: Bool, domain: Bool) -> Bool {
            UserDefaults.flintSynchronizeDecision(flush: false, osMajorVersion: version,
                isAppGroupInstance: group, containerAvailable: container, appGroupFlush: { domain })
        }
        XCTAssertTrue(confirmed(27, group: true, container: true, domain: true))
        XCTAssertFalse(confirmed(26, group: true, container: true, domain: true))
        XCTAssertFalse(confirmed(27, group: false, container: true, domain: true))
        XCTAssertFalse(confirmed(27, group: true, container: false, domain: true))
        XCTAssertFalse(confirmed(27, group: true, container: true, domain: false))
        XCTAssertTrue(UserDefaults.flintSynchronizeDecision(flush: true, osMajorVersion: 27,
            isAppGroupInstance: false, containerAvailable: false, appGroupFlush: { XCTFail(); return false }))
    }

    func testUpgradeRetryReadsIntactRulesAndClearsFailure() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let defaults = try XCTUnwrap(TransientDefaults(suiteName: h.suite))
        var env = h.environment; env.defaults = defaults
        var legacy = h.schedule(tier: .easy)
        legacy.protection = nil
        let bytes = try JSONEncoder().encode([legacy])
        defaults.set(bytes, forKey: FlintRuleStoreKey.schedules.rawValue)
        let controller = FlintSchedulesController(environment: env)
        defaults.failReads = true
        XCTAssertNil(controller.rulesIfAvailable())
        XCTAssertNil(FlintSleepRulesController(environment: env).editorSnapshot())
        XCTAssertEqual(defaults.data(forKey: FlintRuleStoreKey.schedules.rawValue), bytes)
        XCTAssertNotNil(env.loadHealth().scheduleListFailure(readFailed: false))
        XCTAssertTrue(h.center.stops.isEmpty)
        defaults.failReads = false
        controller.reload()
        XCTAssertEqual(controller.rulesIfAvailable()?.map(\.id), [legacy.id])
        XCTAssertEqual(h.backup(FlintRuleStoreKey.schedules.original), bytes)
        XCTAssertNil(env.loadHealth().scheduleListFailure(readFailed: false))
    }

    func testSleepRenameFailurePreservesBothValuesAndSameDraftCanReopen() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let defaults = try XCTUnwrap(TransientDefaults(suiteName: h.suite))
        var env = h.environment; env.defaults = defaults
        let controller = FlintSleepRulesController(environment: env)
        var draft = FlintSleepConfig(enabled: true, sleepAssist: .windDown)
        defaults.rejectSleepWrite = true
        XCTAssertEqual(controller.save(draft), .unavailable)
        XCTAssertNil(defaults.object(forKey: FlintSleepRulesController.key))
        XCTAssertNil(defaults.object(forKey: "flint.sleepConfig.initialized"))
        XCTAssertEqual(try XCTUnwrap(controller.editorSnapshot()).rules.count, 0)
        XCTAssertEqual(controller.save(draft), .applied)
        let saved = try XCTUnwrap(controller.editorSnapshot())
        let night = try XCTUnwrap(saved.rules.first)
        XCTAssertEqual(night.schedule, draft.schedule)
        draft = saved.config
        draft.schedule.startHour = 23
        defaults.failReads = true
        XCTAssertEqual(controller.save(draft), .unavailable)
        XCTAssertNil(controller.editorSnapshot())
        defaults.failReads = false
        XCTAssertEqual(try XCTUnwrap(controller.editorSnapshot()).config, saved.config)
        XCTAssertNotNil(h.center.held[.init(night.activityName)])
        var result = controller.save(draft)
        if case let .confirmationRequired(ticket, _) = result {
            result = controller.save(draft, confirmation: ticket, origin: .interactive)
        }
        XCTAssertEqual(result, .applied)
        let reopened = try XCTUnwrap(FlintSleepRulesController(environment: h.environment).editorSnapshot())
        XCTAssertEqual(reopened.config.schedule.startHour, 23)
        XCTAssertEqual(reopened.config.revision, 2)
        XCTAssertEqual(reopened.rules.first?.schedule, draft.schedule)
    }

    func testFailedSleepDisableRetainsExistingRegistrationAndDraftRevision() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.advance(6 * 3600) // test storage failure outside the active occurrence
        let defaults = try XCTUnwrap(TransientDefaults(suiteName: h.suite))
        var env = h.environment; env.defaults = defaults
        var night = h.schedule(tier: .easy); night.id = FlintSleepRulesController.nightID
        let old = h.install(night)
        let prior = FlintSleepConfig(enabled: true, schedule: night.schedule, sleepAssist: .windDown,
                                     nightBreakLevel: .easy)
        XCTAssertTrue(FlintSleepRulesController.persist(try JSONEncoder().encode(prior), in: defaults))
        let controller = FlintSleepRulesController(environment: env)
        let stored = try XCTUnwrap(controller.editorSnapshot()).config
        var draft = stored; draft.enabled = false
        defaults.rejectSleepWrite = true
        guard case let .confirmationRequired(ticket, _) = controller.save(draft) else { return XCTFail() }
        XCTAssertEqual(controller.save(draft, confirmation: ticket, origin: .interactive), .unavailable)
        XCTAssertFalse(defaults.rejectSleepWrite)
        XCTAssertEqual(FlintSleepPair.object("flint.sleepConfig.initialized", in: defaults) as? Int, 1)
        XCTAssertEqual(try XCTUnwrap(controller.editorSnapshot()).config, prior)
        XCTAssertEqual(try XCTUnwrap(controller.editorSnapshot()).rules.first?.activityName, old.activityName)
        XCTAssertNotNil(h.center.held[.init(old.activityName)])
        XCTAssertTrue(h.center.stops.isEmpty)
        XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertFalse(draft.enabled)
        XCTAssertEqual(draft.revision, prior.revision)
    }

    @MainActor
    func testRetryKeepsSleepDraftAndRequiresFreshConfirmation() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let defaults = try XCTUnwrap(TransientDefaults(suiteName: h.suite))
        var env = h.environment; env.defaults = defaults
        let controller = FlintSleepRulesController(environment: env)
        let draft = FlintSleepConfig(enabled: true, schedule: .init(startHour: 21, endHour: 6),
                                     sleepAssist: .windDown, nightBreakLevel: .hardcore)
        let flow = RuleMutationFlow()
        var saves = 0
        defaults.failReads = true
        flow.run(scope: "Sleep", canRetrySave: true,
                 operation: { controller.save(draft, confirmation: $0, origin: .interactive) },
                 onSaved: { saves += 1 })
        XCTAssertEqual(flow.result, .unavailable)
        XCTAssertTrue(flow.canRetrySave)
        XCTAssertEqual(saves, 0)
        defaults.failReads = false
        flow.checkAgain()
        guard case let .confirmationRequired(ticket, _) = flow.result else { return XCTFail() }
        XCTAssertNil(defaults.object(forKey: FlintSleepRulesController.key))
        flow.confirm(ticket)
        XCTAssertEqual(saves, 1)
        let reopened = try XCTUnwrap(controller.editorSnapshot())
        XCTAssertEqual(reopened.config.schedule, draft.schedule)
        XCTAssertEqual(reopened.rules.first?.breakLevel, .hardcore)
    }

    func testUnknownSleepVersionNeverBecomesANewDraft() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let data = try JSONEncoder().encode(FlintSleepConfig(contractVersion: 13))
        h.defaults.set(data, forKey: FlintSleepRulesController.key)
        let controller = FlintSleepRulesController(environment: h.environment)
        XCTAssertNil(controller.editorSnapshot())
        XCTAssertEqual(controller.save(.default), .unavailable)
        XCTAssertEqual(h.defaults.data(forKey: FlintSleepRulesController.key), data)
        XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertTrue(h.center.stops.isEmpty)
    }

    func testUnchangedLegacySleepOffAddsOnlyPublicationMetadata() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let legacy = FlintSleepConfig(allowGroupID: "saved", revision: nil, contractVersion: nil)
        let original = try JSONEncoder().encode(legacy)
        h.defaults.set(original, forKey: FlintSleepRulesController.key)
        let editor = FlintSleepRulesController(environment: h.environment)
        var snapshot = try XCTUnwrap(editor.editorSnapshot())
        XCTAssertEqual(snapshot.config, legacy)
        for revision in 1...2 {
            XCTAssertEqual(editor.save(snapshot.config), .applied)
            snapshot = try XCTUnwrap(FlintSleepRulesController(environment: h.environment).editorSnapshot())
            var expected = legacy
            expected.contractVersion = 12
            expected.revision = revision
            XCTAssertEqual(snapshot.config, expected)
            XCTAssertTrue(snapshot.rules.isEmpty)
            let data = try XCTUnwrap(FlintSleepPair.configData(in: h.defaults))
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(fields["nightBreakLevel"])
            XCTAssertNil(fields["morningBreakLevel"])
        }
        XCTAssertEqual(h.backup(FlintSleepRulesController.key + ".original.adr012"), original)
    }

    func testInactiveSleepWindowsPreserveMissingAndExplicitChoices() throws {
        for enabled in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            let editor = FlintSleepRulesController(environment: h.environment)
            var draft = FlintSleepConfig(enabled: enabled,
                schedule: .init(daysOfWeek: [1, 4, 7], startHour: 21, startMinute: 30, endHour: 6, endMinute: 15),
                sleepAssist: enabled ? .off : .fullAssist, morningAssist: enabled ? .slowUplift : .fullAssist,
                allowGroupID: "saved", morningAssistMinutes: 105)
            XCTAssertEqual(editor.save(draft), .applied)
            let first = try XCTUnwrap(editor.editorSnapshot())
            XCTAssertEqual(first.config, draft)
            XCTAssertTrue(first.rules.isEmpty)
            draft = first.config
            draft.nightBreakLevel = .easy
            draft.morningBreakLevel = .hardcore
            XCTAssertEqual(editor.save(draft), .applied)
            draft.revision = 2
            XCTAssertEqual(editor.editorSnapshot()?.config, draft)
        }
    }

    func testNewWindDownEasyAndFullAssistHarderDefaultsPC82() throws {
        for (assist, expected) in [(FlintSleepAssistLevel.windDown, BreakLevel.easy), (.fullAssist, .harder)] {
            let h = try RuleHarness(); defer { h.clean() }
            let config = FlintSleepConfig(enabled: true, schedule: .init(startHour: 22, endHour: 7), sleepAssist: assist)
            XCTAssertEqual(FlintSleepRulesController(environment: h.environment).save(config), .applied)
            XCTAssertEqual(h.load(FlintScheduleRule.self).first?.breakLevel, expected)
            let saved = try XCTUnwrap(FlintSleepConfig.load(from: h.defaults))
            XCTAssertEqual(saved.nightBreakLevel, expected)
            XCTAssertNil(saved.morningBreakLevel)
        }
    }

    func testSleepSaveIsAtomicBatchAndCannotBypassActiveHardcorePC11PC14() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var night = h.schedule(tier: .hardcore); night.id = FlintSleepRulesController.nightID
        let active = h.install(night)
        let config = FlintSleepConfig(enabled: true, schedule: night.schedule, sleepAssist: .fullAssist,
            nightBreakLevel: .hardcore)
        XCTAssertTrue(FlintSleepRulesController.persist(try JSONEncoder().encode(config), in: h.defaults))
        let controller = FlintSleepRulesController(environment: h.environment)
        let stored = try XCTUnwrap(controller.editorSnapshot()).config
        var draft = stored; draft.enabled = false
        guard case let .deletionBlocked(_, end, _) = controller.save(draft) else { return XCTFail() }
        XCTAssertEqual(FlintSleepConfig.load(from: h.defaults), config)
        XCTAssertNil(controller.editorSnapshot()?.rules.first?.protection?.queuedChange)
        h.advance(to: try XCTUnwrap(end))
        _ = FlintRuleMonitor(environment: h.environment).handle(.end, activity: active.activityName)
        XCTAssertEqual(h.load(FlintScheduleRule.self).first?.activityName, active.activityName)
        XCTAssertEqual(controller.editorSnapshot()?.config.enabled, true)
    }

    func testSleepTierIncreaseNeedsConfirmationAndStaleConfigIsRefused() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var config = FlintSleepConfig(enabled: true, schedule: .init(startHour: 22, endHour: 7), sleepAssist: .windDown,
            nightBreakLevel: .hardcore)
        let controller = FlintSleepRulesController(environment: h.environment)
        guard case let .confirmationRequired(ticket, raisesTier: true) = controller.save(config) else { return XCTFail() }
        var changed = config
        changed.morningBreakLevel = .harder
        XCTAssertEqual(controller.save(changed, confirmation: ticket, origin: .interactive), .staleRevision)
        XCTAssertEqual(controller.save(config, confirmation: ticket, origin: .interactive), .applied)
        config.nightBreakLevel = .easy
        config.revision = 99
        XCTAssertEqual(controller.save(config), .staleRevision)
    }

    func testMalformedSleepConfigIsUnavailableAndCannotDeleteRunningWindows() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var night = h.schedule(tier: .hardcore); night.id = FlintSleepRulesController.nightID
        _ = h.install(night)
        XCTAssertTrue(FlintSleepRulesController.persist(Data("{partial".utf8), in: h.defaults))
        XCTAssertEqual(FlintSleepRulesController(environment: h.environment).save(.default), .unavailable)
        XCTAssertTrue(h.cleared.isEmpty); XCTAssertTrue(h.center.stops.isEmpty)
    }

    /// R-27: a tier raised in Rules is the tier in force. A Sleep draft adopts it, so the next
    /// Sleep save (here a bedtime change) keeps it instead of reverting to the stored tier.
    func testTierChangedInRulesSurvivesTheNextSleepSaveR27() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let controller = FlintSleepRulesController(environment: h.environment)
        let config = FlintSleepConfig(enabled: true, schedule: .init(startHour: 22, endHour: 7), sleepAssist: .windDown)
        XCTAssertEqual(controller.save(config), .applied)
        var night = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == FlintSleepRulesController.nightID })
        XCTAssertEqual(night.breakLevel, .easy)

        // Raise it in Rules; the saved Sleep config still says Easy.
        night.breakLevel = .harder
        let arbiter = FlintRuleArbiter(environment: h.environment)
        var result = arbiter.upsert(night)
        if case let .confirmationRequired(ticket, _) = result { result = arbiter.upsert(night, confirmation: ticket) }
        XCTAssertEqual(result, .applied)
        let stored = try XCTUnwrap(FlintSleepConfig.load(from: h.defaults))
        XCTAssertEqual(stored.nightBreakLevel, .easy)

        var draft = FlintSleepRulesController.adoptingTiersInForce(stored, rules: h.load(FlintScheduleRule.self)).config
        XCTAssertEqual(draft.nightBreakLevel, .harder, "the draft shows the tier in force")
        draft.schedule = .init(startHour: 23, endHour: 7)
        var saved = controller.save(draft)
        if case let .confirmationRequired(ticket, _) = saved { saved = controller.save(draft, confirmation: ticket, origin: .interactive) }
        XCTAssertEqual(saved, .applied)
        XCTAssertEqual(h.load(FlintScheduleRule.self).first { $0.id == FlintSleepRulesController.nightID }?.breakLevel, .harder,
                       "a Sleep save never reverts a tier changed in Rules")
    }

    /// A window with a queued change keeps the draft's tier: that is the queued intent.
    func testQueuedSleepChangeKeepsTheDraftTierR27() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var night = h.schedule(tier: .hardcore); night.id = FlintSleepRulesController.nightID
        _ = h.install(night)
        let config = FlintSleepConfig(enabled: true, schedule: night.schedule, sleepAssist: .fullAssist,
            nightBreakLevel: .hardcore)
        XCTAssertTrue(FlintSleepRulesController.persist(try JSONEncoder().encode(config), in: h.defaults))
        let controller = FlintSleepRulesController(environment: h.environment)
        var draft = try XCTUnwrap(controller.editorSnapshot()).config; draft.nightBreakLevel = .easy
        guard case let .deferRequired(ticket, end) = controller.save(draft) else { return XCTFail() }
        XCTAssertEqual(controller.save(draft, confirmation: ticket, origin: .interactive), .queued(until: end))
        let rules = h.load(FlintScheduleRule.self)
        XCTAssertNotNil(rules.first?.protection?.queuedChange)
        let reopened = FlintSleepRulesController.adoptingTiersInForce(
            try XCTUnwrap(FlintSleepConfig.load(from: h.defaults)), rules: rules).config
        XCTAssertEqual(reopened.nightBreakLevel, .easy, "the queued weakening is not undone by reopening Sleep")
    }

    /// The draft decision Sleep makes on open, refresh and save: adopt on open, keep a tier the
    /// user picked across later refreshes (even after another Rules change), adopt again after a
    /// save, and never adopt from a disabled window.
    func testDraftAdoptionKeepsInVisitPicksAndSkipsDisabledWindowsR27() {
        func rule(_ id: String, _ tier: BreakLevel, enabled: Bool = true) -> FlintScheduleRule {
            var r = FlintScheduleRule(id: id, name: id, schedule: .init(startHour: 22, endHour: 7), breakLevel: tier,
                allowListMode: true, protection: .init(timeZoneID: "UTC"))
            r.enabled = enabled
            return r
        }
        let stored = FlintSleepConfig(enabled: true, schedule: .init(startHour: 22, endHour: 7), sleepAssist: .windDown,
            morningAssist: .fullAssist, nightBreakLevel: .easy, morningBreakLevel: .harder)
        let night = FlintSleepRulesController.nightID, morning = FlintSleepRulesController.morningID

        var open = FlintSleepRulesController.adoptingTiersInForce(stored, rules: [rule(night, .harder), rule(morning, .hardcore)])
        XCTAssertEqual(open.config.nightBreakLevel, .harder, "opening Sleep shows the tier in force")
        XCTAssertEqual(open.config.morningBreakLevel, .hardcore)

        open.config.nightBreakLevel = .easy // picked during this visit
        let refreshed = FlintSleepRulesController.adoptingTiersInForce(open.config,
            rules: [rule(night, .hardcore), rule(morning, .easy)], keepingPicksSince: open.adopted)
        XCTAssertEqual(refreshed.config.nightBreakLevel, .easy, "a pick survives a refresh after another Rules change")
        XCTAssertEqual(refreshed.config.morningBreakLevel, .easy, "an untouched window follows the tier in force")
        let again = FlintSleepRulesController.adoptingTiersInForce(refreshed.config,
            rules: [rule(night, .harder), rule(morning, .easy)], keepingPicksSince: refreshed.adopted)
        XCTAssertEqual(again.config.nightBreakLevel, .easy, "the pick is still kept on the next refresh")

        let afterSave = FlintSleepRulesController.adoptingTiersInForce(stored, rules: [rule(night, .harder)])
        XCTAssertEqual(afterSave.config.nightBreakLevel, .harder, "a save re-adopts unconditionally")

        let disabled = FlintSleepRulesController.adoptingTiersInForce(stored, rules: [rule(night, .hardcore, enabled: false)])
        XCTAssertEqual(disabled.config.nightBreakLevel, .easy, "a disabled window has no tier in force")
    }
}
