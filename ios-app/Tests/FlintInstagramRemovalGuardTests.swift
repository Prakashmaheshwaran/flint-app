import XCTest
import DeviceActivity
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// Synthetic removal-guard regressions for the Instagram preset:
/// malformed saved app selections must never newly request device-wide removal denial,
/// while preserving healthy sibling owners, unknown-inventory keep semantics, unknown
/// boot/clock handling, valid token enforcement, absent consent, and Emergency Pass release.
final class FlintInstagramRemovalGuardTests: XCTestCase {
    private let night23 = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!
    private let day15 = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!

    private var malformedTokens: [Data] {
        [
            Data([1]),
            Data(),
            Data("{}".utf8),
            Data("{\"data\":123}".utf8),
            Data("{\"data\":\"!not-base64!\"}".utf8),
            Data("null".utf8)
        ]
    }

    private func validTokenData(_ sentinel: String = "instagram-guard-valid") throws -> Data {
        let token: ApplicationToken = try fictionalRuleToken(sentinel)
        return try JSONEncoder().encode(token)
    }

    // MARK: - 1. Malformed active preset alone at 23:00 never requests deny (including after pass release)

    func testMalformedActivePresetAtNightAloneNeverRequestsNewDenyEvenAfterPassRelease() throws {
        for badToken in malformedTokens {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            let consent = try h.optInAllFinite()
            let cycle = try h.installNightPreset(token: badToken, consent: consent)
            h.registerNightSchedule(for: cycle)

            // Direct reconciler evaluation at 23:00 on same boot with matching consent and
            // exact retained night registration must not newly request device-wide deny.
            let initial = h.reconcile()
            XCTAssertEqual(initial.decision, .release)
            XCTAssertTrue(initial.applied)
            XCTAssertNil(h.guardValue)
            XCTAssertNil(initial.until)
            XCTAssertNil(initial.allFiniteUntil)
            XCTAssertFalse(h.events.contains("write:flint.guard:true"))
            XCTAssertEqual(FlintRemovalGuardSettings(environment: h.environment).dualStatus().allFinite.label, "Requested")

            // Emergency Pass use releases cleanly; resuming immediately afterwards at 23:00
            // (with the malformed active preset and exact retained night registration still present)
            // must still never newly request device-wide deny.
            let pass = h.passController()
            let preview = try pass.preview().get()
            h.events = []
            _ = try pass.use(previewRevision: preview.revision, operationID: "ig-malformed-pass-\(badToken.count)").get()
            XCTAssertNil(h.guardValue)
            XCTAssertTrue(FlintPassRecoveryGate.read(ledger: h.rules.ledger, at: h.instant).isRecovering)

            _ = try pass.resumeNow().get()
            XCTAssertEqual(FlintPassRecoveryGate.read(ledger: h.rules.ledger, at: h.instant), .enforcing)
            let afterResume = h.reconcile()
            XCTAssertEqual(afterResume.decision, .release)
            XCTAssertTrue(afterResume.applied)
            XCTAssertNil(h.guardValue)
            XCTAssertNil(afterResume.until)
            XCTAssertFalse(h.events.contains("write:flint.guard:true"))
        }

        // Also verify natural 1-hour pass expiry back into enforcing at 23:00.
        let h = try InstagramGuardHarness(now: night23.addingTimeInterval(-3_600)); defer { h.clean() }
        let consent = try h.optInAllFinite()
        let cycle = try h.installNightPreset(token: Data([1]), consent: consent)
        h.registerNightSchedule(for: cycle)
        let pass = h.passController()
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "ig-malformed-natural-expiry").get()
        XCTAssertNil(h.guardValue)

        h.rules.advance(3_600) // 23:00 UTC, same boot
        h.events = []
        _ = try pass.reconcile().get()
        XCTAssertEqual(FlintPassRecoveryGate.read(ledger: h.rules.ledger, at: h.instant), .enforcing)
        let afterExpiry = h.reconcile()
        XCTAssertEqual(afterExpiry.decision, .release)
        XCTAssertNil(h.guardValue)
        XCTAssertFalse(h.events.contains("write:flint.guard:true"))
    }

    // MARK: - 2. Malformed active preset preserves healthy other owners and releases when they end

    func testMalformedActivePresetPreservesHealthyOtherOwnersAndReleasesWhenTheyEnd() throws {
        // (a) Healthy Hardcore schedule beside malformed active Instagram preset at 23:00.
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            try h.optInHardcore()
            let consent = try h.optInAllFinite()
            let cycle = try h.installNightPreset(token: Data([1]), consent: consent)
            h.registerNightSchedule(for: cycle)

            let scheduleEnd = night23.addingTimeInterval(1_800)
            let schedule = try h.createOneShotSchedule(start: night23, end: scheduleEnd, tier: .hardcore)
            XCTAssertEqual(schedule.protection?.removalGuard, true)

            let armed = h.reconcile()
            XCTAssertEqual(armed.decision, .deny)
            XCTAssertTrue(armed.applied)
            XCTAssertEqual(h.guardValue, true)
            XCTAssertEqual(armed.until, scheduleEnd)
            XCTAssertEqual(armed.hardcoreUntil, scheduleEnd)
            XCTAssertEqual(armed.allFiniteUntil, scheduleEnd)

            // Emergency Pass releases; resume re-arms the healthy schedule without using the malformed preset's 11:00 end.
            let pass = h.passController()
            let preview = try pass.preview().get()
            _ = try pass.use(previewRevision: preview.revision, operationID: "ig-sibling-hardcore").get()
            XCTAssertNil(h.guardValue)
            _ = try pass.resumeNow().get()
            let resumed = h.reconcile()
            XCTAssertEqual(resumed.decision, .deny)
            XCTAssertEqual(h.guardValue, true)
            XCTAssertEqual(resumed.until, scheduleEnd)

            // Once the healthy schedule finishes, the malformed preset alone must not retain denial.
            h.rules.advance(to: scheduleEnd)
            let afterHealthyEnd = h.reconcile()
            XCTAssertEqual(afterHealthyEnd.decision, .release)
            XCTAssertTrue(afterHealthyEnd.applied)
            XCTAssertNil(h.guardValue)
        }

        // (b) Healthy Easy all-finite schedule beside malformed active Instagram preset at 23:00.
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            let consent = try h.optInAllFinite()
            let cycle = try h.installNightPreset(token: Data("{}".utf8), consent: consent)
            h.registerNightSchedule(for: cycle)

            let scheduleEnd = night23.addingTimeInterval(1_200)
            let schedule = try h.createOneShotSchedule(start: night23, end: scheduleEnd, tier: .easy)
            XCTAssertEqual(schedule.protection?.allFiniteGuard, consent)

            let armed = h.reconcile()
            XCTAssertEqual(armed.decision, .deny)
            XCTAssertTrue(armed.applied)
            XCTAssertEqual(h.guardValue, true)
            XCTAssertEqual(armed.until, scheduleEnd)
            XCTAssertEqual(armed.allFiniteUntil, scheduleEnd)

            h.rules.advance(to: scheduleEnd)
            let afterHealthyEnd = h.reconcile()
            XCTAssertEqual(afterHealthyEnd.decision, .release)
            XCTAssertNil(h.guardValue)
        }
    }

    // MARK: - 3. Malformed active preset with retained cooldown registration never requests deny

    func testMalformedActivePresetWithRetainedCooldownRegistrationNeverRequestsDeny() throws {
        for useSuccessorWake in [false, true] {
            let h = try InstagramGuardHarness(now: day15); defer { h.clean() }
            let consent = try h.optInAllFinite()
            let cycle = try h.installCoolingPreset(
                token: Data([1]),
                consent: consent,
                includeNightCapture: true
            )
            h.registerNightSchedule(for: cycle)
            try h.registerCooldownWake(for: cycle, useSuccessor: useSuccessorWake)

            let report = h.reconcile()
            XCTAssertEqual(report.decision, .release)
            XCTAssertTrue(report.applied)
            XCTAssertNil(h.guardValue)
            XCTAssertNil(report.allFiniteUntil)
            XCTAssertFalse(h.events.contains("write:flint.guard:true"))

            // Healthy sibling owner still arms alongside the malformed cooling preset.
            let scheduleEnd = h.rules.now.addingTimeInterval(1_800)
            _ = try h.createOneShotSchedule(start: h.rules.now, end: scheduleEnd, tier: .easy)
            let withSibling = h.reconcile()
            XCTAssertEqual(withSibling.decision, .deny)
            XCTAssertEqual(h.guardValue, true)
            XCTAssertEqual(withSibling.allFiniteUntil, scheduleEnd)
        }
    }

    // MARK: - 4. Emergency Pass suspension releases and migrates even with unreadable sibling domain

    func testEmergencyPassSuspensionReleasesAndMigratesWithMalformedPreset() throws {
        let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
        try h.optInHardcore()
        let consent = try h.optInAllFinite()
        let cycle = try h.installNightPreset(token: Data([1]), consent: consent)
        h.registerNightSchedule(for: cycle)

        let scheduleEnd = night23.addingTimeInterval(1_800)
        _ = try h.createOneShotSchedule(start: night23, end: scheduleEnd, tier: .hardcore)
        XCTAssertEqual(h.reconcile().decision, .deny)
        XCTAssertEqual(h.guardValue, true)

        h.migrated = false
        h.legacyValue = true
        h.events = []
        let pass = h.passController(beforeRelease: {
            h.rules.defaults.set(Data("corrupt".utf8), forKey: FlintRuleStoreKey.limits.rawValue)
        })
        let preview = try pass.preview().get()
        _ = try pass.use(previewRevision: preview.revision, operationID: "ig-pass-suspended-release").get()

        XCTAssertNil(h.guardValue)
        XCTAssertNil(h.legacyValue)
        XCTAssertTrue(h.migrated)
        XCTAssertEqual(h.events.prefix(3), ["write:flint.guard:nil", "legacy", "marker"])
        XCTAssertEqual(h.reconcile().decision, .release)
        XCTAssertNil(h.guardValue)
    }

    // MARK: - 5. Valid tokens preserve authorized night and cooldown removal guard denial

    func testValidTokenActivePresetQualifiesForNightAndCooldownDenyAndRespectsAuthorization() throws {
        let validBytes = try validTokenData("instagram-valid-night")

        // (a) Valid token at 23:00 with exact retained night registration arms when authorized.
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            let consent = try h.optInAllFinite()
            let cycle = try h.installNightPreset(token: validBytes, consent: consent)
            h.registerNightSchedule(for: cycle)

            let expectedEnd = try XCTUnwrap(cycle.guardWindow?.end)
            let armed = h.reconcile()
            XCTAssertEqual(armed.decision, .deny)
            XCTAssertTrue(armed.applied)
            XCTAssertEqual(h.guardValue, true)
            XCTAssertEqual(armed.until, expectedEnd)
            XCTAssertEqual(armed.allFiniteUntil, expectedEnd)

            // Losing Screen Time authorization blocks arming a new deny.
            h.guardValue = nil
            h.authorized = false
            h.events = []
            let unauthorized = h.reconcile()
            XCTAssertEqual(unauthorized.decision, .deny)
            XCTAssertFalse(unauthorized.applied)
            XCTAssertNil(h.guardValue)
            XCTAssertTrue(h.events.isEmpty)

            // Missing night registration releases cleanly.
            h.authorized = true
            h.rules.center.held.removeValue(forKey: .init(cycle.night))
            let unregistered = h.reconcile()
            XCTAssertEqual(unregistered.decision, .release)
            XCTAssertTrue(unregistered.applied)
            XCTAssertNil(h.guardValue)
        }

        // (b) Valid token during daytime cooldown with exact retained backup or successor wake arms.
        for useSuccessorWake in [false, true] {
            let h = try InstagramGuardHarness(now: day15); defer { h.clean() }
            let consent = try h.optInAllFinite()
            let cycle = try h.installCoolingPreset(
                token: validBytes,
                consent: consent,
                includeNightCapture: false
            )
            try h.registerCooldownWake(for: cycle, useSuccessor: useSuccessorWake)

            let armed = h.reconcile()
            XCTAssertEqual(armed.decision, .deny)
            XCTAssertTrue(armed.applied)
            XCTAssertEqual(h.guardValue, true)
            XCTAssertNotNil(armed.allFiniteUntil)
        }
    }

    // MARK: - 6. Structural decode errors are distinguished from transient read failures (keep)

    func testTransientReadFailuresAndNonDecodingTokenErrorsKeepWithoutArmingOrReleasing() throws {
        enum TransientDecodeError: Error { case ioInterrupted }

        // Direct token validation distinguishes structural DecodingError from non-DecodingError failures.
        XCTAssertEqual(FlintRemovalGuardInventory.validateInstagramToken(try validTokenData()), .valid)
        for badToken in malformedTokens {
            XCTAssertEqual(FlintRemovalGuardInventory.validateInstagramToken(badToken), .malformed)
        }
        XCTAssertEqual(
            FlintRemovalGuardInventory.validateInstagramToken(try validTokenData(), decode: { _ in
                throw TransientDecodeError.ioInterrupted
            }),
            .unavailable
        )

        // independentOwners returns nil (keep) on non-DecodingError, unlike structural DecodingError.
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            let consent = try h.optInAllFinite()
            let cycle = try h.installNightPreset(token: Data([1]), consent: consent)
            let state = try h.rules.ledger.peek().get()
            let nightSchedule = DeviceActivitySchedule(
                intervalStart: DateComponents(hour: 22, minute: 30),
                intervalEnd: DateComponents(hour: 11, minute: 0),
                repeats: true
            )

            let structuralOwners = try XCTUnwrap(FlintRemovalGuardInventory.independentOwners(
                state,
                schedules: [cycle.night: nightSchedule],
                clock: h.rules.clock
            ))
            XCTAssertEqual(structuralOwners.count, 1)
            XCTAssertEqual(structuralOwners.first?.registration, .notObserved)
            XCTAssertEqual(FlintRemovalGuard.decide(owners: structuralOwners, clock: h.rules.clock), .release)

            let transientOwners = FlintRemovalGuardInventory.independentOwners(
                state,
                schedules: [cycle.night: nightSchedule],
                clock: h.rules.clock,
                decodeInstagramToken: { _ in throw TransientDecodeError.ioInterrupted }
            )
            XCTAssertNil(transientOwners)
            XCTAssertEqual(FlintRemovalGuard.decide(owners: transientOwners, clock: h.rules.clock), .keep)
        }

        // Full reconciler transient read failures must keep existing guard value (both nil and true)
        // without arming, releasing, or migrating legacy state.
        let validBytes = try validTokenData("instagram-transient-check")
        let failures: [(String, (InstagramGuardHarness, InstagramCycle) -> Void)] = [
            ("storage_not_ready", { h, _ in h.storageReadyOverride = false }),
            ("authority_contended", { h, _ in h.authorityAvailable = false }),
            ("ledger_unavailable", { h, _ in h.rules.ledgerAvailable = false }),
            ("schedule_read_nil", { h, cycle in h.rules.center.hiddenSchedules.insert(cycle.night) }),
            ("corrupt_sibling_rules", { h, _ in
                h.rules.defaults.set(Data("corrupt".utf8), forKey: FlintRuleStoreKey.limits.rawValue)
            }),
            ("corrupt_finite_preference", { h, _ in h.forceUnavailableFinitePreference = true }),
            ("recovery_gate_unavailable", { h, _ in h.forceUnavailableRecoveryGate = true })
        ]

        for priorGuard in [nil, true] as [Bool?] {
            for (label, injectFailure) in failures {
                let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
                let consent = try h.optInAllFinite()
                let cycle = try h.installNightPreset(token: validBytes, consent: consent)
                h.registerNightSchedule(for: cycle)

                h.guardValue = priorGuard
                h.legacyValue = true
                h.migrated = false
                h.events = []
                injectFailure(h, cycle)

                let report = h.reconcile()
                XCTAssertEqual(report.decision, .keep, "\(label) prior=\(String(describing: priorGuard))")
                XCTAssertFalse(report.applied, label)
                XCTAssertEqual(h.guardValue, priorGuard, label)
                XCTAssertEqual(h.legacyValue, true, label)
                XCTAssertFalse(h.migrated, label)
                XCTAssertTrue(h.events.isEmpty, label)
            }
        }
    }

    // MARK: - 7. Unknown boot / clock discontinuity keeps without arming or releasing

    func testUnknownBootAndClockDiscontinuityKeepForMalformedActivePreset() throws {
        enum TimeFault: CaseIterable { case reboot, missingBoot, monotonicRegression }

        for fault in TimeFault.allCases {
            for priorGuard in [nil, true] as [Bool?] {
                // (a) Malformed night preset with matching consent.
                do {
                    let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
                    let consent = try h.optInAllFinite()
                    let cycle = try h.installNightPreset(token: Data([1]), consent: consent)
                    h.registerNightSchedule(for: cycle)

                    switch fault {
                    case .reboot: h.rules.boot = "different-boot"
                    case .missingBoot: h.bootOverride = .some(nil)
                    case .monotonicRegression: h.rules.monotonic -= 10
                    }

                    h.guardValue = priorGuard
                    h.events = []
                    let report = h.reconcile()
                    XCTAssertEqual(report.decision, .keep, "night fault=\(fault)")
                    XCTAssertFalse(report.applied, "night fault=\(fault)")
                    XCTAssertEqual(h.guardValue, priorGuard, "night fault=\(fault)")
                    XCTAssertTrue(h.events.isEmpty, "night fault=\(fault)")
                }

                // (b) Malformed cooling preset with matching consent and retained cooldown wake.
                do {
                    let h = try InstagramGuardHarness(now: day15); defer { h.clean() }
                    let consent = try h.optInAllFinite()
                    let cycle = try h.installCoolingPreset(
                        token: Data([1]),
                        consent: consent,
                        includeNightCapture: false
                    )
                    try h.registerCooldownWake(for: cycle, useSuccessor: false)

                    switch fault {
                    case .reboot: h.rules.boot = "different-boot"
                    case .missingBoot: h.bootOverride = .some(nil)
                    case .monotonicRegression: h.rules.monotonic -= 10
                    }

                    h.guardValue = priorGuard
                    h.events = []
                    let report = h.reconcile()
                    XCTAssertEqual(report.decision, .keep, "cooldown fault=\(fault)")
                    XCTAssertFalse(report.applied, "cooldown fault=\(fault)")
                    XCTAssertEqual(h.guardValue, priorGuard, "cooldown fault=\(fault)")
                    XCTAssertTrue(h.events.isEmpty, "cooldown fault=\(fault)")
                }
            }
        }
    }

    // MARK: - 8. Absent or mismatched consent never arms or blocks healthy owners

    func testAbsentOrMismatchedConsentNeverArmsOrBlocksHealthyOwnersForMalformedPreset() throws {
        // (a) Preference absent altogether, even when cycle carries a stale capture UUID and boot changed.
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            let cycle = try h.installNightPreset(token: Data([1]), consent: UUID())
            h.registerNightSchedule(for: cycle)
            h.rules.boot = "new-boot-no-consent"

            let report = h.reconcile()
            XCTAssertEqual(report.decision, .release)
            XCTAssertTrue(report.applied)
            XCTAssertNil(h.guardValue)
        }

        // (b) Preference explicitly off.
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            try h.allFinitePreference.save(.init(enabled: false, disclosedAt: night23, disclosureVersion: 1, consentID: nil))
            let cycle = try h.installNightPreset(token: Data([1]), consent: UUID())
            h.registerNightSchedule(for: cycle)

            let report = h.reconcile()
            XCTAssertEqual(report.decision, .release)
            XCTAssertTrue(report.applied)
            XCTAssertNil(h.guardValue)
        }

        // (c) Preference enabled with a different consentID (re-consented after off/pass).
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            _ = try h.optInAllFinite()
            let staleConsent = UUID()
            let cycle = try h.installNightPreset(token: Data([1]), consent: staleConsent)
            h.registerNightSchedule(for: cycle)

            let report = h.reconcile()
            XCTAssertEqual(report.decision, .release)
            XCTAssertTrue(report.applied)
            XCTAssertNil(h.guardValue)
        }

        // (d) Absent finite consent + malformed preset + healthy Hardcore owner still arms Hardcore.
        do {
            let h = try InstagramGuardHarness(now: night23); defer { h.clean() }
            try h.optInHardcore()
            let cycle = try h.installNightPreset(token: Data([1]), consent: nil)
            h.registerNightSchedule(for: cycle)

            let scheduleEnd = night23.addingTimeInterval(1_800)
            _ = try h.createOneShotSchedule(start: night23, end: scheduleEnd, tier: .hardcore)
            let report = h.reconcile()
            XCTAssertEqual(report.decision, .deny)
            XCTAssertTrue(report.applied)
            XCTAssertEqual(h.guardValue, true)
            XCTAssertEqual(report.hardcoreUntil, scheduleEnd)
            XCTAssertNil(report.allFiniteUntil)
        }
    }
}

// MARK: - Private Synthetic Harness

private final class InstagramGuardHarness {
    enum Failure: Error { case injected }

    let rules: RuleHarness
    let store = InstagramGuardSessionStore()
    var events: [String] = []
    var guardValue: Bool?
    var legacyValue: Bool?
    var migrated = false
    var authorized = true
    var authorityAvailable = true
    var storageReadyOverride: Bool?
    var forceUnavailableRecoveryGate = false
    var forceUnavailableFinitePreference = false
    /// `nil` uses `rules.boot`; `.some(value)` overrides `bootSessionID()` (including `.some(nil)` for missing boot ID).
    var bootOverride: String??

    init(now: Date) throws {
        rules = try RuleHarness()
        rules.now = now
        store.defaults = rules.defaults
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: rules.environment))
        _ = try rules.ledger.read().get()
    }

    func clean() {
        rules.onGuardReconcile = nil
        rules.clean()
    }

    var clock: FlintClock {
        let base = rules.clock
        return .init(
            now: base.now,
            monotonic: base.monotonic,
            bootSessionID: {
                if let override = self.bootOverride { return override }
                return base.bootSessionID()
            },
            calendar: base.calendar
        )
    }

    var instant: FlintLedgerInstant { FlintLedgerInstant(clock: clock) }

    var preference: FlintRemovalGuardPreference.Store {
        .init(defaults: rules.defaults, key: FlintRemovalGuardPreference.key)
    }

    var allFinitePreference: FlintRemovalGuardPreference.Store {
        let defaults = rules.defaults
        let key = FlintRemovalGuardPreference.allActiveBlocksKey
        return .init(read: {
            if self.forceUnavailableFinitePreference { throw FlintRemovalGuardPreference.Error.unavailable }
            guard defaults.ruleReadReady else { throw FlintRemovalGuardPreference.Error.unavailable }
            guard let object = defaults.ruleObject(key) else { return nil }
            guard let data = object as? Data else { throw FlintRemovalGuardPreference.Error.unavailable }
            return data
        }, write: { data in
            if self.forceUnavailableFinitePreference { throw FlintRemovalGuardPreference.Error.unavailable }
            if defaults.usesRuleIndex {
                guard defaults.commitRuleValues([key: data]) else { throw FlintRemovalGuardPreference.Error.unavailable }
                return
            }
            defaults.set(data, forKey: key)
            guard defaults.flintSynchronize() else { throw FlintRemovalGuardPreference.Error.unavailable }
        })
    }

    var environment: FlintRemovalGuardReconciler.Environment {
        var ruleEnv = rules.environment
        ruleEnv.clock = clock
        return .init(
            clock: clock,
            withAuthority: { body in
                guard self.authorityAvailable else { return false }
                return FlintRuleStoreLock.withLock(environment: ruleEnv) { body(); return true } ?? false
            },
            recoveryGate: { sampleClock in
                self.forceUnavailableRecoveryGate
                    ? .unavailable
                    : .read(ledger: self.rules.ledger, at: .init(clock: sampleClock))
            },
            pendingPassRelease: {
                guard case let .success(state) = self.rules.ledger.peek(), state.hasValidPassRecovery else { return nil }
                return state.emergencyRecovery?.releasePending == true
            },
            storageReady: {
                self.storageReadyOverride ?? FlintSleepPair.ready(self.rules.defaults)
            },
            inventory: { sampleClock in
                FlintRemovalGuardInventory.load(environment: ruleEnv, store: self.store, clock: sampleClock)
            },
            isAuthorized: { self.authorized },
            write: { name, value in
                self.events.append("write:\(name):\(value == true ? "true" : "nil")")
                self.guardValue = value
            },
            migrationComplete: { self.migrated },
            clearLegacy: {
                self.events.append("legacy")
                self.legacyValue = nil
            },
            markMigration: {
                self.events.append("marker")
                self.migrated = true
            },
            preference: preference,
            allFinitePreference: allFinitePreference
        )
    }

    @discardableResult
    func reconcile() -> FlintRemovalGuardReconciler.Report {
        FlintRemovalGuardReconciler(environment: environment).reconcile()
    }

    func optInHardcore() throws {
        try preference.save(.init(enabled: true, disclosedAt: rules.now, disclosureVersion: 1))
    }

    @discardableResult
    func optInAllFinite() throws -> UUID {
        let settings = FlintRemovalGuardSettings(environment: environment)
        XCTAssertEqual(settings.request(scope: .allFiniteActiveBlocks, enabled: true, disclosureAccepted: true), .saved)
        return try XCTUnwrap(FlintRemovalGuardSettings.captureFinite(defaults: rules.defaults))
    }

    @discardableResult
    func installNightPreset(token: Data, consent: UUID?) throws -> InstagramCycle {
        let now = instant
        let calendar = clock.calendar()
        var cycle = InstagramCycle(token: token, now: now, calendar: calendar)
        cycle.installing = false
        cycle.retired = false
        cycle.disabled = nil
        cycle.pending = false
        cycle.needsRepair = false
        cycle.wakeUnavailable = false
        cycle.guardWindow = InstagramCycle.occurrence(now.wall, calendar: calendar)
        cycle.guardAnchor = now
        cycle.allFiniteGuard = consent
        try rules.ledger.transaction { $0.instagram = cycle }.get()
        return cycle
    }

    @discardableResult
    func installCoolingPreset(token: Data, consent: UUID?, includeNightCapture: Bool) throws -> InstagramCycle {
        let calendar = clock.calendar()
        var cycle = InstagramCycle(token: token, now: instant, calendar: calendar)
        cycle.installing = false
        cycle.retired = false
        cycle.disabled = nil
        cycle.pending = false
        cycle.needsRepair = false
        cycle.wakeUnavailable = false
        if includeNightCapture {
            cycle.guardWindow = InstagramCycle.occurrence(instant.wall, calendar: calendar)
            cycle.guardAnchor = instant
            cycle.allFiniteGuard = consent
        }
        let spentMeter = cycle.meter
        let spentEvent = cycle.event
        rules.advance(300) // 5-minute usage threshold reached
        cycle.advance(instant, calendar: calendar, activity: spentMeter, threshold: spentEvent)
        XCTAssertTrue(cycle.cooling)
        cycle.cooldownGuard = consent
        cycle.wakeUnavailable = false
        try rules.ledger.transaction { $0.instagram = cycle }.get()
        return cycle
    }

    func registerNightSchedule(for cycle: InstagramCycle) {
        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 22, minute: 30),
            intervalEnd: DateComponents(hour: 11, minute: 0),
            repeats: true
        )
        rules.center.held[.init(cycle.night)] = .init(name: cycle.night, schedule: schedule)
    }

    func registerCooldownWake(for cycle: InstagramCycle, useSuccessor: Bool) throws {
        let calendar = clock.calendar()
        let registration = InstagramRegistration(cycle, calendar: calendar)
        let monitor: InstagramRegistration.Monitor
        if useSuccessor {
            XCTAssertTrue(registration.successorWakes)
            monitor = try XCTUnwrap(registration.meters.first)
        } else {
            monitor = try XCTUnwrap(registration.backup)
        }
        let interval = try XCTUnwrap(monitor.interval)
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents(fields, from: interval.start),
            intervalEnd: calendar.dateComponents(fields, from: interval.end),
            repeats: false
        )
        rules.center.held[.init(monitor.name)] = .init(name: monitor.name, schedule: schedule)
    }

    func createOneShotSchedule(start: Date, end: Date, tier: BreakLevel) throws -> FlintScheduleRule {
        var rule = rules.schedule(tier: tier)
        rule.id = "healthy-\(UUID().uuidString.prefix(8))"
        rule.oneShot = .init(start: start, end: end)
        var ruleEnv = rules.environment
        ruleEnv.clock = clock
        ruleEnv.recoveryGate = { .read(ledger: self.rules.ledger, at: self.instant) }
        ruleEnv.reconcileRemovalGuard = { _ = self.reconcile() }
        let arbiter = FlintRuleArbiter(environment: ruleEnv)
        let result = arbiter.upsert(rule)
        if case let .confirmationRequired(ticket, _) = result {
            XCTAssertEqual(arbiter.upsert(rule, confirmation: ticket), .applied)
        } else {
            XCTAssertEqual(result, .applied)
        }
        return try XCTUnwrap(rules.load(FlintScheduleRule.self).first { $0.id == rule.id })
    }

    func passController(beforeRelease: @escaping () -> Void = {}) -> FlintEmergencyPassController {
        FlintEmergencyPassController(environment: .init(
            ledger: { self.rules.ledger },
            clock: clock,
            scope: { state, now in
                try FlintEmergencyPassScope.load(
                    state: state,
                    at: now,
                    defaults: self.rules.defaults,
                    calendar: self.clock.calendar()
                )
            },
            registerCarrier: { _, _, _ in },
            stopCarrier: { _ in },
            terminate: { _, _ in },
            release: { _ in
                XCTAssertTrue(FlintPassRecoveryGate.read(ledger: self.rules.ledger, at: self.instant).isRecovering)
                beforeRelease()
                let report = self.reconcile()
                guard report.applied && report.migrated && report.offFinalized else { throw Failure.injected }
            },
            resume: { _, _ in
                let report = self.reconcile()
                guard report.offFinalized else { throw Failure.injected }
            },
            emit: { _ in }
        ))
    }
}

private final class InstagramGuardSessionStore: FlintSessionStateStoring {
    var defaults: UserDefaults?
    var session: FlintActiveSession?
    var selection: FamilyActivitySelection?

    func loadActiveSession() -> FlintActiveSession? { session }
    func hasActiveSessionRecord() -> Bool { session != nil }
    func saveActiveSession(_ session: FlintActiveSession) { self.session = session }
    func clearActiveSession() { session = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) { self.selection = selection }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { selection }
    func clearSessionSelection() { selection = nil }
}
