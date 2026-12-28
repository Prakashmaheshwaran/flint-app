import XCTest
import FamilyControls
import DeviceActivity
@testable import FlintCore

final class FlintRemovalGuardIntegrationTests: XCTestCase {
    @MainActor
    func testKeepIsObservationOnlyButFailedGuardApplicationReportsFailure() {
        let keep = FlintProtectionReconciler.removalGuardReport(.init())
        XCTAssertEqual(keep.attempted, 0)
        XCTAssertTrue(keep.failures.isEmpty)
        for decision in [FlintRemovalGuard.Decision.deny, .release] {
            let failed = FlintProtectionReconciler.removalGuardReport(.init(decision: decision))
            XCTAssertEqual(failed.attempted, 1)
            XCTAssertEqual(failed.failures.count, 1)
            let unfinalized = FlintProtectionReconciler.removalGuardReport(.init(decision: decision, applied: true, migrated: true))
            XCTAssertEqual(unfinalized.failures.count, 1)
            let applied = FlintProtectionReconciler.removalGuardReport(.init(decision: decision, applied: true, migrated: true, offFinalized: true))
            XCTAssertTrue(applied.failures.isEmpty)
        }
    }

    func testDerivedSettingsNeverConsumeActivityCapacity() {
        let health = FlintArmingHealth(domains: [
            "schedules": .init(enabled: 16, attempted: 16, armed: 16, failures: []),
            "webRestrictions": .init(enabled: 1, attempted: 1, armed: 1, failures: []),
            "removalGuard": .init(enabled: 1, attempted: 1, armed: 1, failures: [])
        ])
        XCTAssertEqual(health.enabledTotal, 16)
        XCTAssertEqual(health.attemptedTotal, 16)
        XCTAssertEqual(health.armedTotal, 16)
        XCTAssertFalse(health.isNearCap)
    }

    func testPC78SessionAndScheduleEndIndependently() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        let rule = try h.createSchedule()
        let session = try h.start(duration: 300)
        XCTAssertEqual(session.removalGuard, true)
        XCTAssertEqual(rule.protection?.removalGuard, true)
        XCTAssertEqual(h.derive().decision, .deny)
        h.rules.advance(300)
        h.controller().handleMonitorEvent(.intervalDidEnd, activity: session.monitorName)
        XCTAssertNil(h.store.session)
        XCTAssertEqual(h.guardValue, true, "Ending one owner must retain the schedule guard")
        h.rules.advance(to: try XCTUnwrap(rule.protection?.occurrence?.end))
        XCTAssertTrue(FlintRuleMonitor(environment: h.ruleEnvironment).handle(.end, activity: rule.activityName))
        XCTAssertNil(h.guardValue)
        XCTAssertTrue(h.events.allSatisfy { !$0.hasPrefix("write:flint:") })
    }

    func testInactiveTemplateNeverArmsAndCapturesOnlyAtAcceptedStart() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        var future = h.rules.schedule(tier: .hardcore)
        // 15 minutes: iOS's DeviceActivity floor, so the new authoring gate accepts this window.
        future.oneShot = .init(start: h.rules.now.addingTimeInterval(600), end: h.rules.now.addingTimeInterval(1500))
        let rule = try h.save(future)
        try h.optIn()
        XCTAssertNil(rule.protection?.removalGuard)
        XCTAssertEqual(h.derive().decision, .release)
        h.rules.advance(600)
        XCTAssertTrue(FlintRuleMonitor(environment: h.ruleEnvironment).handle(.start, activity: rule.activityName))
        XCTAssertEqual(h.rules.load(FlintScheduleRule.self).first?.protection?.removalGuard, true)
        XCTAssertEqual(h.guardValue, true)
    }

    func testOptInDoesNotBackfillMigratedSessionOrRunningOccurrence() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        let old = h.rules.install(h.rules.schedule(tier: .hardcore))
        let session = FlintActiveSession(id: "legacy", name: "Legacy", startedAt: h.rules.now,
            endsAt: h.rules.now.addingTimeInterval(300), breakLevel: .hardcore, monitorName: "flint.session.legacy")
        h.store.session = session
        try h.rules.ledger.transaction { $0.sessionAuthority?.adopt(session) }.get()
        try h.optIn()
        h.legacyValue = true
        XCTAssertEqual(h.derive().decision, .release)
        XCTAssertNil(h.legacyValue)
        XCTAssertTrue(FlintRuleMonitor(environment: h.ruleEnvironment).handle(.start, activity: old.activityName))
        XCTAssertNil(h.rules.load(FlintScheduleRule.self).first?.protection?.removalGuard)
        XCTAssertNil(h.guardValue)
        XCTAssertNil(h.store.session?.removalGuard)
    }

    func testLegacyQueuedDeleteNeutralizationBeforeExpirySurvivesNextRollover() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var rule = h.install(h.schedule(tier: .hardcore))
        let window = try XCTUnwrap(rule.protection?.occurrence)
        let revision = rule.revision
        let fingerprint = "delete:\(rule.id)"
        rule.protection?.queuedChange = .init(action: .delete, baseRevision: revision,
            window: window, snapshot: nil, fingerprint: fingerprint)
        XCTAssertTrue(FlintDesiredRules.save([rule], key: .schedules, to: h.defaults))
        let arbiter = FlintRuleArbiter(environment: h.environment)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self))
        let migrated = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertNil(migrated.protection?.queuedChange)
        XCTAssertEqual(migrated.revision, revision + 1)
        XCTAssertEqual(migrated.activityName, rule.activityName)
        let monitor = FlintRuleMonitor(environment: h.environment)
        h.advance(to: window.end)
        XCTAssertTrue(monitor.handle(.end, activity: migrated.activityName))
        h.advance(to: window.start.addingTimeInterval(86_400))
        XCTAssertTrue(monitor.handle(.start, activity: migrated.activityName))
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self))
        let next = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertEqual(next.id, rule.id)
        XCTAssertEqual(next.protection?.incarnation, rule.protection?.incarnation)
        XCTAssertTrue(next.enabled)
        XCTAssertNil(next.protection?.queuedChange)
        XCTAssertEqual(next.protection?.occurrence?.start, h.now)
    }

    func testDualRemovalGuardOverlapAndExpiryReleasesOnlyAtLastEligibleOwner() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        var env = h.environment
        let store = FlintRemovalGuardPreference.Store(defaults: h.rules.defaults,
                                                       key: FlintRemovalGuardPreference.allActiveBlocksKey)
        env.allFinitePreference = store
        var owners: [FlintRemovalGuardOwner] = []
        env.inventory = { _ in owners }
        let settings = FlintRemovalGuardSettings(environment: env)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        let consent = try XCTUnwrap(FlintRemovalGuardSettings.captureFinite(defaults: h.rules.defaults))
        let start = h.rules.now
        let mono = h.rules.monotonic
        func owner(_ id: String, _ seconds: Double, hardcore: Bool, capture: UUID?) -> FlintRemovalGuardOwner {
            let end = start.addingTimeInterval(seconds)
            return .init(cause: .init(causeID: id, occurrenceID: id, revision: 1,
                kind: .recurringSchedule, tier: hardcore ? .hardcore : .easy, isActive: true,
                end: end, legacyRights: false), registration: .observed, removalGuard: hardcore,
                logicalEnd: .init(wall: end, monotonic: mono + seconds, bootID: h.rules.boot),
                timeKnown: true, passRecovered: false, allFiniteGuard: capture)
        }
        owners = [owner("both", 60, hardcore: true, capture: consent),
                  owner("finite", 120, hardcore: false, capture: consent),
                  owner("hardcore", 180, hardcore: true, capture: nil)]
        let guardController = FlintRemovalGuardReconciler(environment: env)
        let report = guardController.reconcile()
        XCTAssertEqual(report.allFiniteUntil, start.addingTimeInterval(120))
        XCTAssertEqual(report.hardcoreUntil, start.addingTimeInterval(180))
        XCTAssertEqual(h.guardValue, true)
        h.rules.advance(60)
        XCTAssertEqual(guardController.reconcile().decision, .deny)
        h.rules.advance(60)
        let last = guardController.reconcile()
        XCTAssertNil(last.allFiniteUntil)
        XCTAssertEqual(last.decision, .deny)
        XCTAssertEqual(h.guardValue, true)
        h.rules.advance(60)
        XCTAssertEqual(guardController.reconcile().decision, .release)
        XCTAssertNil(h.guardValue)
    }

    func testAllFinitePendingOffBindsExistingOwnersWithoutRolloverExtension() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        var env = h.environment
        let store = FlintRemovalGuardPreference.Store(defaults: h.rules.defaults,
                                                       key: FlintRemovalGuardPreference.allActiveBlocksKey)
        env.allFinitePreference = store
        var owners: [FlintRemovalGuardOwner] = []
        env.inventory = { _ in owners }
        let settings = FlintRemovalGuardSettings(environment: env)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        func occurrence(_ id: String, duration: Double) -> FlintRemovalGuardOwner {
            let end = h.rules.now.addingTimeInterval(duration)
            return .init(cause: .init(causeID: "daily", occurrenceID: id, revision: 1,
                kind: .timeLimit, tier: .easy, isActive: true, end: end, legacyRights: false),
                registration: .observed, removalGuard: false,
                logicalEnd: .init(wall: end, monotonic: h.rules.monotonic + duration, bootID: h.rules.boot),
                timeKnown: true, passRecovered: false,
                allFiniteGuard: FlintRemovalGuardSettings.captureFinite(defaults: h.rules.defaults, start: h.rules.now))
        }
        let deadline = h.rules.now.addingTimeInterval(120)
        owners = [occurrence("first", duration: 60), occurrence("second", duration: 120)]
        XCTAssertNotNil(owners[0].allFiniteGuard)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: false, disclosureAccepted: false),
                       .deferred(until: deadline))
        h.rules.advance(60)
        owners[0] = occurrence("next", duration: 600)
        XCTAssertNil(owners[0].allFiniteGuard)
        let reconciler = FlintRemovalGuardReconciler(environment: env)
        XCTAssertEqual(reconciler.reconcile().allFiniteUntil, deadline)
        guard case let .value(pending, _) = store.load() else { return XCTFail() }
        XCTAssertEqual(pending.deferredOffUntil, deadline)
        h.rules.advance(60)
        XCTAssertEqual(reconciler.reconcile().decision, .release)
        XCTAssertNil(h.guardValue)
        guard case let .value(off, _) = store.load() else { return XCTFail() }
        XCTAssertFalse(off.enabled)
        XCTAssertNil(off.deferredOffUntil)
    }

    func testFiniteWakesRejectSameNameWrongScheduleWithoutWeakeningHardcore() throws {
        for tier in [BreakLevel.easy, .hardcore] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            try h.optIn()
            let settings = FlintRemovalGuardSettings(environment: h.environment)
            XCTAssertFalse(settings.dualStatus().allFinite.enabled)
            XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: false), .disclosureRequired)
            XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
            let rule = try h.createSchedule(tier: tier)
            XCTAssertNotNil(rule.protection?.allFiniteGuard)
            XCTAssertNotNil(h.derive().allFiniteUntil)
            let key = DeviceActivityName(rule.activityName)
            let real = try XCTUnwrap(h.rules.center.held[key])
            var end = real.schedule.intervalEnd
            end.year = 2031
            h.rules.center.held[key] = .init(name: rule.activityName, schedule: .init(
                intervalStart: real.schedule.intervalStart, intervalEnd: end, repeats: true))
            let report = h.derive()
            XCTAssertNil(report.allFiniteUntil)
            XCTAssertEqual(report.decision, tier == .hardcore ? .deny : .release)
            h.rules.center.held[key] = real
            XCTAssertNotNil(h.derive().allFiniteUntil)
        }
    }

    func testFiniteLimitNeedsThresholdAndCannotRetrofitExistingOwner() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        let original = try h.createSchedule(tier: .easy)
        let settings = FlintRemovalGuardSettings(environment: h.environment)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        XCTAssertNil(try h.save(original).protection?.allFiniteGuard)
        XCTAssertEqual(h.derive().decision, .release)
        let limit = FlintLimitRule(id: "limit", name: "Daily", thresholdMinutes: 20,
            breakLevel: .easy, protection: .init(timeZoneID: "UTC"))
        XCTAssertEqual(FlintRuleArbiter(environment: h.ruleEnvironment).upsert(limit), .applied)
        let saved = try XCTUnwrap(h.rules.load(FlintLimitRule.self).first)
        let key = DeviceActivityName(saved.activityName)
        let real = try XCTUnwrap(h.rules.center.held[key])
        XCTAssertEqual(h.derive().decision, .deny)
        h.rules.center.held[key] = .init(name: saved.activityName, schedule: real.schedule)
        XCTAssertEqual(h.derive().decision, .release)
    }

    func testPassFinalizesOnlyPendingScopeAndReconsentDoesNotResurrectCaptures() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        let settings = FlintRemovalGuardSettings(environment: h.environment)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        _ = try h.createSchedule()
        let report = h.derive()
        XCTAssertNotNil(report.hardcoreUntil)
        XCTAssertNotNil(report.allFiniteUntil)
        guard case .deferred = settings.request(scope: .allFiniteActiveBlocks, enabled: false,
            disclosureAccepted: false) else { return XCTFail() }
        let pass = h.passController()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "finite-pass").get()
        XCTAssertNil(h.guardValue)
        XCTAssertFalse(settings.dualStatus().allFinite.enabled)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        _ = try pass.resumeNow().get()
        let resumed = h.derive()
        XCTAssertNotNil(resumed.hardcoreUntil)
        XCTAssertNil(resumed.allFiniteUntil)
    }

    func testFailedPendingOffWriteDuringPassReleaseBlocksRearmUntilPersistedOnResume() throws {
        for scope in [FlintRemovalGuardScope.allFiniteActiveBlocks, .hardcoreOnly] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            let settings = FlintRemovalGuardSettings(environment: h.environment)
            XCTAssertEqual(settings.request(scope: scope, enabled: true, disclosureAccepted: true), .saved)
            _ = try h.createSchedule(tier: .hardcore)
            XCTAssertEqual(h.guardValue, true)
            guard case .deferred = settings.request(scope: scope, enabled: false, disclosureAccepted: false) else {
                return XCTFail("Expected deferred off for \(scope)")
            }

            let pass = h.passController()
            let preview = try pass.preview().get()

            // Inject preference persistence failure during Emergency Pass release.
            h.failPreferenceSave = true
            XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "failed-off-\(scope)").get()) {
                XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
            }
            XCTAssertNil(h.guardValue, "Guard itself still clears during recovery")
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, true)
            XCTAssertEqual(settings.request(scope: scope, enabled: true, disclosureAccepted: true), .unavailable,
                           "Cannot silently reuse old consent while pass release still owes pending-off persistence")

            // Resume while preference write is STILL failing: must NOT rearm the still-active rule.
            XCTAssertThrowsError(try pass.resumeNow().get()) {
                XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
            }
            XCTAssertNil(h.guardValue, "Still-active rule with matching consent must NOT rearm while off persistence fails")
            let retryWhileBroken = h.derive()
            XCTAssertEqual(retryWhileBroken.decision, .keep)
            XCTAssertFalse(retryWhileBroken.offFinalized)
            XCTAssertNil(h.guardValue)

            // Once storage recovers, retry persists off BEFORE reading owners so the still-active rule never rearms.
            h.failPreferenceSave = false
            _ = try pass.reconcile().get()
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, false)
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.resumePending, false)
            XCTAssertNil(h.guardValue)
            let store = scope == .hardcoreOnly ? h.preference : h.allFinitePreference
            guard case let .value(saved, _) = store.load() else { return XCTFail() }
            XCTAssertFalse(saved.enabled)
            XCTAssertNil(saved.deferredOffUntil)

            // Re-enabling after verified off persistence still cannot resurrect the old active rule's capture.
            XCTAssertEqual(settings.request(scope: scope, enabled: true, disclosureAccepted: true), .saved)
            let afterReenable = h.derive()
            XCTAssertEqual(afterReenable.decision, .release)
            XCTAssertNil(h.guardValue)
        }
    }

    func testFailedFiniteOffWriteRecoversOnResumeWithoutDroppingNonPendingHardcoreScope() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        let settings = FlintRemovalGuardSettings(environment: h.environment)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        _ = try h.createSchedule(tier: .hardcore)
        guard case .deferred = settings.request(scope: .allFiniteActiveBlocks, enabled: false, disclosureAccepted: false) else {
            return XCTFail()
        }
        let pass = h.passController()
        let preview = try pass.preview().get()
        h.failPreferenceSave = true
        XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "dual-retry").get())
        XCTAssertNil(h.guardValue)

        // Storage recovers before direct resumeNow(): finite off persists first, Hardcore resumes normally.
        h.failPreferenceSave = false
        _ = try pass.resumeNow().get()
        let resumed = h.derive()
        XCTAssertNotNil(resumed.hardcoreUntil)
        XCTAssertNil(resumed.allFiniteUntil)
        XCTAssertEqual(h.guardValue, true)
        XCTAssertFalse(settings.dualStatus().allFinite.enabled)
    }

    func testFailedOffWriteFollowedByPairContentionOnResumeDoesNotClearPendingOrRearmOnRetry() throws {
        for scope in [FlintRemovalGuardScope.allFiniteActiveBlocks, .hardcoreOnly] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            let settings = FlintRemovalGuardSettings(environment: h.environment)
            XCTAssertEqual(settings.request(scope: scope, enabled: true, disclosureAccepted: true), .saved)
            _ = try h.createSchedule(tier: .hardcore)
            XCTAssertEqual(h.guardValue, true)
            guard case .deferred = settings.request(scope: scope, enabled: false, disclosureAccepted: false) else {
                return XCTFail("Expected deferred off for \(scope)")
            }

            let pass = h.passController()
            let preview = try pass.preview().get()
            h.failPreferenceSave = true
            XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "pair-contention-\(scope)").get()) {
                XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
            }
            XCTAssertNil(h.guardValue)
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, true)

            // Storage writes can succeed now, but hold the live sleep-pair lock during resume.
            h.failPreferenceSave = false
            var fd = open(h.rules.directory.appendingPathComponent("flint-sleep-pair.lock").path, O_RDWR)
            XCTAssertGreaterThanOrEqual(fd, 0)
            defer { if fd >= 0 { close(fd) } }
            XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
            XCTAssertFalse(FlintSleepPair.ready(h.rules.defaults))

            XCTAssertThrowsError(try pass.resumeNow().get()) {
                XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
            }
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, true,
                           "Pair contention must not allow resume to clear releasePending")
            let contended = h.derive()
            XCTAssertEqual(contended.decision, .keep)
            XCTAssertFalse(contended.offFinalized)
            XCTAssertNil(h.guardValue)

            // Release pair contention, then retry reconcile and confirm no rearm of the still-active rule.
            close(fd)
            fd = -1
            XCTAssertTrue(FlintSleepPair.ready(h.rules.defaults))
            _ = try pass.reconcile().get()
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, false)
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.resumePending, false)
            XCTAssertNil(h.guardValue)
            let store = scope == .hardcoreOnly ? h.preference : h.allFinitePreference
            guard case let .value(saved, _) = store.load() else { return XCTFail() }
            XCTAssertFalse(saved.enabled)
            XCTAssertNil(saved.deferredOffUntil)

            let afterRetry = h.derive()
            XCTAssertEqual(afterRetry.decision, .release)
            XCTAssertTrue(afterRetry.offFinalized)
            XCTAssertNil(h.guardValue, "Still-active rule must never rearm after pair-contended resume retries")
        }
    }

    func testFailedOffWriteFollowedByUnavailableRecoveryGateOnResumeDoesNotClearPendingOrRearmOnRetry() throws {
        for scope in [FlintRemovalGuardScope.allFiniteActiveBlocks, .hardcoreOnly] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            let settings = FlintRemovalGuardSettings(environment: h.environment)
            XCTAssertEqual(settings.request(scope: scope, enabled: true, disclosureAccepted: true), .saved)
            _ = try h.createSchedule(tier: .hardcore)
            XCTAssertEqual(h.guardValue, true)
            guard case .deferred = settings.request(scope: scope, enabled: false, disclosureAccepted: false) else {
                return XCTFail("Expected deferred off for \(scope)")
            }

            let pass = h.passController()
            let preview = try pass.preview().get()
            h.failPreferenceSave = true
            XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "unavailable-gate-\(scope)").get()) {
                XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
            }
            XCTAssertNil(h.guardValue)
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, true)

            // Preference writes can succeed now, but recovery gate reads as unavailable during resume.
            h.failPreferenceSave = false
            h.forceUnavailableRecoveryGate = true
            XCTAssertThrowsError(try pass.resumeNow().get()) {
                XCTAssertEqual($0 as? FlintEmergencyPassError, .applying)
            }
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, true,
                           "Unavailable recovery gate must not allow resume to clear releasePending")
            let unavailable = h.derive()
            XCTAssertEqual(unavailable.decision, .keep)
            XCTAssertFalse(unavailable.offFinalized)
            XCTAssertNil(h.guardValue)

            // Recovery gate becomes readable again: retry finalizes off before reading owners and never rearms.
            h.forceUnavailableRecoveryGate = false
            _ = try pass.reconcile().get()
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, false)
            XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.resumePending, false)
            XCTAssertNil(h.guardValue)
            let store = scope == .hardcoreOnly ? h.preference : h.allFinitePreference
            guard case let .value(saved, _) = store.load() else { return XCTFail() }
            XCTAssertFalse(saved.enabled)
            XCTAssertNil(saved.deferredOffUntil)

            let afterRetry = h.derive()
            XCTAssertEqual(afterRetry.decision, .release)
            XCTAssertTrue(afterRetry.offFinalized)
            XCTAssertNil(h.guardValue, "Still-active rule must never rearm after unavailable-gate resume retries")
        }
    }

    func testExpiredInterruptedStartTombstoneReleasesGuardInsteadOfStrandingDenial() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        h.guardValue = true
        XCTAssertThrowsError(try h.start(duration: 300, afterCommit: { throw RemovalGuardHarness.Failure.injected }))

        // Non-idle installing generation must keep (never write).
        let whileInstalling = h.derive()
        XCTAssertEqual(whileInstalling.decision, .keep)
        XCTAssertEqual(h.guardValue, true)

        // Advance past expiry and reconcile so finishInstallation writes a proven-idle tombstone on the installing generation.
        h.rules.advance(360)
        _ = h.controller().reconcile()
        let authority = try XCTUnwrap(h.rules.ledger.peek().get().sessionAuthority)
        XCTAssertEqual(authority.latest?.phase, .installing)
        XCTAssertTrue(authority.provesIdle)
        XCTAssertTrue(authority.isValid)

        // Proven-idle installing tombstone must release device-wide denial rather than stranding it.
        let afterTombstone = h.derive()
        XCTAssertEqual(afterTombstone.decision, .release)
        XCTAssertTrue(afterTombstone.applied)
        XCTAssertNil(h.guardValue)

        // Corrupt tombstone (fails authority.isValid) must still return nil / keep.
        var corruptState = try h.rules.ledger.peek().get()
        corruptState.sessionAuthority?.tombstone?.generationRevision = 999
        XCTAssertNil(FlintRemovalGuardInventory.project(
            session: nil, recordPresent: false, state: corruptState,
            schedules: [], limits: [], openLimits: [], activities: [], clock: h.rules.clock
        ))
    }

    func testPendingOffPersistsDoesNotChangeCaptureAndCannotBeExtendedByNewOwners() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        let session = try h.start(duration: 600)
        let settings = FlintRemovalGuardSettings(environment: h.environment)
        guard case .deferred = settings.request(enabled: false) else { return XCTFail("Must defer") }
        let loaded = try XCTUnwrap(h.rules.defaults.data(forKey: FlintRemovalGuardPreference.key))
        let pending = try FlintRemovalGuardPreference.decode(loaded)
        XCTAssertTrue(pending.enabled)
        XCTAssertNotNil(pending.deferredOffUntil)
        XCTAssertFalse(FlintRemovalGuardSettings.capture(defaults: h.rules.defaults))
        XCTAssertEqual(h.store.session?.removalGuard, true)
        XCTAssertEqual(h.derive().decision, .deny)
        let nextRule = try h.createSchedule()
        XCTAssertEqual(nextRule.protection?.removalGuard, false)
        h.rules.advance(600)
        h.controller().handleMonitorEvent(.intervalDidEnd, activity: session.monitorName)
        guard case let .value(saved, _) = h.preference.load() else { return XCTFail() }
        XCTAssertFalse(saved.enabled)
        XCTAssertNil(saved.deferredOffUntil)
        XCTAssertNil(h.guardValue)
    }

    func testDeferredOffRefusesReplacementWithoutExtendingAndReenableAllowsIt() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        let old = try h.start(duration: 300)
        guard case .deferred = FlintRemovalGuardSettings(environment: h.environment).request(enabled: false) else { return XCTFail() }
        for origin in [FlintSessionOrigin.appUI, .shortcut, .focusFilter, .automation] {
            XCTAssertThrowsError(try h.controller().startBlockNow(selection: .init(), duration: 600,
                breakLevel: .hardcore, origin: origin, confirmed: true)) {
                XCTAssertEqual($0 as? FlintSessionError, .replacementDenied(until: old.endsAt, guardOffPending: true))
                XCTAssertTrue($0.localizedDescription.contains("turn Restrict app deletion"))
            }
        }
        XCTAssertEqual(h.store.session?.id, old.id)
        XCTAssertEqual(h.guardValue, true)
        XCTAssertEqual(FlintRemovalGuardSettings(environment: h.environment).request(enabled: true, disclosureAccepted: true), .saved)
        let replacement = try h.start(duration: 600)
        XCTAssertEqual(replacement.removalGuard, true)
        XCTAssertEqual(h.guardValue, true)
    }

    func testSessionAfterDeferredOffDeadlineCapturesOff() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); _ = try h.start(duration: 300)
        guard case .deferred = FlintRemovalGuardSettings(environment: h.environment).request(enabled: false) else { return XCTFail() }
        h.rules.advance(300)
        _ = h.controller().reconcile()
        let next = try h.start(duration: 600)
        XCTAssertEqual(next.removalGuard, false)
        XCTAssertNil(h.guardValue)
    }

    func testPassEndsDeferredSessionAndAllowsNewOffCaptureAfterResume() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); _ = try h.start(duration: 600)
        guard case .deferred = FlintRemovalGuardSettings(environment: h.environment).request(enabled: false) else { return XCTFail() }
        XCTAssertEqual(h.guardValue, true)
        let pass = h.passController()
        _ = try pass.use(previewRevision: pass.preview().get().revision, operationID: "session-pass").get()
        XCTAssertNil(h.store.session); XCTAssertNil(h.guardValue)
        _ = try pass.resumeNow().get()
        XCTAssertEqual(try h.start(duration: 600).removalGuard, false)
        XCTAssertNil(h.guardValue)
    }

    func testFailedPassGuardApplyRetainsLegacyThenReplaysCommittedRecovery() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); _ = try h.createSchedule()
        let pass = h.passController()
        let preview = try pass.preview().get()
        h.migrated = false; h.legacyValue = true; h.events = []; h.failure = "write"
        XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "failed-apply").get())
        XCTAssertEqual(h.legacyValue, true); XCTAssertFalse(h.migrated)
        XCTAssertFalse(h.events.contains("legacy")); XCTAssertFalse(h.events.contains("marker"))
        h.failure = "none"; h.events = []
        _ = try pass.reconcile().get()
        XCTAssertEqual(h.events.prefix(3), ["write:flint.guard:nil", "legacy", "marker"])
        XCTAssertNil(h.legacyValue); XCTAssertNil(h.guardValue)
        XCTAssertEqual(try h.rules.ledger.read().get().pass.lastOperationID, "failed-apply")
    }

    func testFailedOrPartialDomainAndActivityReadsKeepWithoutMigration() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); _ = try h.createSchedule()
        let state = try h.rules.ledger.read().get()
        let schedules = h.rules.load(FlintScheduleRule.self)
        let activities = Set(h.rules.center.activities.map(\.rawValue))
        for domain in 0..<6 {
            var env = h.environment
            env.inventory = { clock in
                FlintRemovalGuardInventory.project(session: nil, recordPresent: domain == 0,
                    state: domain == 1 ? nil : state, schedules: domain == 2 ? nil : schedules,
                    limits: domain == 3 ? nil : [], openLimits: domain == 4 ? nil : [],
                    activities: domain == 5 ? nil : activities, clock: clock)
            }
            h.events = []; h.migrated = false; h.legacyValue = true
            XCTAssertEqual(FlintRemovalGuardReconciler(environment: env).reconcile().decision, .keep)
            XCTAssertTrue(h.events.isEmpty)
            XCTAssertEqual(h.legacyValue, true); XCTAssertFalse(h.migrated)
        }
        h.rules.defaults.set(Data("corrupt".utf8), forKey: FlintRuleStoreKey.limits.rawValue)
        h.events = []
        XCTAssertEqual(h.derive().decision, .keep)
        XCTAssertTrue(h.events.isEmpty, "Live collector propagates a failed sibling domain")
    }

    func testCommittedPassReleasesAndMigratesDespiteUnreadableRuleDomain() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); _ = try h.createSchedule()
        XCTAssertEqual(h.guardValue, true)
        let pass = h.passController(beforeRelease: {
            h.rules.defaults.set(Data("corrupt".utf8), forKey: FlintRuleStoreKey.limits.rawValue)
        })
        let preview = try pass.preview().get()
        h.migrated = false; h.legacyValue = true; h.events = []
        _ = try pass.use(previewRevision: preview.revision, operationID: "unreadable-after-commit").get()
        XCTAssertNil(h.guardValue); XCTAssertNil(h.legacyValue)
        XCTAssertEqual(h.events.prefix(3), ["write:flint.guard:nil", "legacy", "marker"])
        XCTAssertEqual(try h.rules.ledger.peek().get().emergencyRecovery?.releasePending, false)
        XCTAssertNil(FlintRemovalGuardInventory.load(environment: h.rules.environment, store: h.store, clock: h.rules.clock))
        XCTAssertEqual(h.derive().decision, .release, "Recovery stays released even while inventory remains unreadable")
    }

    func testUnknownPassStateKeepsEvenWithPositivelyEmptyOwnerInventory() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        h.guardValue = true; h.legacyValue = true
        var environment = h.environment
        environment.recoveryGate = { _ in .unavailable }
        environment.inventory = { _ in XCTFail("Unknown recovery cannot authorize an inventory decision"); return [] }
        let unknownReport = FlintRemovalGuardReconciler(environment: environment).reconcile()
        XCTAssertEqual(unknownReport.decision, .keep)
        XCTAssertFalse(unknownReport.offFinalized)
        XCTAssertTrue(h.events.isEmpty)
        XCTAssertEqual(h.guardValue, true); XCTAssertEqual(h.legacyValue, true)
    }

    func testPositivelyAbsentRegistrationReleasesButUnavailableDoesNot() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); _ = try h.createSchedule()
        XCTAssertEqual(h.derive().decision, .deny)
        h.rules.center.held = [:]
        XCTAssertEqual(h.derive().decision, .release)
        XCTAssertNil(h.guardValue)
    }

    func testMigrationOrdersDerivedWriteOldClearMarkerAndRetriesEveryInterruption() throws {
        for failure in ["write", "legacy", "marker", "none"] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            h.failure = failure; h.legacyValue = true
            let report = h.derive()
            XCTAssertEqual(report.decision, .release)
            XCTAssertEqual(report.migrated, failure == "none")
            XCTAssertEqual(h.events.first, "write:flint.guard:nil")
            if failure == "write" { XCTAssertEqual(h.legacyValue, true); XCTAssertEqual(h.events.count, 1) }
            else { XCTAssertEqual(h.events[1], "legacy") }
            if failure != "none" { XCTAssertFalse(h.migrated) }
            h.failure = "none"; h.events = []
            XCTAssertTrue(h.derive().migrated)
            XCTAssertNil(h.guardValue); XCTAssertNil(h.legacyValue)
            if failure == "none" { XCTAssertEqual(h.events, ["write:flint.guard:nil"]) }
            else { XCTAssertEqual(h.events, ["write:flint.guard:nil", "legacy", "marker"]) }
        }
    }

    func testUnrecognizedMigrationMarkerRetriesClearAndReplacesMarker() throws {
        for marker in ["older-version", true, Data("malformed".utf8)] as [Any] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            h.rules.defaults.set(marker, forKey: FlintRemovalGuardReconciler.migrationKey)
            h.legacyValue = true
            var environment = h.environment
            environment.migrationComplete = { try FlintRemovalGuardReconciler.migrationComplete(defaults: h.rules.defaults) }
            environment.markMigration = {
                h.events.append("marker")
                h.rules.defaults.set("complete-v1", forKey: FlintRemovalGuardReconciler.migrationKey)
            }
            XCTAssertTrue(FlintRemovalGuardReconciler(environment: environment).reconcile().migrated)
            XCTAssertNil(h.legacyValue)
            XCTAssertEqual(h.events, ["write:flint.guard:nil", "legacy", "marker"])
            h.events = []
            XCTAssertTrue(FlintRemovalGuardReconciler(environment: environment).reconcile().migrated)
            XCTAssertEqual(h.events, ["write:flint.guard:nil"])
        }
    }

    func testPC46CommittedPassAllowsReleaseSuppressesArmingAndResumeDerivesRemainingOwner() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); _ = try h.createSchedule()
        XCTAssertEqual(h.derive().decision, .deny)
        let pass = h.passController()
        let preview = try pass.preview().get()
        h.migrated = false; h.legacyValue = true; h.events = []
        _ = try pass.use(previewRevision: preview.revision, operationID: "guard-pass").get()
        XCTAssertTrue(FlintPassRecoveryGate.read(ledger: h.rules.ledger, at: .init(clock: h.rules.clock)).isRecovering)
        XCTAssertEqual(h.events.prefix(3), ["write:flint.guard:nil", "legacy", "marker"])
        XCTAssertNil(h.guardValue); XCTAssertNil(h.legacyValue)
        var second = h.rules.schedule(tier: .hardcore); second.id = "new-in-recovery"
        _ = try h.save(second)
        XCTAssertEqual(h.derive().decision, .release, "Even a new occurrence is covered by committed recovery")
        _ = try pass.resumeNow().get()
        XCTAssertEqual(h.derive().decision, .deny)
    }

    func testInterruptedStartRecoveryDerivesOnlyAfterDurableApplication() throws {
        for failRecovery in [false, true] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            try h.optIn()
            XCTAssertThrowsError(try h.start(duration: 600, afterCommit: { throw RemovalGuardHarness.Failure.injected }))
            XCTAssertTrue(h.events.isEmpty)
            h.shield.failApply = failRecovery
            _ = h.controller().reconcile()
            if failRecovery {
                XCTAssertTrue(h.events.isEmpty, "Installing/failed recovery is unknown; no native guard write")
                XCTAssertFalse(h.migrated)
            } else {
                XCTAssertEqual(h.guardValue, true)
                XCTAssertEqual(try h.rules.ledger.read().get().sessionAuthority?.latest?.phase, .applied)
            }
        }
    }

    func testRuleCreateEditOffEachDerivesOnceAfterCommit() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        var calls = 0
        h.rules.onGuardReconcile = {
            calls += 1
            let saved = h.rules.load(FlintScheduleRule.self)
            XCTAssertEqual(saved.count, 1)
            if let saved = saved.first, saved.enabled {
                XCTAssertNotNil(h.rules.center.held[.init(saved.activityName)])
            }
        }
        var rule = try h.createSchedule(tier: .easy)
        XCTAssertEqual(calls, 1)
        rule.name = "Changed"
        _ = try h.save(rule)
        XCTAssertEqual(calls, 2)
        rule = try XCTUnwrap(h.rules.load(FlintScheduleRule.self).first)
        let arbiter = FlintRuleArbiter(environment: h.ruleEnvironment)
        guard case let .confirmationRequired(ticket, _) = arbiter.setEnabled(FlintScheduleRule.self,
            id: rule.id, enabled: false, revision: rule.revision, confirmation: nil) else { return XCTFail() }
        XCTAssertEqual(arbiter.setEnabled(FlintScheduleRule.self, id: rule.id, enabled: false,
            revision: rule.revision, confirmation: ticket), .applied)
        XCTAssertEqual(calls, 3)
    }

    func testSettingsDisclosureAuthorizationAndUnknownState() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        let settings = FlintRemovalGuardSettings(environment: h.environment)
        XCTAssertFalse(settings.status().enabled)
        XCTAssertEqual(settings.request(enabled: true), .disclosureRequired)
        XCTAssertEqual(h.preference.load(), .absent)
        XCTAssertEqual(settings.request(enabled: true, disclosureAccepted: true), .saved)
        XCTAssertEqual(settings.status().label, "Requested")
        _ = try h.createSchedule()
        XCTAssertTrue(settings.status().label.hasPrefix("On until "))
        h.authorized = false
        XCTAssertEqual(settings.status().label, "Unavailable (Screen Time not authorized)")
        h.rules.defaults.set(Data("bad".utf8), forKey: FlintRemovalGuardPreference.key)
        XCTAssertEqual(settings.request(enabled: false), .unavailable)
        XCTAssertFalse(FlintRemovalGuardSettings.capture(defaults: h.rules.defaults))
    }

    func testAdditiveRuleAndSessionCodecAndRearmPreserveCapturedValue() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        var metadata = FlintRuleProtection(timeZoneID: "UTC")
        metadata.occurrence = .init(start: h.rules.now, end: h.rules.now.addingTimeInterval(600))
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(metadata)) as? [String: Any])
        old.removeValue(forKey: "removalGuard")
        let decoded = try JSONDecoder().decode(FlintRuleProtection.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(decoded.removalGuard); XCTAssertTrue(decoded.isValid)
        metadata.removalGuard = true
        XCTAssertEqual(try JSONDecoder().decode(FlintRuleProtection.self, from: JSONEncoder().encode(metadata)), metadata)
        try h.optIn()
        let session = try h.start(duration: 600)
        let plan = FlintSessionAutoClearPlan.make(start: h.rules.now, end: h.rules.now.addingTimeInterval(600), calendar: h.rules.clock.calendar())
        XCTAssertEqual(session.rearmed(monitorName: "new", plan: plan, at: h.rules.now, countsTowardLimit: true).removalGuard, true)
        XCTAssertEqual(session.checkpointed(clock: h.rules.clock).removalGuard, true)
        XCTAssertEqual(try JSONDecoder().decode(FlintActiveSession.self, from: JSONEncoder().encode(session)), session)
    }

    func testQueuedDailyChangeCapturesCurrentPreferenceOnlyAtBoundary() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn()
        var initial = FlintLimitRule(id: "daily", name: "Daily", thresholdMinutes: 30, breakLevel: .hardcore,
            protection: .init(timeZoneID: "UTC"))
        initial.protection?.removalGuard = true
        let old = h.rules.install(initial)
        var change = old; change.thresholdMinutes = 60
        let arbiter = FlintRuleArbiter(environment: h.ruleEnvironment)
        guard case let .deferRequired(ticket, end) = arbiter.upsert(change) else { return XCTFail() }
        XCTAssertEqual(arbiter.upsert(change, confirmation: ticket), .queued(until: end))
        try h.preference.save(.init()) // Simulates future intent changing; never rewrites the old capture.
        XCTAssertEqual(h.rules.load(FlintLimitRule.self).first?.protection?.removalGuard, true)
        h.rules.advance(to: end)
        XCTAssertTrue(arbiter.applyQueued(FlintLimitRule.self))
        let next = try XCTUnwrap(h.rules.load(FlintLimitRule.self).first)
        XCTAssertEqual(next.thresholdMinutes, 60)
        XCTAssertEqual(next.protection?.removalGuard, false)
        XCTAssertNotEqual(next.protection?.occurrence?.identity, old.protection?.occurrence?.identity)
        XCTAssertNil(h.guardValue)
    }

    func testSameOccurrenceEditsPreserveNilAndTrueRatherThanBackfillingPreference() throws {
        for captured in [nil, true] as [Bool?] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            var initial = h.rules.schedule(tier: .hardcore)
            initial.protection?.removalGuard = captured
            var old = h.rules.install(initial)
            try h.optIn()
            old.schedule.endHour = 18
            let next = try h.save(old)
            XCTAssertEqual(next.protection?.removalGuard, captured)
            XCTAssertEqual(next.protection?.occurrence?.identity, old.protection?.occurrence?.identity)
        }
    }

    func testQueuedChangeWithinSameOccurrencePreservesCapture() throws {
        for captured in [nil, true] as [Bool?] {
            let h = try RemovalGuardHarness(); defer { h.clean() }
            var initial = h.rules.schedule(tier: .hardcore)
            initial.protection?.removalGuard = captured
            let old = h.rules.install(initial)
            var change = old; change.breakLevel = .easy; change.schedule.endHour = 18
            let arbiter = FlintRuleArbiter(environment: h.ruleEnvironment)
            guard case let .deferRequired(ticket, end) = arbiter.upsert(change) else { return XCTFail() }
            XCTAssertEqual(arbiter.upsert(change, confirmation: ticket), .queued(until: end))
            try h.optIn()
            h.rules.advance(to: end)
            XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self))
            let next = try XCTUnwrap(h.rules.load(FlintScheduleRule.self).first)
            XCTAssertEqual(next.protection?.occurrence?.identity, old.protection?.occurrence?.identity)
            XCTAssertEqual(next.protection?.removalGuard, captured)
        }
    }

    func testClockDiscontinuityAndRebootWaitForOwnerCheckpointThenExpireBoundedly() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        try h.optIn(); let session = try h.start(duration: 600)
        h.rules.now.addTimeInterval(-3600)
        XCTAssertEqual(h.derive().decision, .deny)
        h.rules.boot = "new-boot"; h.rules.monotonic = 10
        h.events = []
        XCTAssertEqual(h.derive().decision, .keep)
        XCTAssertTrue(h.events.isEmpty, "An uncheckpointed fallback cannot re-arm")
        _ = h.controller().reconcile()
        XCTAssertEqual(h.guardValue, true)
        h.rules.advance(600)
        h.controller().handleMonitorEvent(.intervalDidEnd, activity: h.store.session?.monitorName ?? session.monitorName)
        XCTAssertNil(h.guardValue)
    }

    func testOpenEndedLegacyCannotArmAndBusyAuthorityCannotWriteOrShowOff() throws {
        let h = try RemovalGuardHarness(); defer { h.clean() }
        let legacy = FlintActiveSession(name: "Legacy", startedAt: h.rules.now, endsAt: nil,
            breakLevel: .hardcore, monitorName: "flint.session.legacy")
        h.store.session = legacy
        try h.rules.ledger.transaction { $0.sessionAuthority?.adopt(legacy) }.get()
        try h.optIn()
        XCTAssertEqual(h.derive().decision, .release)
        var busy = h.environment; busy.withAuthority = { _ in false }
        h.events = []
        let busyReport = FlintRemovalGuardReconciler(environment: busy).reconcile()
        XCTAssertEqual(busyReport.decision, .keep)
        XCTAssertFalse(busyReport.offFinalized)
        XCTAssertTrue(h.events.isEmpty)
        XCTAssertTrue(FlintRemovalGuardSettings(environment: busy).status().unavailable)
    }
}

private final class RemovalGuardHarness {
    enum Failure: Error { case injected }
    let rules: RuleHarness
    let store = RemovalSessionStore()
    let shield = RemovalSessionShield()
    var events: [String] = []
    var guardValue: Bool?
    var legacyValue: Bool?
    var migrated = false
    var authorized = true
    var failure = "none"
    var failPreferenceSave = false
    var forceUnavailableRecoveryGate = false
    private func wrappedPreferenceStore(key: String) -> FlintRemovalGuardPreference.Store {
        let defaults = rules.defaults
        return .init(read: {
            guard defaults.ruleReadReady else { throw FlintRemovalGuardPreference.Error.unavailable }
            guard let object = defaults.ruleObject(key) else { return nil }
            guard let data = object as? Data else { throw FlintRemovalGuardPreference.Error.unavailable }
            return data
        }, write: { data in
            if self.failPreferenceSave { throw FlintRemovalGuardPreference.Error.unavailable }
            if defaults.usesRuleIndex {
                guard defaults.commitRuleValues([key: data]) else { throw FlintRemovalGuardPreference.Error.unavailable }
                return
            }
            defaults.set(data, forKey: key)
            guard defaults.flintSynchronize() else { throw FlintRemovalGuardPreference.Error.unavailable }
        })
    }
    var preference: FlintRemovalGuardPreference.Store { wrappedPreferenceStore(key: FlintRemovalGuardPreference.key) }
    var allFinitePreference: FlintRemovalGuardPreference.Store { wrappedPreferenceStore(key: FlintRemovalGuardPreference.allActiveBlocksKey) }
    init() throws {
        rules = try RuleHarness()
        store.defaults = rules.defaults
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: rules.environment))
        _ = try rules.ledger.read().get()
    }
    func clean() { rules.onGuardReconcile = nil; rules.clean() }
    var environment: FlintRemovalGuardReconciler.Environment {
        .init(clock: rules.clock, withAuthority: { body in
            FlintRuleStoreLock.withLock(environment: self.rules.environment) { body(); return true } ?? false
        }, recoveryGate: { clock in
            self.forceUnavailableRecoveryGate ? .unavailable : .read(ledger: self.rules.ledger, at: .init(clock: clock))
        }, pendingPassRelease: {
            guard case let .success(state) = self.rules.ledger.peek(), state.hasValidPassRecovery else { return nil }
            return state.emergencyRecovery?.releasePending == true
        }, storageReady: {
            FlintSleepPair.ready(self.rules.defaults)
        }, inventory: { clock in
            FlintRemovalGuardInventory.load(environment: self.rules.environment, store: self.store, clock: clock)
        }, isAuthorized: { self.authorized }, write: { name, value in
            self.events.append("write:\(name):\(value == true ? "true" : "nil")")
            if self.failure == "write" { throw Failure.injected }
            if value == true {
                let authority = try self.rules.ledger.peek().get().sessionAuthority
                XCTAssertFalse(authority.map { !$0.provesIdle && $0.latest?.phase == .installing } == true)
            }
            self.guardValue = value
        }, migrationComplete: { self.migrated }, clearLegacy: {
            self.events.append("legacy")
            if self.failure == "legacy" { throw Failure.injected }
            self.legacyValue = nil
        }, markMigration: {
            self.events.append("marker")
            if self.failure == "marker" { throw Failure.injected }
            self.migrated = true
        }, preference: preference, allFinitePreference: allFinitePreference)
    }
    @discardableResult func derive() -> FlintRemovalGuardReconciler.Report {
        FlintRemovalGuardReconciler(environment: environment).reconcile()
    }
    func optIn() throws {
        try preference.save(.init(enabled: true, disclosedAt: rules.now, disclosureVersion: 1))
    }
    var ruleEnvironment: FlintRuleReloadEnvironment {
        var env = rules.environment
        let recorder = env.reconcileRemovalGuard
        env.reconcileRemovalGuard = { recorder(); _ = self.derive() }
        env.recoveryGate = { .read(ledger: self.rules.ledger, at: .init(clock: self.rules.clock)) }
        return env
    }
    func save(_ rule: FlintScheduleRule) throws -> FlintScheduleRule {
        let arbiter = FlintRuleArbiter(environment: ruleEnvironment)
        let result = arbiter.upsert(rule)
        if case let .confirmationRequired(ticket, _) = result { XCTAssertEqual(arbiter.upsert(rule, confirmation: ticket), .applied) }
        else { XCTAssertEqual(result, .applied) }
        return try XCTUnwrap(rules.load(FlintScheduleRule.self).first { $0.id == rule.id })
    }
    func createSchedule(tier: BreakLevel = .hardcore) throws -> FlintScheduleRule { try save(rules.schedule(tier: tier)) }
    func controller(afterCommit: @escaping () throws -> Void = {}) -> FlintSessionController {
        FlintSessionController(environment: .init(store: { self.store }, shield: shield,
            webRestrictions: RemovalSessionWeb(), registrar: RemovalSessionRegistrar(center: rules.center),
            isAuthorized: { self.authorized }, clock: rules.clock, healthDefaults: { self.rules.defaults },
            ledger: { self.rules.ledger }, transitionLock: { .init(directory: self.rules.directory, timeout: 0.2) },
            recoveryGate: { .read(ledger: self.rules.ledger, at: .init(clock: self.rules.clock)) },
            afterStartCommit: afterCommit, captureRemovalGuard: { FlintRemovalGuardSettings.capture(defaults: self.rules.defaults) },
            removalGuardOffPending: {
                guard case let .value(value, _) = self.preference.load() else { return false }
                return value.deferredOffUntil != nil
            },
            reconcileRemovalGuard: { _ = self.derive() }))
    }
    func start(duration: TimeInterval, afterCommit: @escaping () throws -> Void = {}) throws -> FlintActiveSession {
        try controller(afterCommit: afterCommit).startBlockNow(selection: .init(), duration: duration,
            breakLevel: .hardcore, origin: .appUI, confirmed: true)
    }
    func passController(beforeRelease: @escaping () -> Void = {}) -> FlintEmergencyPassController {
        FlintEmergencyPassController(environment: .init(ledger: { self.rules.ledger }, clock: rules.clock,
            scope: { state, now in
                try FlintEmergencyPassScope.load(state: state, at: now, defaults: self.rules.defaults,
                    calendar: self.rules.clock.calendar())
            }, registerCarrier: { _, _, _ in }, stopCarrier: { _ in }, terminate: { sessions, acceptedAt in
                for session in sessions {
                    guard self.controller().endCommittedEmergencyPass(session, at: acceptedAt) else { throw Failure.injected }
                }
            },
            release: { _ in
                XCTAssertTrue(FlintPassRecoveryGate.read(ledger: self.rules.ledger, at: .init(clock: self.rules.clock)).isRecovering)
                beforeRelease()
                let report = self.derive()
                guard report.applied && report.migrated && report.offFinalized else { throw Failure.injected }
            }, resume: { _, _ in
                let report = self.derive()
                guard report.offFinalized else { throw Failure.injected }
            }, emit: { _ in }))
    }
}

private final class RemovalSessionStore: FlintSessionStateStoring {
    var defaults: UserDefaults?
    var session: FlintActiveSession?
    var selection: FamilyActivitySelection?
    func loadActiveSession() -> FlintActiveSession? { session }
    func hasActiveSessionRecord() -> Bool { session != nil }
    func saveActiveSession(_ session: FlintActiveSession) {
        self.session = session
        defaults?.set(try? JSONEncoder().encode(session), forKey: "flint.activeSession")
    }
    func clearActiveSession() { session = nil; defaults?.removeObject(forKey: "flint.activeSession") }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        struct Snapshot: Encodable { let sessionID: String; let selection: FamilyActivitySelection }
        self.selection = selection
        defaults?.set(try? JSONEncoder().encode(Snapshot(sessionID: sessionID, selection: selection)), forKey: "flint.activeSession.selection")
    }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { selection }
    func clearSessionSelection() { selection = nil; defaults?.removeObject(forKey: "flint.activeSession.selection") }
}
private final class RemovalSessionShield: FlintSessionShielding {
    var failApply = false
    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts { .init(applications: 1) }
    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets { .init(applications: ["A"]) }
    func fingerprint(of selection: FamilyActivitySelection) -> String { "A" }
    func applyBlockList(_ selection: FamilyActivitySelection) throws { if failApply { throw RemovalGuardHarness.Failure.injected } }
    func clear() {}
    func retainsAppliedSettings() -> Bool { false }
}
private struct RemovalSessionWeb: FlintSessionWebRestricting { func reconcile(_ session: FlintActiveSession, clock: FlintClock) {} }
private final class RemovalSessionRegistrar: FlintSessionActivityRegistering {
    let center: FakeActivityCenter
    init(center: FakeActivityCenter) { self.center = center }
    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        try center.startMonitoring(.init(name), during: .init(intervalStart: plan.intervalStart,
            intervalEnd: plan.intervalEnd, repeats: false, warningTime: plan.warningTime), events: [:])
    }
    func stopMonitoring(_ names: [String]) { center.stopMonitoring(names.map { .init($0) }) }
    func registeredActivityNames() -> Set<String> { Set(center.activities.map(\.rawValue)) }
}
