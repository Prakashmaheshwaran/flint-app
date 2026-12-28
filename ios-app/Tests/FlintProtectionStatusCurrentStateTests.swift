import XCTest
import FamilyControls
@testable import FlintCore

final class FlintProtectionStatusCurrentStateTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    private func fixture() throws -> (UserDefaults, FlintGroupStore) {
        let suite = "FlintProtectionStatusCurrentStateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        // Known-empty sibling domains are explicit; missing established rule state is now
        // unavailable (R-22), and this fixture exercises a healthy complete installation.
        XCTAssertTrue(store.saveLimits([]))
        XCTAssertTrue(FlintOpenLimitRule.saveAll([], to: defaults))
        XCTAssertTrue(store.saveRules([.init(id: "schedule", name: "Work", schedule: .init(startHour: 9, endHour: 17))]))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (defaults, store)
    }

    private func environment(store: FlintGroupStore? = nil) -> FlintProtectionStatus.ObservationEnvironment {
        .init(authorized: { true }, registeredActivities: { ["flint.rule.schedule"] },
              clock: .init(now: { self.now }, monotonic: { 100 }, bootSessionID: { "fixture-boot" },
                           calendar: { self.calendar }),
              loadActiveSession: { store?.loadActiveSession() },
              hasActiveSessionRecord: { store?.loadActiveSession() != nil },
              loadArmingHealth: { store?.loadArmingHealth() ?? .init() },
              loadLedgerState: {
                  // These fixtures model positively decoded pre-generation records.
                  var state = FlintLedgerState(initializedAt: self.now)
                  state.version = 2; state.sessionAuthority = nil; state.sessionAuthorityVersion = nil
                  state.pass = self.pass
                  return state
              })
    }

    private var observations: [String: FlintProtectionStatus.RuleObservation] {
        ["schedule": .init(armed: true, observed: true)]
    }

    private var pass: FlintLedgerState.Pass {
        var value = FlintLedgerState.Pass()
        value.usage = .neverUsed
        return value
    }

    func testCoverageUsesOneObservationAndNeverReadsAPickerWithoutAnActiveSession() throws {
        let (defaults, _) = try fixture()
        var env = environment()
        let fetch = env.loadLedgerState
        var reads = 0
        env.loadLedgerState = {
            reads += 1
            return fetch()
        }
        let observed = FlintProtectionStatus.currentCoverage(now: now, defaults: defaults, environment: env) { _ in
            XCTFail("No session selection is needed")
            return nil
        }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(observed.schedules.map(\.id), ["schedule"])
        XCTAssertEqual(observed.protection.rules.map(\.id), ["schedule"])
        XCTAssertTrue(observed.unavailableSources.isEmpty)
        XCTAssertNotNil(observed.pickedSelectionsIfAvailable())
    }

    func testCoverageReportsEachMissingDomainWithoutReturningAnEmptyInventory() throws {
        let (defaults, _) = try fixture()
        defaults.set(Data([1, 2]), forKey: "flint.limits")
        defaults.set(Data([1, 2]), forKey: "flint.openLimit.rules")
        let missing = FlintProtectionStatus.currentCoverage(now: now, defaults: defaults, environment: environment()) { _ in nil }
        XCTAssertTrue(missing.protection.recordUnreadable)
        XCTAssertEqual(missing.unavailableSources, [.timeLimits, .openLimits])
        XCTAssertNil(missing.pickedSelectionsIfAvailable())
        let lost = FlintProtectionStatus.currentCoverage(now: now, defaults: nil, environment: environment()) { _ in nil }
        XCTAssertEqual(lost.unavailableSources, [.protection])
        XCTAssertNil(lost.pickedSelectionsIfAvailable())
    }

    func testScheduleWithoutManualSessionHasNoApplicableDurationAnchorAndPublishesProtected() throws {
        let (defaults, _) = try fixture()
        let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults,
            ledgerPass: pass, ruleObservations: observations, quotaCalendar: calendar, environment: environment())
        XCTAssertNil(inputs.timeIntegrity)
        XCTAssertFalse(inputs.timeIntegrityApplies)
        XCTAssertEqual(FlintProtectionStatusBuilder.make(inputs).state, .protected)
        let snapshot = FlintProtectionStatus.publishFromCurrentState(now: now, defaults: defaults,
            ledgerPass: pass, ruleObservations: observations, quotaCalendar: calendar, writer: .monitor,
            environment: environment(), effects: .init(reloadTimelines: { _ in }, postDarwinNotification: { _ in }))
        XCTAssertEqual(snapshot.state, .protected)
        XCTAssertEqual(snapshot.headline?.id, "schedule")
        XCTAssertEqual(snapshot.writer, "monitor")
        XCTAssertEqual(FlintProtectionStatus.load(now: now, from: defaults), snapshot)
    }

    func testAForwardWallJumpKeepsTheSessionLiveWithItsLogicalEndPC54() throws {
        let (defaults, store) = try fixture()
        // One minute of real time has passed (monotonic 40 → 100); the wall clock reads 30
        // minutes later, so the recorded wall end already looks past.
        store.saveActiveSession(.init(id: "live", name: "Focus", startedAt: now.addingTimeInterval(-1860),
            endsAt: now.addingTimeInterval(-60), breakLevel: .hardcore, monitorName: "flint.session.live",
            monotonicStart: 40, bootSessionID: "fixture-boot", plannedDuration: 1800))
        let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults,
            ledgerPass: pass, ruleObservations: observations, quotaCalendar: calendar, environment: environment(store: store))
        XCTAssertEqual(try XCTUnwrap(inputs.activeSession?.logicalEnd).timeIntervalSince(now), 1740, accuracy: 1)
        XCTAssertTrue(inputs.timeIntegrityApplies, "a live session's clock verdict applies")
        let snapshot = FlintProtectionStatusBuilder.make(inputs)
        XCTAssertTrue(snapshot.degradedReasons.contains("registration_failed"),
                      "treated as running (here without a registration), not as over")
    }

    func testExpiredSessionDoesNotMakeScheduleTimeUncertain() throws {
        let (defaults, store) = try fixture()
        store.saveActiveSession(.init(id: "old", name: "Old", startedAt: now.addingTimeInterval(-120),
            endsAt: now.addingTimeInterval(-60), breakLevel: .harder, monitorName: "old-monitor"))
        let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults,
            ledgerPass: pass, ruleObservations: observations, quotaCalendar: calendar, environment: environment(store: store))
        let snapshot = FlintProtectionStatusBuilder.make(inputs)
        XCTAssertEqual(inputs.activeSession?.session.id, "old")
        XCTAssertFalse(inputs.timeIntegrityApplies)
        XCTAssertEqual(snapshot.state, .protected)
        XCTAssertNil(snapshot.session)
        XCTAssertEqual(snapshot.causes.map(\.id), ["schedule"])
        XCTAssertFalse(snapshot.degradedReasons.contains("time_uncertain"))
    }

    func testPublicGroupStoreLiveSessionRecordBridgesToCurrentInputs() throws {
        let (defaults, store) = try fixture()
        store.saveActiveSession(.init(id: "live", name: "Live", startedAt: now.addingTimeInterval(-60),
            endsAt: now.addingTimeInterval(600), breakLevel: .harder, monitorName: "live-monitor"))
        let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults,
            ledgerPass: pass, ruleObservations: observations, quotaCalendar: calendar, environment: environment(store: store))
        XCTAssertEqual(inputs.activeSession?.session.id, "live")
        XCTAssertTrue(inputs.timeIntegrityApplies)
    }

    func testRecentOrFutureRecordedClockAnomalyDegradesButOldDiagnosticDoesNot() throws {
        let (defaults, _) = try fixture()
        for age in [-60.0, 60.0, 3600.0] {
            let data = try JSONSerialization.data(withJSONObject: ["lastTimeAnomaly": [
                "kind": "wallAhead", "seconds": 30, "sessionID": "old",
                "detectedAt": now.addingTimeInterval(-age).timeIntervalSinceReferenceDate
            ]])
            let health = try JSONDecoder().decode(FlintSessionHealth.self, from: data)
            health.save(to: defaults)
            let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults,
                ledgerPass: pass, ruleObservations: observations, quotaCalendar: calendar, environment: environment())
            let result = FlintProtectionStatusBuilder.make(inputs)
            XCTAssertEqual(result.state, age < 300 ? .degraded : .protected)
            XCTAssertEqual(result.degradedReasons.contains("time_uncertain"), age < 300)
        }
    }

    func testMissingDefaultsIsUnavailableAndDoesNotPublishEffects() {
        let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: nil, ledgerPass: pass,
            ruleObservations: observations, quotaCalendar: calendar, environment: environment())
        XCTAssertEqual(FlintProtectionStatusBuilder.make(inputs).state, .unavailable)
        var calls = 0
        let result = FlintProtectionStatus.publishFromCurrentState(now: now, defaults: nil, ledgerPass: pass,
            quotaCalendar: calendar, environment: environment(),
            effects: .init(reloadTimelines: { _ in calls += 1 }, postDarwinNotification: { _ in calls += 1 }))
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertEqual(calls, 0)
    }

    func testPublicSessionPresenceSeamPreservesUnreadableRatherThanNoSession() throws {
        let (defaults, _) = try fixture()
        var source = environment()
        source.hasActiveSessionRecord = { true }
        let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults, ledgerPass: pass,
            ruleObservations: observations, quotaCalendar: calendar, environment: source)
        XCTAssertTrue(inputs.recordUnreadable)
        XCTAssertEqual(FlintProtectionStatusBuilder.make(inputs).state, .unavailable)
    }

    func testTypedRuleLoadersPreserveCorruptionAsUnavailable() throws {
        for key in ["flint.rules", "flint.limits", "flint.openLimit.rules"] {
            let (defaults, _) = try fixture()
            let corrupt = Data("corrupt-fixture".utf8)
            if key == "flint.rules" { try defaults.replacePairField("rules", with: corrupt) }
            else { defaults.set(corrupt, forKey: key) }
            let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults, ledgerPass: pass,
                ruleObservations: observations, quotaCalendar: calendar, environment: environment())
            XCTAssertTrue(inputs.recordUnreadable)
            XCTAssertEqual(FlintProtectionStatusBuilder.make(inputs).state, .unavailable)
        }
    }

    func testNativeSessionOriginIsProjectedWithoutOwnerIdentity() throws {
        let (defaults, store) = try fixture()
        store.saveActiveSession(.init(id: "live", name: "Live", startedAt: now.addingTimeInterval(-60),
            endsAt: now.addingTimeInterval(600), breakLevel: .harder, monitorName: "live-monitor",
            monotonicStart: 40, bootSessionID: "fixture-boot", contractVersion: 1,
            origin: "focus_filter", ownerID: "private-owner-sentinel"))
        let inputs = FlintProtectionStatus.currentInputs(now: now, defaults: defaults, ledgerPass: pass,
            ruleObservations: observations, sessionArmed: true, quotaCalendar: calendar, environment: environment(store: store))
        let result = FlintProtectionStatusBuilder.make(inputs)
        XCTAssertEqual(result.session?.origin, .focusFilter)
        let data = try JSONEncoder().encode(result)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-owner-sentinel"))
    }

    func testAuthorizationResolutionDistinguishesExtensionNotDeterminedWhilePreservingDenied() {
        typealias Env = FlintProtectionStatus.ObservationEnvironment
        // Host app: both .denied and .notDetermined report known absence of authorization.
        XCTAssertEqual(Env.resolveAuthorization(.approved, isExtension: false), true)
        XCTAssertEqual(Env.resolveAuthorization(.denied, isExtension: false), false)
        XCTAssertEqual(Env.resolveAuthorization(.notDetermined, isExtension: false), false)

        // App extensions: .denied stays known permission loss (false), while .notDetermined is
        // unreadable (nil) because extensions can observe .notDetermined before XPC hydration.
        XCTAssertEqual(Env.resolveAuthorization(.approved, isExtension: true), true)
        XCTAssertEqual(Env.resolveAuthorization(.denied, isExtension: true), false)
        XCTAssertNil(Env.resolveAuthorization(.notDetermined, isExtension: true))

        if #available(iOS 26.4, *) {
            XCTAssertEqual(Env.resolveAuthorization(.approvedWithDataAccess, isExtension: false), true)
            XCTAssertEqual(Env.resolveAuthorization(.approvedWithDataAccess, isExtension: true), true)
        }
    }
}

extension FlintProtectionStatusCurrentStateTests {
    func testElapsedDelayedBlockNeedsConfirmedClearBeforePublishingHealthyCoverage() throws {
        let (defaults, _) = try fixture()
        var env = environment()
        var state = try XCTUnwrap(env.loadLedgerState())
        var block = FlintDelayedBlock(scopeName: "Reading", selectionData: Data(),
            graceMinutes: 0, blockMinutes: 1,
            now: .init(wall: now.addingTimeInterval(-60), monotonic: 40, bootID: "fixture-boot"),
            calendar: calendar)
        env.loadLedgerState = { state }
        func read() -> FlintProtectionStatus.CoverageInputs {
            FlintProtectionStatus.currentCoverage(now: now, defaults: defaults, environment: env) { _ in nil }
        }
        state.delayedBlock = block
        XCTAssertEqual(read().unavailableSources, [.delayedBlock])
        XCTAssertTrue(read().protection.recordUnreadable)
        block.advance(at: .init(clock: env.clock), calendar: calendar)
        state.delayedBlock = block
        XCTAssertEqual(read().unavailableSources, [.delayedBlock])
        state.delayedBlock?.needsRepair = false
        XCTAssertTrue(read().unavailableSources.isEmpty)
    }
}
