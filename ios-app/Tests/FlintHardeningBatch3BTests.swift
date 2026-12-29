import XCTest
import Darwin
import DeviceActivity
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// Regression suite for Hardening Batch 3B (`3B-1`, `3B-2`, `3B-3`).
/// Covers cross-domain ledger raw-anchor gating, cold-launch `.launch`+`.foreground` dwell
/// and lock fail-closed behavior, and Instagram `pending` / `requiresRemovalGuard` / post-reboot
/// lost-meter `resetMeter` lifecycles.
final class FlintHardeningBatch3BTests: XCTestCase {

    @MainActor
    private struct TestReconcilerLayer: FlintProtectionLayer {
        let domain: String
        let run: (FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport
        func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
            try await run(trigger)
        }
    }

    private func makeMaturedDeleteLimit(id: String, at now: Date, monotonic: TimeInterval, boot: String) -> FlintLimitRule {
        var limit = FlintLimitRule(
            id: id, name: "Social", thresholdMinutes: 15,
            breakLevel: .easy, enabled: false, protection: .init(timeZoneID: "UTC")
        )
        let maturedAnchor = FlintEditDelayAnchor(
            duration: 60,
            remainingSeconds: 0,
            instant: FlintLedgerInstant(wall: now, monotonic: monotonic, bootID: boot),
            reanchoredAfterReboot: false
        )
        limit.protection?.revision = 2
        limit.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .delete,
            baseRevision: 2,
            snapshot: nil,
            fingerprint: "delete:\(id)",
            batchID: UUID(),
            deferredSleepData: nil,
            anchor: maturedAnchor,
            status: .countingDown
        )
        return limit
    }

    // MARK: - 3B-1: Cross-domain raw anchor validation for session, usageCooldowns, delayedBlock, instagram

    func test3B1_PreRebootActiveSessionBlocksCrossDomainMaturedLimitDelete() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.boot = "boot-A"
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z"))
        h.monotonic = 1_000
        _ = try h.ledger.read().get()

        // No enabled schedules/limits/openLimits, only a disabled limit carrying a matured .delete.
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: h.defaults))
        let limit = makeMaturedDeleteLimit(id: "lim-session-f5", at: h.now, monotonic: h.monotonic, boot: "boot-A")
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))

        // Install an active timed Hardcore session anchored on boot-A (12:00–12:20 UTC).
        let session = FlintActiveSession(
            id: "sess-pre-reboot",
            name: "Deep Focus",
            startedAt: h.now,
            endsAt: h.now.addingTimeInterval(20 * 60),
            breakLevel: .hardcore,
            monitorName: "flint.session.pre-reboot",
            monotonicStart: h.monotonic,
            bootSessionID: "boot-A",
            plannedDuration: 20 * 60
        )
        var sel = FamilyActivitySelection()
        sel.applicationTokens = [try fictionalRuleToken("sess-app")]
        let selData = try JSONEncoder().encode(sel)
        try h.ledger.transaction { state in
            var authority = FlintSessionAuthority(initializedAt: h.now)
            try authority.install(
                session, selection: selData, source: .manual,
                operationID: "op-sess-1", fingerprint: "fp-1", expectedRevision: 0,
                at: FlintLedgerInstant(clock: h.clock)
            )
            try authority.markApplied(session)
            state.version = 3
            state.sessionAuthority = authority
            state.sessionAuthorityVersion = 1
        }.get()
        FlintGroupStore(projectionDefaults: h.defaults).saveActiveSession(session)

        // Same boot: raw anchors valid.
        XCTAssertTrue(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))

        // Reboot to boot-B with wall clock jumped past session end (12:30 UTC).
        h.boot = "boot-B"
        h.monotonic = 40
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T12:30:00Z"))

        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-1: pre-reboot active session anchor must fail raw current-boot validation"
        )
        XCTAssertTrue(FlintRuleArbiter(environment: h.environment).applyQueued(FlintLimitRule.self, allowHostDeletes: true))
        let surviving = h.load(FlintLimitRule.self)
        XCTAssertEqual(surviving.map(\.id), ["lim-session-f5"])
        XCTAssertEqual(surviving.first?.protection?.pendingEditDelay?.status, .readyForHostDelete)
    }

    func test3B1_PreRebootInstagramUsageCooldownDelayedBlockAndUnreadableLedgerFailClosed() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.boot = "boot-A"
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T10:50:00Z"))
        h.monotonic = 2_000
        _ = try h.ledger.read().get()
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintLimitRule](), key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let tokenData = try JSONEncoder().encode(try fictionalRuleToken("ig-3b1") as ApplicationToken)
        let bootAInstant = FlintLedgerInstant(clock: h.clock)

        // (a) Active Instagram with pending disableAt (11:00) anchored on boot-A.
        var ig = InstagramCycle(token: tokenData, now: bootAInstant, calendar: cal)
        ig.installing = false
        ig.pending = false
        ig.guardWindow = InstagramCycle.occurrence(bootAInstant.wall, calendar: cal)
        ig.guardAnchor = bootAInstant
        ig.disableAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z"))
        ig.disableAnchor = bootAInstant
        try h.ledger.transaction { $0.instagram = ig }.get()
        XCTAssertTrue(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))

        // Reboot to boot-B past disableAt (11:05).
        h.boot = "boot-B"
        h.monotonic = 50
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T11:05:00Z"))
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-1: pre-reboot Instagram guardAnchor/disableAnchor must block cross-domain host delete"
        )

        // (b) Active cooling Usage Cooldown anchored on boot-A.
        try h.ledger.transaction { state in
            state.instagram = nil
            var sel = FamilyActivitySelection()
            sel.applicationTokens = [try fictionalRuleToken("cd-3b1")]
            var cd = FlintUsageCooldownRule(
                name: "News",
                selectionData: try JSONEncoder().encode(sel),
                usageMinutes: 5,
                cooldownMinutes: 25,
                now: bootAInstant
            )
            cd.cooling = true
            cd.anchor = bootAInstant
            cd.usageRegistered = true
            cd.pending = false
            cd.needsRepair = false
            state.usageCooldowns = FlintUsageCooldownState(rules: [cd])
        }.get()
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-1: pre-reboot cooling Usage Cooldown must fail raw current-boot validation"
        )

        // (c) Unfinished Delayed Block anchored on boot-A.
        try h.ledger.transaction { state in
            state.usageCooldowns = nil
            var sel = FamilyActivitySelection()
            sel.applicationTokens = [try fictionalRuleToken("db-3b1")]
            var block = FlintDelayedBlock(
                scopeName: "Social",
                selectionData: try JSONEncoder().encode(sel),
                graceMinutes: 3,
                blockMinutes: 15,
                now: bootAInstant,
                calendar: cal
            )
            block.finished = false
            block.needsRepair = false
            state.delayedBlock = block
        }.get()
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-1: pre-reboot unfinished Delayed Block must fail raw current-boot validation"
        )

        // Clear all ledger domains -> valid on boot-B, then make ledger unavailable -> must fail closed.
        try h.ledger.transaction { $0.delayedBlock = nil }.get()
        XCTAssertTrue(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))

        h.ledgerAvailable = false
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-1: unavailable ledger must fail closed"
        )
    }

    func test3B1_UninitializedLedgerAllowsCleanFreshInstallDeletion() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Inactive Easy schedule (20:00–22:00 UTC at h.now = 12:00 UTC) with never-initialized ledger.
        let sched = h.install(FlintScheduleRule(
            id: "sched-fresh-del",
            name: "Evening",
            schedule: .init(startHour: 20, endHour: 22),
            breakLevel: .easy,
            allowListMode: true,
            protection: .init(timeZoneID: "UTC")
        ))

        if case let .failure(.unavailable(reason)) = h.ledger.peek() {
            XCTAssertEqual(reason, "ledger is not initialized")
        } else {
            XCTFail("3B-B1: fresh harness ledger should start uninitialized")
        }

        XCTAssertTrue(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-B1: clean never-initialized ledger with no legacy markers must pass current-boot anchor validation"
        )
        let arbiter = FlintRuleArbiter(environment: h.environment)
        let first = arbiter.delete(
            FlintScheduleRule.self,
            id: sched.id,
            revision: sched.revision,
            confirmation: nil
        )
        guard case let .confirmationRequired(token, raisesTier: false) = first else {
            return XCTFail("3B-B1: clean fresh-install delete must request confirmation (not .unavailable), got \(first)")
        }
        let result = arbiter.delete(
            FlintScheduleRule.self,
            id: sched.id,
            revision: sched.revision,
            confirmation: token
        )
        XCTAssertEqual(result, .applied, "3B-B1: clean fresh-install rule deletion must succeed before first publish()")
        XCTAssertTrue(h.load(FlintScheduleRule.self).isEmpty)
    }

    func test3B1_UninitializedLedgerFailsClosedWithLegacyActiveSessionOrEditDelayMarker() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let sched = h.install(FlintScheduleRule(
            id: "sched-legacy-failclosed",
            name: "Evening",
            schedule: .init(startHour: 20, endHour: 22),
            breakLevel: .easy,
            allowListMode: true,
            protection: .init(timeZoneID: "UTC")
        ))
        let arbiter = FlintRuleArbiter(environment: h.environment)
        let store = FlintGroupStore(projectionDefaults: h.defaults)

        // (a) Legacy flint.activeSession record present while ledger is uninitialized -> fail closed.
        let legacySession = FlintActiveSession(
            id: "legacy-sess",
            name: "Legacy Focus",
            startedAt: h.now,
            endsAt: h.now.addingTimeInterval(15 * 60),
            breakLevel: .hardcore,
            monitorName: "flint.session.legacy",
            monotonicStart: h.monotonic,
            bootSessionID: h.boot,
            plannedDuration: 15 * 60
        )
        store.saveActiveSession(legacySession)
        if case let .failure(.unavailable(reason)) = h.ledger.peek() {
            XCTAssertEqual(reason, "ledger is not initialized")
        } else {
            XCTFail("3B-B1: ledger must still be uninitialized")
        }
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-B1: uninitialized ledger with legacy activeSession record must fail closed"
        )
        XCTAssertEqual(
            arbiter.delete(FlintScheduleRule.self, id: sched.id, revision: sched.revision, confirmation: nil),
            .unavailable
        )
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [sched.id])

        // Corrupt legacy activeSession bytes must also fail closed.
        store.clearActiveSession()
        XCTAssertTrue(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))
        h.defaults.set(Data("corrupt-legacy-session".utf8), forKey: "flint.activeSession")
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-B1: uninitialized ledger with unreadable legacy activeSession bytes must fail closed"
        )
        h.defaults.removeObject(forKey: "flint.activeSession")
        XCTAssertTrue(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))

        // (b) Edit Delay configured marker present while ledger is uninitialized -> fail closed.
        XCTAssertTrue(FlintEditDelayStore.writeConfiguredMarker(in: h.defaults))
        if case let .failure(.unavailable(reason)) = h.ledger.peek() {
            XCTAssertEqual(reason, "ledger is not initialized")
        } else {
            XCTFail("3B-B1: ledger must still be uninitialized")
        }
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-B1: uninitialized ledger with Edit Delay configured marker must fail closed"
        )
        XCTAssertEqual(
            arbiter.delete(FlintScheduleRule.self, id: sched.id, revision: sched.revision, confirmation: nil),
            .unavailable
        )
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [sched.id])
    }

    func test3B1_MissingAfterInitAndCorruptLedgerFailClosed() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let sched = h.install(FlintScheduleRule(
            id: "sched-ledger-failclosed",
            name: "Evening",
            schedule: .init(startHour: 20, endHour: 22),
            breakLevel: .easy,
            allowListMode: true,
            protection: .init(timeZoneID: "UTC")
        ))
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // Initialize ledger so initializedMarker != nil and ledger.json exists.
        _ = try h.ledger.read().get()
        XCTAssertNotNil(h.marker)
        XCTAssertTrue(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))

        // (a) Delete ledger.json after initialization -> "ledger missing after initialization" fails closed.
        try FileManager.default.removeItem(at: h.ledger.fileURL)
        if case let .failure(.unavailable(reason)) = h.ledger.peek() {
            XCTAssertEqual(reason, "ledger missing after initialization")
        } else {
            XCTFail("3B-B1: deleting ledger.json with marker present must report missing after initialization")
        }
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-B1: missing ledger after initialization must strictly fail closed"
        )
        XCTAssertEqual(
            arbiter.delete(FlintScheduleRule.self, id: sched.id, revision: sched.revision, confirmation: nil),
            .unavailable
        )
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [sched.id])

        // (b) Truncated/corrupt ledger JSON -> fails closed.
        try Data("{truncated-corrupt-json".utf8).write(to: h.ledger.fileURL, options: .atomic)
        if case .success = h.ledger.peek() {
            XCTFail("3B-B1: corrupt ledger JSON must fail peek()")
        }
        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "3B-B1: corrupt ledger JSON must strictly fail closed"
        )
        XCTAssertEqual(
            arbiter.delete(FlintScheduleRule.self, id: sched.id, revision: sched.revision, confirmation: nil),
            .unavailable
        )
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [sched.id])
    }

    // MARK: - 3B-2: Cold-launch .launch + .foreground double-pass hold & lock timeout fail-closed

    @MainActor
    func test3B2_ColdLaunchLaunchPlusForegroundAfterRebootRepairDefersMaturedDelete() async throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.boot = "boot-A"
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T10:00:00Z"))
        h.monotonic = 1_000
        _ = try h.ledger.read().get()

        // Schedule active 11:00–13:00 on boot-A; disabled limit with matured .delete.
        var sched = FlintScheduleRule(
            id: "sched-3b2", name: "Work", schedule: .init(startHour: 11, endHour: 13),
            breakLevel: .hardcore, allowListMode: true, enabled: true, protection: .init(timeZoneID: "UTC")
        )
        sched = h.install(sched)
        let limit = makeMaturedDeleteLimit(id: "lim-3b2", at: h.now, monotonic: h.monotonic, boot: "boot-A")
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))

        // Reboot to boot-B past schedule end (14:00 UTC).
        h.boot = "boot-B"
        h.monotonic = 50.0
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T14:00:00Z"))

        let gate = FlintHostDeletePassGate(postRepairDwell: 5.0)
        var allowedPerPass: [(FlintProtectionTrigger, Bool)] = []

        let reconciler = FlintProtectionReconciler(
            layers: [
                TestReconcilerLayer(domain: "schedules") { trigger in
                    allowedPerPass.append((trigger, gate.allowed))
                    _ = FlintRuleArbiter(environment: h.environment).applyQueued(
                        FlintScheduleRule.self, allowHostDeletes: gate.allowed
                    )
                    return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
                },
                TestReconcilerLayer(domain: "limits") { _ in
                    _ = FlintRuleArbiter(environment: h.environment).applyQueued(
                        FlintLimitRule.self, allowHostDeletes: gate.allowed
                    )
                    return .init(enabled: 0, attempted: 0, armed: 0, failures: [])
                }
            ],
            now: { h.now },
            persist: { _ in },
            prepareTrigger: { trigger in
                gate.resetForPass()
                let valid = FlintRuleStoreLock.withLock(environment: h.environment) {
                    FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment)
                } ?? false
                gate.evaluate(trigger: trigger, rawAnchorsValid: valid, instant: FlintLedgerInstant(clock: h.clock))
            }
        )

        // Back-to-back cold launch: .launch followed 50ms later by .foreground and .configEdit.
        _ = await reconciler.reconcile(trigger: .launch)
        h.advance(0.05)
        _ = await reconciler.reconcile(trigger: .foreground)
        h.advance(0.05)
        _ = await reconciler.reconcile(trigger: .configEdit)

        XCTAssertEqual(allowedPerPass.map(\.1), [false, false, false],
                       "3B-2: cold-launch .launch + .foreground + .configEdit burst after reboot repair must keep host deletes deferred")
        XCTAssertEqual(h.load(FlintLimitRule.self).map(\.id), ["lim-3b2"],
                       "3B-2: matured limit delete must survive cold-launch double-pass after reboot")
        XCTAssertEqual(h.load(FlintLimitRule.self).first?.protection?.pendingEditDelay?.status, .readyForHostDelete)

        // After post-repair dwell elapses on the same boot, a later .foreground commits cleanly.
        h.advance(6.0)
        _ = await reconciler.reconcile(trigger: .foreground)
        XCTAssertEqual(allowedPerPass.last?.1, true)
        XCTAssertTrue(h.load(FlintLimitRule.self).isEmpty,
                      "3B-2: matured limit delete should commit after post-repair dwell on same boot")
    }

    @MainActor
    func test3B2_RuleStoreLockContentionFailsClosedToDeferredDeletes() throws {
        let h = try RuleHarness(); defer { h.clean() }
        _ = try h.ledger.read().get()
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintLimitRule](), key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))

        var contendedEnv = h.environment
        contendedEnv.withTransitionBoundary = { _ in false }
        let validUnderContention = FlintRuleStoreLock.withLock(environment: contendedEnv) {
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: contendedEnv)
        } ?? false

        XCTAssertFalse(validUnderContention, "3B-2: lock timeout/contention while peeking raw anchors must fail closed")

        let gate = FlintHostDeletePassGate(postRepairDwell: 5.0)
        XCTAssertFalse(gate.evaluate(
            trigger: .launch,
            rawAnchorsValid: validUnderContention,
            instant: FlintLedgerInstant(clock: h.clock)
        ))
        XCTAssertFalse(gate.allowed)
    }

    // MARK: - 3B-3: Instagram pending lifecycle, cooldown removal guard, deferred handoff, post-reboot resetMeter

    func test3B3_RequiresRemovalGuardAndPendingStaysTrueUntilGuardAppliedAndDeferredHandoff() throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("Requires iOS 17.4+") }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        var now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z"))
        var mono: TimeInterval = 5_000
        var boot = "boot-ig-1"
        let clock = FlintClock(now: { now }, monotonic: { mono }, bootSessionID: { boot }, calendar: { cal })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flint-3b3-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var marker: Date?
        let ledger = FlintProtectionLedger(
            directory: dir, clock: clock,
            initializedMarker: { marker }, setInitializedMarker: { marker = $0 },
            migrate: { state, at in state.importLegacyPass(.absent, at: at) }
        )
        _ = try ledger.read().get()

        let token = Data([0xAA, 0xBB])
        let consentID = UUID()

        // (a) Direct `requiresRemovalGuard` covers night, allFinite, and active cooldown-only guards.
        var base = InstagramCycle(token: token, now: FlintLedgerInstant(clock: clock), calendar: cal)
        base.installing = false
        base.pending = false
        XCTAssertFalse(base.requiresRemovalGuard)
        base.cooling = true
        base.cooldownRemovalGuard = true
        XCTAssertTrue(base.requiresRemovalGuard)
        base.cooldownRemovalGuard = nil
        base.cooldownGuard = consentID
        XCTAssertTrue(base.requiresRemovalGuard)
        base.cooling = false
        XCTAssertFalse(base.requiresRemovalGuard, "ended cooldown must not require removal guard alone")

        // (b) Cooldown-only guard (`removalGuard == nil`, `allFiniteGuard == nil`, `cooling == true`,
        //     `cooldownRemovalGuard == true`): `pending` stays `true` BEFORE and AFTER `reconcileGuard` fails,
        //     and clears to `false` ONLY after `guardReport.applied == true`.
        var coolingCycle = InstagramCycle(token: token, now: FlintLedgerInstant(clock: clock), calendar: cal)
        coolingCycle.installing = false
        coolingCycle.pending = true
        coolingCycle.cooling = true
        coolingCycle.wake = now.addingTimeInterval(InstagramCycle.cooldown)
        coolingCycle.offset = 0
        coolingCycle.guardWindow = InstagramCycle.occurrence(now, calendar: cal)
        coolingCycle.guardAnchor = FlintLedgerInstant(clock: clock)
        coolingCycle.cooldownRemovalGuard = true
        coolingCycle.cooldownGuard = consentID
        try ledger.transaction { $0.instagram = coolingCycle }.get()

        var activities = Set<String>()
        var eventsByActivity: [String: Set<String>] = [:]
        var guardApplied = false
        var pendingSeenInsideGuardReconcile: Bool?

        func runReconcile(reconcileRemovalGuard: Bool) -> Bool {
            FlintInstagram.reconcileAndVerify(
                reconcileRemovalGuard: reconcileRemovalGuard,
                ledger: ledger,
                now: { FlintLedgerInstant(clock: clock) },
                currentCalendar: { cal },
                withConsent: { body in body(.init(hardcore: true, finite: consentID)) },
                isAuthorized: { true },
                isAllowed: { true },
                inventory: { activities },
                hasMeterEvent: { m, e in eventsByActivity[m]?.contains(e) == true },
                decodeToken: { $0 },
                ensure: { monitor, _ in
                    activities.insert(monitor.name)
                    if !monitor.eventMinutes.isEmpty {
                        eventsByActivity[monitor.name] = Set(monitor.eventMinutes.keys)
                    }
                    return true
                },
                applyShields: { _, _ in true },
                stop: { names in
                    activities.subtract(names)
                    for n in names { eventsByActivity.removeValue(forKey: n) }
                },
                reconcileGuard: {
                    pendingSeenInsideGuardReconcile = try? ledger.peek().get().instagram?.pending
                    var r = FlintRemovalGuardReconciler.Report()
                    r.decision = .deny
                    r.applied = guardApplied
                    r.migrated = guardApplied
                    r.offFinalized = guardApplied
                    return r
                },
                publish: {}
            )
        }

        // First call: guardReport.applied == false -> pending MUST stay true before AND after guard reconcile.
        XCTAssertFalse(runReconcile(reconcileRemovalGuard: true))
        XCTAssertEqual(pendingSeenInsideGuardReconcile, true,
                       "3B-3(a): pending must remain true on disk until removal guard confirms applied")
        let afterFail = try XCTUnwrap(ledger.peek().get().instagram)
        XCTAssertEqual(afterFail.pending, true, "3B-3(b): cooldown-only guard failure must keep pending = true")
        XCTAssertEqual(afterFail.removalGuardPending, true)

        // Second call: guardReport.applied == true -> pending clears cleanly to false.
        guardApplied = true
        XCTAssertTrue(runReconcile(reconcileRemovalGuard: true))
        let afterSuccess = try XCTUnwrap(ledger.peek().get().instagram)
        XCTAssertEqual(afterSuccess.pending, false)
        XCTAssertNil(afterSuccess.removalGuardPending)

        // (c) `reconcileRemovalGuard: false` handoff (FlintProtectionLiveLayers.prepare -> Layer 8).
        XCTAssertTrue(runReconcile(reconcileRemovalGuard: false))
        let afterDeferredPrep = try XCTUnwrap(ledger.peek().get().instagram)
        XCTAssertEqual(afterDeferredPrep.pending, true,
                       "3B-3: reconcileRemovalGuard: false must retain pending = true until Layer 8 confirms")
        XCTAssertEqual(afterDeferredPrep.removalGuardPending, true)

        // Layer 8 fails -> pending stays true.
        XCTAssertFalse(FlintInstagram.completeDeferredRemovalGuard(
            guardApplied: false, ledger: ledger, observedActivities: { activities }
        ))
        XCTAssertEqual(try ledger.peek().get().instagram?.pending, true)

        // Layer 8 succeeds -> pending clears to false.
        XCTAssertTrue(FlintInstagram.completeDeferredRemovalGuard(
            guardApplied: true, ledger: ledger, observedActivities: { activities }
        ))
        XCTAssertEqual(try ledger.peek().get().instagram?.pending, false)
        XCTAssertNil(try ledger.peek().get().instagram?.removalGuardPending)

        // Guard: an unsettled cycle (`pending == true`, `removalGuardPending == nil`) must NOT be cleared by Layer 8.
        try ledger.transaction { state in
            state.instagram?.pending = true
            state.instagram?.removalGuardPending = nil
        }.get()
        _ = FlintInstagram.completeDeferredRemovalGuard(
            guardApplied: true, ledger: ledger, observedActivities: { activities }
        )
        XCTAssertEqual(try ledger.peek().get().instagram?.pending, true,
                       "3B-3: Layer 8 must never clear pending when registration/shields never settled")

        // (d) Post-reboot lost-meter resetMeter must NOT be suppressed by guardAnchor re-anchoring setting pending = true.
        var daytimeCycle = InstagramCycle(token: token, now: FlintLedgerInstant(clock: clock), calendar: cal)
        daytimeCycle.installing = false
        daytimeCycle.pending = false
        daytimeCycle.cooling = false
        daytimeCycle.usageRegistered = true
        daytimeCycle.guardWindow = InstagramCycle.occurrence(now, calendar: cal)
        daytimeCycle.guardAnchor = FlintLedgerInstant(clock: clock)
        daytimeCycle.allFiniteGuard = consentID
        let preRebootMeter = daytimeCycle.meter
        try ledger.transaction { $0.instagram = daytimeCycle }.get()

        // Reboot to boot-ig-2; OS dropped the daytime meter (`activities` is empty).
        boot = "boot-ig-2"
        mono = 30
        now = now.addingTimeInterval(600)
        activities = []
        eventsByActivity = [:]
        guardApplied = true

        XCTAssertTrue(runReconcile(reconcileRemovalGuard: true))
        let postReboot = try XCTUnwrap(ledger.peek().get().instagram)
        XCTAssertNotEqual(postReboot.meter, preRebootMeter,
                          "3B-3(c): post-reboot lost meter must still run resetMeter even after guardAnchor re-anchor sets pending = true")
        XCTAssertTrue(postReboot.usageRegistered)
        XCTAssertEqual(postReboot.pending, false)
        XCTAssertTrue(activities.contains(postReboot.meter))
    }
}
