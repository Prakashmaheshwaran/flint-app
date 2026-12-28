import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// Direct synthetic regressions for shared protection status projection of the Instagram preset:
/// malformed saved token decoding, unavailable cooldown wake, healthy sibling preservation,
/// valid nighttime coverage, and independent Emergency Pass reporting.
final class FlintProtectionStatusInstagramPresetTests: XCTestCase {
    private let daytime = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!
    private let nighttime = ISO8601DateFormatter().date(from: "2026-10-28T22:45:00Z")!

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    private func fixture(includeSchedule: Bool = true,
                         scheduleApp: ApplicationToken? = nil) throws -> (UserDefaults, FlintGroupStore, String?) {
        let suite = "FlintProtectionStatusInstagramPresetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        XCTAssertTrue(store.saveLimits([]))
        XCTAssertTrue(FlintOpenLimitRule.saveAll([], to: defaults))
        var scheduleMonitor: String?
        if includeSchedule {
            var selection = FamilyActivitySelection()
            if let scheduleApp { selection.applicationTokens = [scheduleApp] }
            let rule = FlintScheduleRule(
                id: "schedule",
                name: "Work",
                schedule: .init(startHour: 0, endHour: 23),
                selection: selection,
                protection: .init(timeZoneID: "UTC")
            )
            scheduleMonitor = rule.monitorName
            XCTAssertTrue(store.saveRules([rule]))
        } else {
            XCTAssertTrue(store.saveRules([]))
        }
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (defaults, store, scheduleMonitor)
    }

    private func instant(at date: Date, monotonic: TimeInterval = 1_000) -> FlintLedgerInstant {
        .init(wall: date, monotonic: monotonic, bootID: "fixture-boot")
    }

    private func encodedToken(_ sentinel: String) throws -> (ApplicationToken, Data) {
        let token: ApplicationToken = try fictionalRuleToken(sentinel)
        return (token, try JSONEncoder().encode(token))
    }

    private func activePreset(token: Data, at date: Date) -> InstagramCycle {
        var cycle = InstagramCycle(token: token, now: instant(at: date), calendar: calendar)
        cycle.installing = false
        cycle.pending = false
        cycle.needsRepair = false
        cycle.wakeUnavailable = false
        return cycle
    }

    private func baseLedgerState(at date: Date, instagram: InstagramCycle?) -> FlintLedgerState {
        var state = FlintLedgerState(initializedAt: date)
        state.version = 2
        state.sessionAuthority = nil
        state.sessionAuthorityVersion = nil
        state.pass.usage = .neverUsed
        state.instagram = instagram
        return state
    }

    private func environment(
        now: Date,
        store: FlintGroupStore,
        activities: Set<String>,
        state: FlintLedgerState
    ) -> FlintProtectionStatus.ObservationEnvironment {
        .init(
            authorized: { true },
            registeredActivities: { activities },
            clock: .init(
                now: { now },
                monotonic: { 1_000 },
                bootSessionID: { "fixture-boot" },
                calendar: { self.calendar }
            ),
            loadActiveSession: { store.loadActiveSession() },
            hasActiveSessionRecord: { store.loadActiveSession() != nil },
            loadArmingHealth: { store.loadArmingHealth() },
            loadLedgerState: { state }
        )
    }

    private func markScheduleArmed(in store: FlintGroupStore, monitorName: String, at date: Date) {
        var health = store.loadArmingHealth()
        health.domains["schedules"] = .init(
            enabled: 1,
            attempted: 1,
            armed: 1,
            failures: [],
            updatedAt: date,
            observedActivities: [monitorName]
        )
        store.saveArmingHealth(health)
    }

    // MARK: - 1. Malformed selection degrades preset while preserving healthy siblings, coverage, and Emergency Pass

    func testMalformedSelectionDegradesPresetWithoutClaimingEnforcementAndPreservesHealthySiblingsAndPass() throws {
        let (siblingApp, _) = try encodedToken("healthy-sibling-app")
        let siblingKey = FlintProtectionStatus.targetKey(for: siblingApp)
        let (defaults, store, scheduleMonitor) = try fixture(includeSchedule: true, scheduleApp: siblingApp)
        let monitorName = try XCTUnwrap(scheduleMonitor)

        for now in [daytime, nighttime] {
            markScheduleArmed(in: store, monitorName: monitorName, at: now)
            for badToken in [Data([1]), Data(), Data("{}".utf8)] {
                let cycle = activePreset(token: badToken, at: now)
                let required = InstagramRegistration(cycle, calendar: calendar, now: now).required
                let activities = required.union([monitorName])
                let state = baseLedgerState(at: now, instagram: cycle)
                let env = environment(now: now, store: store, activities: activities, state: state)

                let coverage = FlintProtectionStatus.currentCoverage(
                    now: now,
                    defaults: defaults,
                    environment: env
                ) { _ in nil }
                let snapshot = FlintProtectionStatusBuilder.make(coverage.protection)

                // Rule-level unavailability degrades status without wiping healthy siblings or coverage.
                XCTAssertFalse(coverage.protection.recordUnreadable)
                XCTAssertTrue(coverage.unavailableSources.isEmpty)
                XCTAssertEqual(snapshot.state, .degraded)
                XCTAssertEqual(snapshot.degradedReasons, ["state_unavailable"])

                let presetRule = try XCTUnwrap(coverage.protection.rules.first { $0.id == InstagramCycle.ruleID })
                XCTAssertFalse(presetRule.available)
                XCTAssertNil(presetRule.thresholdReached)

                let presetCause = try XCTUnwrap(snapshot.causes.first { $0.id == InstagramCycle.ruleID })
                XCTAssertFalse(presetCause.enforcing, "Malformed preset must never claim enforcement")

                let siblingCause = try XCTUnwrap(snapshot.causes.first { $0.id == "schedule" })
                XCTAssertTrue(siblingCause.enforcing)
                XCTAssertEqual(snapshot.headline?.id, "schedule")

                // Scopes preserve healthy sibling coverage without blanket loss.
                let scopes = FlintProtectionStatus.coverageScopes(for: coverage)
                XCTAssertEqual(scopes["schedule"], .only([siblingKey]))
                XCTAssertEqual(scopes[InstagramCycle.ruleID], .unknown)
                XCTAssertEqual(coverage.selectionHint(for: siblingCause), .chosen(items: 1, includesCategories: false))
                XCTAssertEqual(coverage.selectionHint(for: presetCause), .unknown)
                XCTAssertNil(coverage.pickedSelectionsIfAvailable())

                let siblingContributors = FlintProtectionStatus.contributors(
                    for: siblingKey,
                    inputs: coverage.protection,
                    coverageByCauseID: scopes
                )
                XCTAssertEqual(siblingContributors.causes.map(\.id), ["schedule"])
                XCTAssertTrue(siblingContributors.causes.first?.enforcing == true)
                XCTAssertTrue(siblingContributors.coverageUncertain)

                // Separate Emergency Pass remains available.
                XCTAssertEqual(snapshot.pass.eligibility, .available)

                // Shared snapshot exposes no token/selection/target key data.
                let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
                XCTAssertFalse(encoded.contains(siblingKey))
                XCTAssertFalse(encoded.contains("instagramTarget"))
                XCTAssertFalse(encoded.contains("presetSelection"))
            }
        }
    }

    // MARK: - 2. Malformed selection alone and separate Emergency Pass states (available, suspended, coolingDown)

    func testMalformedSelectionAloneNeverClaimsProtectedAndKeepsEmergencyPassStatesSeparate() throws {
        let (defaults, store, _) = try fixture(includeSchedule: false)
        let cycle = activePreset(token: Data([1]), at: nighttime)
        let required = InstagramRegistration(cycle, calendar: calendar, now: nighttime).required

        // (a) Unspent pass: degraded, non-enforcing, pass remains available.
        let availableState = baseLedgerState(at: nighttime, instagram: cycle)
        let availableInputs = FlintProtectionStatus.currentInputs(
            now: nighttime,
            defaults: defaults,
            quotaCalendar: calendar,
            environment: environment(now: nighttime, store: store, activities: required, state: availableState)
        )
        let availableSnapshot = FlintProtectionStatusBuilder.make(availableInputs)
        XCTAssertEqual(availableSnapshot.state, .degraded)
        XCTAssertNil(availableSnapshot.headline)
        XCTAssertEqual(availableSnapshot.degradedReasons, ["state_unavailable"])
        XCTAssertEqual(availableSnapshot.causes.first { $0.id == InstagramCycle.ruleID }?.enforcing, false)
        XCTAssertEqual(availableSnapshot.pass.eligibility, .available)

        // (b) Active Emergency Pass recovery: remains suspended with recoveryUntil intact.
        var suspendedState = availableState
        let acceptedAt = instant(at: nighttime.addingTimeInterval(-600), monotonic: 400)
        let window = try XCTUnwrap(InstagramCycle.occurrence(acceptedAt.wall, calendar: calendar))
        let commitment = FlintPassCommitment(
            id: InstagramCycle.ruleID,
            name: "Instagram preset",
            kind: .instagram,
            naturalStart: window.start,
            naturalEnd: window.end,
            storeName: InstagramCycle.nightStore,
            activityName: cycle.night,
            wasEnforcing: true,
            tier: .hardcore
        )
        let scope = FlintPassScope(
            revision: "rev-ig-malformed",
            sessions: [],
            rules: [commitment],
            stores: [InstagramCycle.nightStore, InstagramCycle.cycleStore]
        )
        var recovery = FlintPassRecovery(
            operationID: "op-ig-malformed",
            at: acceptedAt,
            scope: scope,
            carrierName: FlintEmergencyPassController.carrierPrefix + "ig"
        )
        recovery.releasePending = false
        recovery.eventPending = false
        suspendedState.pass.usage = .used
        suspendedState.pass.lastOperationID = recovery.operationID
        suspendedState.pass.checkpoint = acceptedAt
        suspendedState.pass.recoveryRemaining = FlintProtectionConstants.passRecovery
        suspendedState.pass.cooldownRemaining = FlintProtectionConstants.passPeriod
        suspendedState.emergencyRecovery = recovery
        suspendedState.passLimitThresholds = [:]
        suspendedState.passSuppressedFocusOwners = []

        let suspendedInputs = FlintProtectionStatus.currentInputs(
            now: nighttime,
            defaults: defaults,
            quotaCalendar: calendar,
            environment: environment(now: nighttime, store: store, activities: required, state: suspendedState)
        )
        let suspendedSnapshot = FlintProtectionStatusBuilder.make(suspendedInputs)
        XCTAssertEqual(suspendedSnapshot.state, .suspended)
        XCTAssertEqual(suspendedSnapshot.pass.eligibility, .coolingDown)
        XCTAssertNotNil(suspendedSnapshot.pass.recoveryUntil)
        XCTAssertEqual(suspendedSnapshot.causes.first { $0.id == InstagramCycle.ruleID }?.enforcing, false)

        // (c) Pass expired & resume settled: degraded preset, pass shows coolingDown with nextAvailableAt.
        var cooledState = suspendedState
        cooledState.pass.recoveryRemaining = 0
        cooledState.emergencyRecovery?.resumePending = false
        let cooledInputs = FlintProtectionStatus.currentInputs(
            now: nighttime,
            defaults: defaults,
            quotaCalendar: calendar,
            environment: environment(now: nighttime, store: store, activities: required, state: cooledState)
        )
        let cooledSnapshot = FlintProtectionStatusBuilder.make(cooledInputs)
        XCTAssertEqual(cooledSnapshot.state, .degraded)
        XCTAssertEqual(cooledSnapshot.degradedReasons, ["state_unavailable"])
        XCTAssertEqual(cooledSnapshot.pass.eligibility, .coolingDown)
        XCTAssertNil(cooledSnapshot.pass.recoveryUntil)
        XCTAssertNotNil(cooledSnapshot.pass.nextAvailableAt)
    }

    // MARK: - 3. Unavailable cooldown wake degrades preset without losing sibling or target coverage

    func testUnavailableCooldownWakeDegradesPresetWithoutClaimingEnforcementAndPreservesSiblingsAndCoverage() throws {
        let (siblingApp, _) = try encodedToken("healthy-sibling-wake")
        let (instagramApp, instagramBytes) = try encodedToken("instagram-wake-app")
        let siblingKey = FlintProtectionStatus.targetKey(for: siblingApp)
        let instagramKey = FlintProtectionStatus.targetKey(for: instagramApp)
        let (defaults, store, scheduleMonitor) = try fixture(includeSchedule: true, scheduleApp: siblingApp)
        let monitorName = try XCTUnwrap(scheduleMonitor)

        // Start a daytime cooldown at 15:05 UTC, then mark wakeUnavailable while other flags look healthy.
        let triggerTime = daytime.addingTimeInterval(300)
        markScheduleArmed(in: store, monitorName: monitorName, at: triggerTime)
        var cycle = activePreset(token: instagramBytes, at: daytime)
        let spentMeter = cycle.meter
        let spentEvent = cycle.event
        cycle.advance(instant(at: triggerTime, monotonic: 1_300), calendar: calendar,
                      activity: spentMeter, threshold: spentEvent)
        XCTAssertTrue(cycle.cooling)
        cycle.wakeUnavailable = true
        cycle.needsRepair = false
        cycle.pending = false

        let required = InstagramRegistration(cycle, calendar: calendar, now: triggerTime).required
        let activities = required.union([monitorName])
        let state = baseLedgerState(at: triggerTime, instagram: cycle)
        var env = environment(now: triggerTime, store: store, activities: activities, state: state)
        env.clock = .init(
            now: { triggerTime },
            monotonic: { 1_300 },
            bootSessionID: { "fixture-boot" },
            calendar: { self.calendar }
        )

        let coverage = FlintProtectionStatus.currentCoverage(
            now: triggerTime,
            defaults: defaults,
            environment: env
        ) { _ in nil }
        let snapshot = FlintProtectionStatusBuilder.make(coverage.protection)

        let presetRule = try XCTUnwrap(coverage.protection.rules.first { $0.id == InstagramCycle.ruleID })
        XCTAssertTrue(presetRule.available)
        XCTAssertFalse(presetRule.armed, "wakeUnavailable must mark the preset disarmed")
        XCTAssertTrue(presetRule.observed)

        XCTAssertEqual(snapshot.state, .degraded)
        XCTAssertEqual(snapshot.degradedReasons, ["registration_failed"])

        let presetCause = try XCTUnwrap(snapshot.causes.first { $0.id == InstagramCycle.ruleID })
        XCTAssertFalse(presetCause.enforcing, "Lifted cooldown with wakeUnavailable must not claim enforcing")

        let siblingCause = try XCTUnwrap(snapshot.causes.first { $0.id == "schedule" })
        XCTAssertTrue(siblingCause.enforcing)
        XCTAssertEqual(snapshot.headline?.id, "schedule")

        // Valid preset token still keeps exact target coverage alongside healthy sibling.
        let scopes = FlintProtectionStatus.coverageScopes(for: coverage)
        XCTAssertEqual(scopes["schedule"], .only([siblingKey]))
        XCTAssertEqual(scopes[InstagramCycle.ruleID], .only([instagramKey]))
        XCTAssertEqual(coverage.selectionHint(for: presetCause), .chosen(items: 1, includesCategories: false))
        XCTAssertEqual(snapshot.pass.eligibility, .available)
    }

    // MARK: - 4. Valid nighttime preset preserves protected enforcing status and exact coverage

    func testValidNighttimePresetPreservesProtectedEnforcingStatusAndExactCoverage() throws {
        let (instagramApp, instagramBytes) = try encodedToken("instagram-night-app")
        let instagramKey = FlintProtectionStatus.targetKey(for: instagramApp)
        let (defaults, store, _) = try fixture(includeSchedule: false)

        let cycle = activePreset(token: instagramBytes, at: nighttime)
        let required = InstagramRegistration(cycle, calendar: calendar, now: nighttime).required
        let state = baseLedgerState(at: nighttime, instagram: cycle)
        let env = environment(now: nighttime, store: store, activities: required, state: state)

        let coverage = FlintProtectionStatus.currentCoverage(
            now: nighttime,
            defaults: defaults,
            environment: env
        ) { _ in nil }
        let snapshot = FlintProtectionStatusBuilder.make(coverage.protection)

        XCTAssertEqual(snapshot.state, .protected)
        XCTAssertTrue(snapshot.degradedReasons.isEmpty)
        XCTAssertEqual(snapshot.headline?.id, InstagramCycle.ruleID)

        let presetCause = try XCTUnwrap(snapshot.causes.first { $0.id == InstagramCycle.ruleID })
        XCTAssertTrue(presetCause.enforcing)
        XCTAssertEqual(presetCause.end, InstagramCycle.occurrence(nighttime, calendar: calendar)?.end)

        let scopes = FlintProtectionStatus.coverageScopes(for: coverage)
        XCTAssertEqual(scopes[InstagramCycle.ruleID], .only([instagramKey]))
        XCTAssertEqual(coverage.selectionHint(for: presetCause), .chosen(items: 1, includesCategories: false))

        let picked = try XCTUnwrap(coverage.pickedSelectionsIfAvailable())
        XCTAssertTrue(picked.contains { $0.applicationTokens == [instagramApp] })

        let contributors = FlintProtectionStatus.contributors(
            for: instagramKey,
            inputs: coverage.protection,
            coverageByCauseID: scopes
        )
        XCTAssertEqual(contributors.state, .protected)
        XCTAssertEqual(contributors.causes.map(\.id), [InstagramCycle.ruleID])
        XCTAssertFalse(contributors.coverageUncertain)
        XCTAssertEqual(snapshot.pass.eligibility, .available)

        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(encoded.contains(instagramKey))
    }

    // MARK: - 5. Inactive (disabled / retired / installing) malformed preset does not degrade healthy siblings

    func testInactiveMalformedPresetDoesNotDegradeHealthySiblings() throws {
        let (siblingApp, _) = try encodedToken("sibling-inactive-preset")
        let (defaults, store, scheduleMonitor) = try fixture(includeSchedule: true, scheduleApp: siblingApp)
        let monitorName = try XCTUnwrap(scheduleMonitor)
        markScheduleArmed(in: store, monitorName: monitorName, at: daytime)

        let variants: [(String, (inout InstagramCycle) -> Void)] = [
            ("disabled", { $0.disabled = true }),
            ("retired", { $0.retired = true }),
            ("installing", { $0.installing = true })
        ]

        for (label, mutate) in variants {
            var cycle = activePreset(token: Data([1]), at: daytime)
            mutate(&cycle)
            let state = baseLedgerState(at: daytime, instagram: cycle)
            let env = environment(now: daytime, store: store, activities: [monitorName], state: state)
            let coverage = FlintProtectionStatus.currentCoverage(
                now: daytime,
                defaults: defaults,
                environment: env
            ) { _ in nil }
            let snapshot = FlintProtectionStatusBuilder.make(coverage.protection)

            XCTAssertEqual(snapshot.state, .protected, label)
            XCTAssertTrue(snapshot.degradedReasons.isEmpty, label)
            XCTAssertEqual(snapshot.headline?.id, "schedule", label)
            XCTAssertFalse(snapshot.causes.contains { $0.id == InstagramCycle.ruleID }, label)
            XCTAssertNotNil(coverage.pickedSelectionsIfAvailable(), label)
        }
    }
}
