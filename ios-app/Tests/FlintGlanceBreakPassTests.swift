import XCTest
import SwiftUI
import UIKit
@testable import FlintCore
@testable import Flint

/// Acceptance tests for foqos#667 (LA-BP-01..LA-BP-10): opt-in, local-only Live Activity
/// and Dynamic Island countdowns for active 5-minute ordinary breaks and 60-minute
/// Emergency Pass recovery.
final class FlintGlanceBreakPassTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private var emptyHistory: FlintGlanceInput.History {
        .init(availability: .empty, seconds: nil, inProgress: false, readAt: now)
    }

    private func makeSession(id: String = "sess-1", name: String = "Secret Deep Work",
                             tier: String = "Harder", armed: Bool = true,
                             startedOffset: TimeInterval = -600,
                             endsOffset: TimeInterval = 1800,
                             phase: FlintGlanceInput.Session.Phase? = nil,
                             phaseEndsOffset: TimeInterval? = nil) -> FlintGlanceInput.Session {
        .init(id: id, cause: .manual, tier: tier, isArmed: armed,
              startedAt: now.addingTimeInterval(startedOffset),
              endsAt: now.addingTimeInterval(endsOffset),
              name: name, phase: phase,
              phaseEndsAt: phaseEndsOffset.map { now.addingTimeInterval($0) })
    }

    private func makeOrdinaryBreak(id: String = "grant-uuid-1", tier: String = "Harder",
                                   startedOffset: TimeInterval = -60,
                                   endsOffset: TimeInterval = 240) -> FlintGlanceInput.OrdinaryBreak {
        .init(id: id, tier: tier,
              startedAt: now.addingTimeInterval(startedOffset),
              endsAt: now.addingTimeInterval(endsOffset))
    }

    private func makePassRecovery(id: String = "op-pass-1",
                                  startedOffset: TimeInterval = -600,
                                  endsOffset: TimeInterval = 3000) -> FlintGlanceInput.PassRecovery {
        .init(id: id,
              startedAt: now.addingTimeInterval(startedOffset),
              endsAt: now.addingTimeInterval(endsOffset))
    }

    private func makeGrantState(tier: BreakLevel,
                                grantID: String = "grant-uuid-1",
                                allowList: Bool = false,
                                sessionID: String? = "sess-1",
                                ended: FlintBreakEndReason? = nil,
                                applicationPending: Bool = false,
                                bootID: String = "boot-1",
                                acceptedMonotonic: TimeInterval = 100) throws -> FlintOrdinaryGrantState {
        let accepted = FlintLedgerInstant(wall: now.addingTimeInterval(-60), monotonic: acceptedMonotonic, bootID: bootID)
        let target = FlintBreakScope.Target(kind: .application, token: Data("opaque-token".utf8))
        let scope = FlintBreakScope(targets: [target])
        let cause = FlintCauseState(causeID: sessionID ?? "rule-1", occurrenceID: "occ-1", revision: 1,
                                    kind: sessionID != nil ? .session : .recurringSchedule, tier: tier,
                                    isActive: true, end: now.addingTimeInterval(1800))
        let contributor = FlintBreakContributor(
            cause: cause,
            selection: allowList ? .allowList(allowedApplications: [target]) : .blockList(scope),
            logicalEnd: FlintLedgerInstant(wall: now.addingTimeInterval(1800), monotonic: acceptedMonotonic + 1860, bootID: bootID),
            timeKnown: true,
            harder: tier == .harder ? .init(committedCount: 0, pending: nil) : .init()
        )
        var grants = FlintOrdinaryGrantState()
        let opID = "\(grants.generation):\(UUID().uuidString)"
        let request = FlintBreakAuthorization.Request(operationID: opID, scope: scope)
        let grantJSON: [String: Any] = [
            "version": 1,
            "id": grantID,
            "operationID": opID,
            "scope": ["targets": [["kind": "application", "token": Data("opaque-token".utf8).base64EncodedString()]]],
            "causes": [["causeID": cause.causeID, "occurrenceID": cause.occurrenceID, "revision": 1, "tier": tier.rawValue]],
            "acceptedAt": ["wall": accepted.wall.timeIntervalSinceReferenceDate, "monotonic": accepted.monotonic, "bootID": bootID],
            "deadline": ["wall": accepted.wall.addingTimeInterval(300).timeIntervalSinceReferenceDate, "monotonic": accepted.monotonic + 300, "bootID": bootID],
        ]
        let grantData = try JSONSerialization.data(withJSONObject: grantJSON)
        let grant = try JSONDecoder().decode(FlintBreakGrant.self, from: grantData)
        let authorityJSON: [String: Any] = [
            "cause": ["causeID": cause.causeID, "occurrenceID": cause.occurrenceID, "revision": 1, "tier": tier.rawValue],
            "storeName": sessionID != nil ? "flint" : "flint.rule.1",
            "selection": ["targets": [["kind": "application", "token": Data("opaque-token".utf8).base64EncodedString()]]],
            "allowList": allowList,
            "logicalEnd": ["wall": now.addingTimeInterval(1800).timeIntervalSinceReferenceDate, "monotonic": acceptedMonotonic + 1860, "bootID": bootID],
            "focusSessionID": sessionID as Any,
        ].compactMapValues { value in
            if case Optional<Any>.none = value { return nil }
            return value
        }
        let authorityData = try JSONSerialization.data(withJSONObject: authorityJSON)
        let authority = try JSONDecoder().decode(FlintBreakAuthority.self, from: authorityData)
        let eventJSON: [[String: Any]] = [[
            "kind": "break_started",
            "grantID": grantID,
            "focusSessionIDs": sessionID.map { [$0] } ?? [],
            "at": accepted.wall.timeIntervalSinceReferenceDate,
            "observedAt": accepted.wall.timeIntervalSinceReferenceDate,
            "breakEnd": accepted.wall.addingTimeInterval(300).timeIntervalSinceReferenceDate,
            "timeConfidence": ["certain": [:]],
            "breakKind": "ordinary",
            "acknowledgedSessionIDs": [],
        ]]
        var recordDict: [String: Any] = [
            "grant": try JSONSerialization.jsonObject(with: grantData),
            "authorities": [try JSONSerialization.jsonObject(with: authorityData)],
            "releasedTargets": [["kind": "application", "token": Data("opaque-token".utf8).base64EncodedString()]],
            "carrierCheckpoint": ["wall": accepted.wall.timeIntervalSinceReferenceDate, "monotonic": accepted.monotonic, "bootID": bootID],
            "applicationPending": applicationPending,
            "events": eventJSON,
        ]
        if let ended {
            let endedAt = FlintLedgerInstant(wall: now, monotonic: acceptedMonotonic + 60, bootID: bootID)
            recordDict["endedAt"] = ["wall": endedAt.wall.timeIntervalSinceReferenceDate, "monotonic": endedAt.monotonic, "bootID": bootID]
            recordDict["endReason"] = ended.rawValue
            recordDict["events"] = eventJSON + [[
                "kind": "break_ended",
                "grantID": grantID,
                "focusSessionIDs": sessionID.map { [$0] } ?? [],
                "at": endedAt.wall.timeIntervalSinceReferenceDate,
                "observedAt": endedAt.wall.timeIntervalSinceReferenceDate,
                "reason": ended.rawValue,
                "timeConfidence": ["certain": [:]],
                "breakKind": "ordinary",
                "acknowledgedSessionIDs": [],
            ]]
        }
        _ = (contributor, request, grant, authority)
        let recordData = try JSONSerialization.data(withJSONObject: recordDict)
        let record = try JSONDecoder().decode(FlintOrdinaryGrantState.Record.self, from: recordData)
        grants.records = [record]
        grants.acceptedOperations = [opID]
        return grants
    }

    // MARK: - LA-BP-01: Default-off opt-in

    func testLABP01_DefaultOffOptInAndSystemDisabledReturnNil() {
        let breakInput = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240), session: makeSession(),
            protectionEndsAt: now.addingTimeInterval(1800), next: nil,
            history: emptyHistory, ordinaryBreak: makeOrdinaryBreak()
        )
        let passInput = FlintGlanceInput(
            protection: .pass, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(3000), session: nil,
            protectionEndsAt: now.addingTimeInterval(3000), next: nil,
            history: emptyHistory, passRecovery: makePassRecovery()
        )

        XCTAssertNil(FlintGlanceActivityPlan.make(breakInput, optedIn: false, systemEnabled: true, at: now))
        XCTAssertNil(FlintGlanceActivityPlan.make(breakInput, optedIn: true, systemEnabled: false, at: now))
        XCTAssertNil(FlintGlanceActivityPlan.make(passInput, optedIn: false, systemEnabled: true, at: now))
        XCTAssertNil(FlintGlanceActivityPlan.make(passInput, optedIn: true, systemEnabled: false, at: now))

        // Fresh UserDefaults suite has opt-in disabled by default.
        let suite = "FlintGlanceBreakPassTests.default.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(defaults.bool(forKey: "flint.glance.liveActivitiesEnabled"))
    }

    // MARK: - LA-BP-02: Active 5-minute ordinary break (finite session & untimed/rule)

    func testLABP02_ActiveOrdinaryBreakReusesFiniteSessionIDAndKeysUntimedBreaks() throws {
        for tier in ["Easy", "Harder"] {
            let finiteInput = FlintGlanceInput(
                protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
                validUntil: now.addingTimeInterval(240),
                session: makeSession(id: "sess-finite", tier: tier),
                protectionEndsAt: now.addingTimeInterval(1800), next: nil,
                history: emptyHistory, ordinaryBreak: makeOrdinaryBreak(id: "grant-1", tier: tier)
            )
            let plan = try XCTUnwrap(FlintGlanceActivityPlan.make(finiteInput, optedIn: true, systemEnabled: true, at: now))
            XCTAssertEqual(plan.mode, .ordinaryBreak)
            XCTAssertEqual(plan.sessionID, "sess-finite", "Finite Easy/Harder session break must update in place under session.id")
            XCTAssertEqual(plan.cause, "5-min break")
            XCTAssertEqual(plan.tier, tier)
            XCTAssertEqual(plan.windowEndsAt, now.addingTimeInterval(240))
            XCTAssertEqual(plan.staleAt, now.addingTimeInterval(240))
            XCTAssertEqual(plan.countdownLabel, "Break time left")

            if #available(iOS 16.1, *) {
                let state = FlintFocusActivityAttributes.ContentState(
                    cause: plan.cause, tier: plan.tier, startedAt: plan.startedAt,
                    endsAt: plan.endsAt, staleAt: plan.staleAt, needsCheck: false,
                    mode: plan.mode, windowEndsAt: plan.windowEndsAt
                )
                XCTAssertTrue(state.isOrdinaryBreak)
                XCTAssertEqual(state.symbolName, "timer")
                XCTAssertEqual(state.displayCause, "5-min break")
                XCTAssertEqual(state.displayTier, tier)
                XCTAssertEqual(state.countdownLabel, "Break time left")
                XCTAssertEqual(state.countdownEnd, now.addingTimeInterval(240))
                XCTAssertEqual(state.displayEndLabel, "Break ends")
                XCTAssertEqual(state.displayEndDate, now.addingTimeInterval(240))
                XCTAssertFalse(state.showsCheckInIndicator)
            }
        }

        // Break end capped by earlier finite session end.
        let shortSessionInput = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240),
            session: makeSession(id: "sess-short", tier: "Easy", endsOffset: 120),
            protectionEndsAt: now.addingTimeInterval(120), next: nil,
            history: emptyHistory, ordinaryBreak: makeOrdinaryBreak(id: "grant-short", tier: "Easy", endsOffset: 240)
        )
        let shortPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(shortSessionInput, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(shortPlan.sessionID, "sess-short")
        XCTAssertEqual(shortPlan.windowEndsAt, now.addingTimeInterval(120))
        XCTAssertEqual(shortPlan.staleAt, now.addingTimeInterval(120))

        // Untimed Easy session / non-session Easy or Harder rule (session == nil) keys by "break:\(grantID)".
        let untimedInput = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240), session: nil,
            protectionEndsAt: nil, next: nil,
            history: emptyHistory, ordinaryBreak: makeOrdinaryBreak(id: "grant-untimed", tier: "Easy")
        )
        let untimedPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(untimedInput, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(untimedPlan.mode, .ordinaryBreak)
        XCTAssertEqual(untimedPlan.sessionID, "break:grant-untimed")
        XCTAssertEqual(untimedPlan.cause, "5-min break")
        XCTAssertEqual(untimedPlan.tier, "Easy")
        XCTAssertEqual(untimedPlan.staleAt, now.addingTimeInterval(240))
    }

    func testPriorityOrderEmergencyPassOverOrdinaryBreakOverPlannedRestOverFocus() throws {
        // Emergency Pass beats everything even if ordinaryBreak & session are present.
        let bothPassAndBreak = FlintGlanceInput(
            protection: .pass, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(3000),
            session: makeSession(phase: .rest, phaseEndsOffset: 200),
            protectionEndsAt: now.addingTimeInterval(3000), next: nil,
            history: emptyHistory,
            ordinaryBreak: makeOrdinaryBreak(),
            passRecovery: makePassRecovery(id: "op-priority")
        )
        let passPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(bothPassAndBreak, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(passPlan.mode, .emergencyRecovery)
        XCTAssertEqual(passPlan.sessionID, "recovery:op-priority")

        // Ordinary break beats Pomodoro planned rest and focus.
        let breakAndRest = FlintGlanceInput(
            protection: .idle, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240),
            session: makeSession(id: "pomo-1", tier: "Harder", phase: .rest, phaseEndsOffset: 200),
            protectionEndsAt: nil, next: nil,
            history: emptyHistory,
            ordinaryBreak: makeOrdinaryBreak(id: "grant-pomo", tier: "Harder")
        )
        let breakPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(breakAndRest, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(breakPlan.mode, .ordinaryBreak)
        XCTAssertEqual(breakPlan.sessionID, "pomo-1")
    }

    // MARK: - LA-BP-03: Emergency Pass recovery plan & operationID projection

    func testLABP03_EmergencyPassRecoveryPlanAndFallbackStart() throws {
        let recoveryUntil = now.addingTimeInterval(3000)
        let recoveryStartedAt = now.addingTimeInterval(-600)
        let snapshot = FlintProtectionStatusSnapshot(
            observedAt: now.addingTimeInterval(-5),
            validUntil: recoveryUntil,
            state: .suspended,
            session: nil, headline: nil, causes: [], nextOccurrence: nil,
            pass: .init(eligibility: .coolingDown, nextAvailableAt: now.addingTimeInterval(600_000),
                        recoveryUntil: recoveryUntil, recoveryID: "op-pass-42",
                        recoveryStartedAt: recoveryStartedAt),
            degradedReasons: []
        )
        let input = FlintGlanceReader.project(snapshot, at: now)
        XCTAssertEqual(input.protection, .pass)
        XCTAssertEqual(input.passRecovery?.id, "op-pass-42")
        XCTAssertEqual(input.passRecovery?.startedAt, recoveryStartedAt)
        XCTAssertEqual(input.passRecovery?.endsAt, recoveryUntil)

        let plan = try XCTUnwrap(FlintGlanceActivityPlan.make(input, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(plan.mode, .emergencyRecovery)
        XCTAssertEqual(plan.sessionID, "recovery:op-pass-42")
        XCTAssertEqual(plan.cause, "Emergency Pass")
        XCTAssertEqual(plan.tier, "Recovery")
        XCTAssertEqual(plan.startedAt, recoveryStartedAt)
        XCTAssertEqual(plan.windowEndsAt, recoveryUntil)
        XCTAssertEqual(plan.staleAt, recoveryUntil)
        XCTAssertEqual(plan.countdownLabel, "Recovery left")

        if #available(iOS 16.1, *) {
            let state = FlintFocusActivityAttributes.ContentState(
                cause: plan.cause, tier: plan.tier, startedAt: plan.startedAt,
                endsAt: plan.endsAt, staleAt: plan.staleAt, needsCheck: false,
                mode: plan.mode, windowEndsAt: plan.windowEndsAt
            )
            XCTAssertTrue(state.isEmergencyRecovery)
            XCTAssertEqual(state.symbolName, "key.viewfinder")
            XCTAssertEqual(state.displayCause, "Emergency Pass")
            XCTAssertEqual(state.displayTier, "Recovery")
            XCTAssertEqual(state.countdownLabel, "Recovery left")
            XCTAssertEqual(state.displayEndLabel, "Resumes around")
            XCTAssertEqual(state.displayEndDate, recoveryUntil)
            XCTAssertFalse(state.showsCheckInIndicator)
        }

        // Fallback when recoveryID and recoveryStartedAt are omitted (legacy snapshot).
        let legacyPassSnapshot = FlintProtectionStatusSnapshot(
            observedAt: now.addingTimeInterval(-5),
            validUntil: recoveryUntil,
            state: .suspended,
            session: nil, headline: nil, causes: [], nextOccurrence: nil,
            pass: .init(eligibility: .coolingDown, recoveryUntil: recoveryUntil),
            degradedReasons: []
        )
        let legacyInput = FlintGlanceReader.project(legacyPassSnapshot, at: now)
        let expectedFallbackStart = min(now.addingTimeInterval(-5), recoveryUntil.addingTimeInterval(-3600))
        XCTAssertEqual(legacyInput.passRecovery?.startedAt, expectedFallbackStart)
        XCTAssertEqual(legacyInput.passRecovery?.id, "\(Int(expectedFallbackStart.timeIntervalSince1970))")
        let legacyPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(legacyInput, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(legacyPlan.sessionID, "recovery:\(Int(expectedFallbackStart.timeIntervalSince1970))")
    }

    func testLABP03_LedgerPassProjectsOperationIDAndClearsOnRebootOrEndRecovery() throws {
        let startInstant = FlintLedgerInstant(wall: now.addingTimeInterval(-600), monotonic: 100, bootID: "boot-a")
        let laterInstant = FlintLedgerInstant(wall: now, monotonic: 700, bootID: "boot-a")
        var state = FlintLedgerState(initializedAt: now.addingTimeInterval(-86400))
        state.pass.usage = .neverUsed
        _ = try state.consumePass(operationID: "op-ledger-99", hasActiveCommitment: true, at: startInstant).get()
        let session = FlintActiveSession(id: "pass-sess", name: "Focus",
                                         startedAt: startInstant.wall.addingTimeInterval(-300),
                                         endsAt: startInstant.wall.addingTimeInterval(3600),
                                         breakLevel: .hardcore, monitorName: "flint.session.pass-sess")
        let scope = FlintPassScope(revision: "rev-1", sessions: [session], rules: [], stores: ["flint"])
        var recovery = FlintPassRecovery(operationID: "op-ledger-99", at: startInstant,
                                         scope: scope, carrierName: FlintEmergencyPassController.carrierPrefix + "abc")
        recovery.releasePending = false
        recovery.eventPending = false
        state.emergencyRecovery = recovery
        state.passLimitThresholds = [:]
        state.passSuppressedFocusOwners = []

        let projected = FlintProtectionStatusSnapshot.Pass(state, at: laterInstant, hasActiveCommitment: true)
        XCTAssertEqual(projected.recoveryID, "op-ledger-99")
        XCTAssertEqual(projected.recoveryStartedAt, startInstant.wall)
        XCTAssertEqual(projected.recoveryUntil, now.addingTimeInterval(3000))

        // Reboot expires recovery and clears recoveryID / recoveryStartedAt.
        let rebootInstant = FlintLedgerInstant(wall: now, monotonic: 10, bootID: "boot-b")
        let afterReboot = FlintProtectionStatusSnapshot.Pass(state, at: rebootInstant, hasActiveCommitment: true)
        XCTAssertNil(afterReboot.recoveryUntil)
        XCTAssertNil(afterReboot.recoveryID)
        XCTAssertNil(afterReboot.recoveryStartedAt)

        // resumeNow (endRecovery) clears recoveryID / recoveryStartedAt.
        state.endRecovery(at: laterInstant)
        let afterResume = FlintProtectionStatusSnapshot.Pass(state, at: laterInstant, hasActiveCommitment: true)
        XCTAssertNil(afterResume.recoveryUntil)
        XCTAssertNil(afterResume.recoveryID)
        XCTAssertNil(afterResume.recoveryStartedAt)
    }

    // MARK: - LA-BP-04: Check-in before target boundary

    func testLABP04_CheckInWhenValidUntilPrecedesBreakOrRecoveryEnd() throws {
        let shortValid = now.addingTimeInterval(90)
        let breakInput = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: shortValid, session: makeSession(),
            protectionEndsAt: now.addingTimeInterval(1800), next: nil,
            history: emptyHistory, ordinaryBreak: makeOrdinaryBreak(endsOffset: 240)
        )
        let breakPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(breakInput, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(breakPlan.staleAt, shortValid)
        XCTAssertEqual(breakPlan.countdownLabel, "Check in")

        let passInput = FlintGlanceInput(
            protection: .pass, checkedAt: now.addingTimeInterval(-5),
            validUntil: shortValid, session: nil,
            protectionEndsAt: now.addingTimeInterval(3000), next: nil,
            history: emptyHistory, passRecovery: makePassRecovery(endsOffset: 3000)
        )
        let passPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(passInput, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(passPlan.staleAt, shortValid)
        XCTAssertEqual(passPlan.countdownLabel, "Check in")

        if #available(iOS 16.1, *) {
            let breakState = FlintFocusActivityAttributes.ContentState(
                cause: breakPlan.cause, tier: breakPlan.tier, startedAt: breakPlan.startedAt,
                endsAt: breakPlan.endsAt, staleAt: breakPlan.staleAt, needsCheck: false,
                mode: breakPlan.mode, windowEndsAt: breakPlan.windowEndsAt
            )
            XCTAssertEqual(breakState.countdownEnd, shortValid)
            XCTAssertTrue(breakState.showsCheckInIndicator)
            XCTAssertEqual(breakState.countdownLabel, "Check in")

            let passState = FlintFocusActivityAttributes.ContentState(
                cause: passPlan.cause, tier: passPlan.tier, startedAt: passPlan.startedAt,
                endsAt: passPlan.endsAt, staleAt: passPlan.staleAt, needsCheck: false,
                mode: passPlan.mode, windowEndsAt: passPlan.windowEndsAt
            )
            XCTAssertEqual(passState.countdownEnd, shortValid)
            XCTAssertTrue(passState.showsCheckInIndicator)
            XCTAssertEqual(passState.countdownLabel, "Check in")
        }
    }

    // MARK: - LA-BP-05: Stale / expired / at-zero truthfulness

    func testLABP05_ExpiredOrStaleReturnsNilPlanAndTruthfulFallback() {
        let breakEnd = now.addingTimeInterval(240)
        let breakInput = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: breakEnd, session: makeSession(),
            protectionEndsAt: now.addingTimeInterval(1800), next: nil,
            history: emptyHistory, ordinaryBreak: makeOrdinaryBreak(endsOffset: 240)
        )
        XCTAssertTrue(FlintGlancePresentation.boundaries(breakInput, after: now).contains(breakEnd))
        XCTAssertNil(FlintGlanceActivityPlan.make(breakInput, optedIn: true, systemEnabled: true, at: breakEnd))
        XCTAssertNil(FlintGlanceActivityPlan.make(breakInput, optedIn: true, systemEnabled: true, at: breakEnd.addingTimeInterval(1)))

        let passEnd = now.addingTimeInterval(3000)
        let passInput = FlintGlanceInput(
            protection: .pass, checkedAt: now.addingTimeInterval(-5),
            validUntil: passEnd, session: nil,
            protectionEndsAt: passEnd, next: nil,
            history: emptyHistory, passRecovery: makePassRecovery(endsOffset: 3000)
        )
        XCTAssertTrue(FlintGlancePresentation.boundaries(passInput, after: now).contains(passEnd))
        XCTAssertNil(FlintGlanceActivityPlan.make(passInput, optedIn: true, systemEnabled: true, at: passEnd))
        XCTAssertNil(FlintGlanceActivityPlan.make(passInput, optedIn: true, systemEnabled: true, at: passEnd.addingTimeInterval(1)))

        if #available(iOS 16.1, *) {
            let staleBreak = FlintFocusActivityAttributes.ContentState(
                cause: "5-min break", tier: "Harder", startedAt: now.addingTimeInterval(-60),
                endsAt: now.addingTimeInterval(1800), staleAt: breakEnd, needsCheck: true,
                mode: .ordinaryBreak, windowEndsAt: breakEnd
            )
            let summary = FlintFocusActivityView.accessibilitySummary(state: staleBreak, needsCheck: true, privacyRedacted: false)
            XCTAssertEqual(summary, "Flint 5-minute break. Status needs checking. Open Flint to check.")
            XCTAssertFalse(summary.lowercased().contains("resumed"))
            XCTAssertEqual(staleBreak.minimalSymbol(stale: true, privacyRedacted: false), "questionmark")
            XCTAssertEqual(staleBreak.compactTrailingAccessibilityLabel(stale: true, privacyRedacted: false), "Open Flint to check")
        }
    }

    // MARK: - LA-BP-06: Anti-bypass (Hardcore, Allow List, Pro strict timers)

    func testLABP06_HardcoreAllowListAndProCooldownsNeverEnterOrdinaryBreak() throws {
        // 1. Builder rejects Hardcore ordinaryBreak.
        let hardcoreSession = FlintActiveSession(
            id: "hc-1", name: "Hardcore Focus", startedAt: now.addingTimeInterval(-60),
            endsAt: now.addingTimeInterval(1800), breakLevel: .hardcore, monitorName: "m"
        )
        let builderInputs = FlintProtectionStatusBuilder.Inputs(
            now: now, quotaCalendar: utcCalendar,
            activeSession: .init(hardcoreSession, armed: true),
            rules: [
                .init(id: InstagramCycle.ruleID, kind: .timeLimit, displayName: "Instagram preset",
                      tier: .hardcore, armed: true, observed: true, active: true, thresholdReached: true),
                .init(id: "usageCooldown:r1", kind: .timeLimit, displayName: "Cooldown",
                      tier: .hardcore, armed: true, observed: true, active: true, thresholdReached: true),
                .init(id: FlintDelayedBlock.commitmentID, kind: .oneShotSchedule, displayName: "Delayed",
                      tier: .hardcore, armed: true, observed: true,
                      currentWindow: DateInterval(start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600)),
                      active: true, enforcing: true),
            ],
            authorized: true, pass: .init(eligibility: .available), timeIntegrity: .consistent,
            ordinaryBreak: .init(id: "bad-hc", tier: .hardcore,
                                 startedAt: now.addingTimeInterval(-60), endsAt: now.addingTimeInterval(240))
        )
        let snapshot = FlintProtectionStatusBuilder.make(builderInputs)
        XCTAssertNil(snapshot.ordinaryBreak, "Hardcore tier ordinary break must never be published")

        // 2. Hardcore session with a synthetic ordinaryBreak in GlanceInput never enters .ordinaryBreak.
        let hardcoreGlance = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240),
            session: makeSession(id: "hc-1", tier: "Hardcore"),
            protectionEndsAt: now.addingTimeInterval(1800), next: nil,
            history: emptyHistory,
            ordinaryBreak: makeOrdinaryBreak(id: "g-1", tier: "Easy")
        )
        let hardcorePlan = FlintGlanceActivityPlan.make(hardcoreGlance, optedIn: true, systemEnabled: true, at: now)
        XCTAssertNotEqual(hardcorePlan?.mode, .ordinaryBreak)
        XCTAssertEqual(hardcorePlan?.mode, .focus)

        // 3. Allow List session break is rejected by OrdinaryBreak.project.
        let instant = FlintLedgerInstant(wall: now, monotonic: 160, bootID: "boot-1")
        let allowListGrants = try makeGrantState(tier: .easy, allowList: true, sessionID: "allow-sess")
        let allowProjection = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: allowListGrants, at: instant)
        XCTAssertNil(allowProjection.ordinaryBreak)

        // 4. Core BreakAuthorization refuses Hardcore and Pro strict timers.
        let clock = FlintClock(now: { self.now }, monotonic: { 160 }, bootSessionID: { "boot-1" }, calendar: { self.utcCalendar })
        let target = FlintBreakScope.Target(kind: .application, token: Data("tok".utf8))
        let scope = FlintBreakScope(targets: [target])
        let request = FlintBreakAuthorization.Request(operationID: "op-hc", scope: scope)
        let hcContributor = FlintBreakContributor(
            cause: .init(causeID: InstagramCycle.ruleID, occurrenceID: "occ", revision: 1,
                         kind: .timeLimit, tier: .hardcore, isActive: true, end: now.addingTimeInterval(600)),
            selection: .blockList(scope), logicalEnd: nil, timeKnown: true, harder: .init()
        )
        XCTAssertEqual(FlintBreakAuthorization.decide(contributors: [hcContributor], existingGrants: [],
                                                      request: request, clock: clock),
                       .deny(.hardcore))

        // 5. Deep link remains informational-only with zero action payload.
        XCTAssertEqual(FlintGlancePresentation.openURL.absoluteString, "flint://open")
        XCTAssertNil(URLComponents(url: FlintGlancePresentation.openURL, resolvingAgainstBaseURL: false)?.query)
    }

    // MARK: - LA-BP-07: Degraded, recoveryApplying, isRestoring, time_uncertain, reboot

    func testLABP07_DegradedApplyingRestoringClockUncertainAndRebootYieldNilPlan() throws {
        let activeSession = FlintActiveSession(
            id: "sess-1", name: "Study", startedAt: now.addingTimeInterval(-600),
            endsAt: now.addingTimeInterval(1800), breakLevel: .harder, monitorName: "m"
        )
        let validBreak = FlintProtectionStatusSnapshot.OrdinaryBreak(
            id: "grant-1", tier: .harder,
            startedAt: now.addingTimeInterval(-60), endsAt: now.addingTimeInterval(240)
        )

        // 1. recoveryApplying == true -> .degraded, ordinaryBreak == nil, plan == nil.
        var applyingInputs = FlintProtectionStatusBuilder.Inputs(
            now: now, quotaCalendar: utcCalendar, activeSession: .init(activeSession, armed: true),
            authorized: true,
            pass: .init(eligibility: .coolingDown, recoveryUntil: now.addingTimeInterval(3600),
                        recoveryID: "op-1", recoveryStartedAt: now),
            timeIntegrity: .consistent, recoveryApplying: true, ordinaryBreak: validBreak
        )
        let applyingSnap = FlintProtectionStatusBuilder.make(applyingInputs)
        XCTAssertEqual(applyingSnap.state, .degraded)
        XCTAssertNil(applyingSnap.ordinaryBreak)
        XCTAssertNil(FlintGlanceActivityPlan.make(FlintGlanceReader.project(applyingSnap, at: now),
                                                  optedIn: true, systemEnabled: true, at: now))

        // 2. isRestoring == true -> .degraded, session == nil, ordinaryBreak == nil, plan == nil.
        let instant = FlintLedgerInstant(wall: now, monotonic: 160, bootID: "boot-1")
        let restoringGrants = try makeGrantState(tier: .harder, ended: .resumeNow, applicationPending: true)
        let restoringProj = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: restoringGrants, at: instant)
        XCTAssertTrue(restoringProj.isRestoring)
        XCTAssertNil(restoringProj.ordinaryBreak)

        applyingInputs.recoveryApplying = false
        applyingInputs.pass = .init(eligibility: .available)
        applyingInputs.ordinaryBreakRestoring = true
        let restoringSnap = FlintProtectionStatusBuilder.make(applyingInputs)
        XCTAssertEqual(restoringSnap.state, .degraded)
        XCTAssertNil(restoringSnap.session)
        XCTAssertNil(restoringSnap.ordinaryBreak)
        XCTAssertEqual(restoringSnap.validUntil, now.addingTimeInterval(60))
        XCTAssertNil(FlintGlanceActivityPlan.make(FlintGlanceReader.project(restoringSnap, at: now),
                                                  optedIn: true, systemEnabled: true, at: now))

        // 3. time_uncertain -> ordinaryBreak == nil, Glance unavailable, plan == nil.
        applyingInputs.ordinaryBreakRestoring = false
        applyingInputs.timeIntegrity = .wallAhead(seconds: 30)
        let clockSnap = FlintProtectionStatusBuilder.make(applyingInputs)
        XCTAssertNil(clockSnap.ordinaryBreak)
        XCTAssertEqual(FlintGlanceReader.project(clockSnap, at: now).protection, .unavailable)
        XCTAssertNil(FlintGlanceActivityPlan.make(FlintGlanceReader.project(clockSnap, at: now),
                                                  optedIn: true, systemEnabled: true, at: now))

        // 4. Reboot expires ordinary break conservatively (new bootID).
        let activeGrants = try makeGrantState(tier: .harder, ended: nil, applicationPending: true, bootID: "boot-1")
        let rebootInstant = FlintLedgerInstant(wall: now, monotonic: 10, bootID: "boot-2")
        let rebootProj = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: activeGrants, at: rebootInstant)
        XCTAssertNil(rebootProj.ordinaryBreak)
        XCTAssertTrue(rebootProj.isRestoring)

        // 5. FlintProtectionStatus.decode strips ordinaryBreak when recovery_applying is present.
        let poisoned = FlintProtectionStatusSnapshot(
            observedAt: now, validUntil: now.addingTimeInterval(240), state: .protected,
            session: nil, headline: nil, causes: [], nextOccurrence: nil,
            pass: .init(eligibility: .available), degradedReasons: ["recovery_applying"],
            ordinaryBreak: validBreak
        )
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        let decoded = try XCTUnwrap(FlintProtectionStatus.decode(try encoder.encode(poisoned), now: now))
        XCTAssertEqual(decoded.state, .degraded)
        XCTAssertNil(decoded.ordinaryBreak)
    }

    // MARK: - LA-BP-08: Early resume (resumeNow) & cancellation transitions

    func testLABP08_EarlyResumeTransitionsInPlaceForFiniteSessionAndEndsUntimedOrPass() throws {
        let activeSession = FlintActiveSession(
            id: "sess-resume", name: "Deep study", startedAt: now.addingTimeInterval(-600),
            endsAt: now.addingTimeInterval(1800), breakLevel: .harder, monitorName: "m"
        )
        let instant = FlintLedgerInstant(wall: now, monotonic: 160, bootID: "boot-1")
        let activeGrants = try makeGrantState(tier: .harder, grantID: "grant-live", sessionID: "sess-resume")
        let activeProj = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: activeGrants, at: instant)
        XCTAssertEqual(activeProj.ordinaryBreak?.id, "grant-live")
        XCTAssertEqual(activeProj.ordinaryBreak?.tier, .harder)
        XCTAssertFalse(activeProj.isRestoring)

        // During break on finite session -> mode == .ordinaryBreak, sessionID == "sess-resume".
        let duringBreakSnap = FlintProtectionStatusBuilder.make(.init(
            now: now, quotaCalendar: utcCalendar, activeSession: .init(activeSession, armed: true),
            authorized: true, pass: .init(eligibility: .available), timeIntegrity: .consistent,
            ordinaryBreak: activeProj.ordinaryBreak
        ))
        XCTAssertEqual(duringBreakSnap.ordinaryBreak?.id, "grant-live")
        XCTAssertEqual(duringBreakSnap.validUntil, activeProj.ordinaryBreak?.endsAt)
        let breakPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(
            FlintGlanceReader.project(duringBreakSnap, at: now),
            optedIn: true, systemEnabled: true, at: now
        ))
        XCTAssertEqual(breakPlan.sessionID, "sess-resume")
        XCTAssertEqual(breakPlan.mode, .ordinaryBreak)

        // After resumeNow completes (ordinaryBreak == nil, isRestoring == false) -> updates IN PLACE back to focus!
        let resumedSnap = FlintProtectionStatusBuilder.make(.init(
            now: now.addingTimeInterval(30), quotaCalendar: utcCalendar,
            activeSession: .init(activeSession, armed: true),
            authorized: true, pass: .init(eligibility: .available), timeIntegrity: .consistent,
            ordinaryBreak: nil, ordinaryBreakRestoring: false
        ))
        let focusPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(
            FlintGlanceReader.project(resumedSnap, at: now.addingTimeInterval(30)),
            optedIn: true, systemEnabled: true, at: now.addingTimeInterval(30)
        ))
        XCTAssertEqual(focusPlan.sessionID, "sess-resume")
        XCTAssertEqual(focusPlan.mode, .focus)
        XCTAssertEqual(focusPlan.cause, "Deep study")

        // Untimed break after resumeNow -> plan == nil (ends .immediate).
        let untimedEndedSnap = FlintProtectionStatusBuilder.make(.init(
            now: now.addingTimeInterval(30), quotaCalendar: utcCalendar, activeSession: nil,
            authorized: true, pass: .init(eligibility: .available), timeIntegrity: .consistent,
            ordinaryBreak: nil
        ))
        XCTAssertNil(FlintGlanceActivityPlan.make(
            FlintGlanceReader.project(untimedEndedSnap, at: now.addingTimeInterval(30)),
            optedIn: true, systemEnabled: true, at: now.addingTimeInterval(30)
        ))

        // Emergency Pass after resumeNow -> plan == nil (ends .immediate).
        let passEndedSnap = FlintProtectionStatusBuilder.make(.init(
            now: now.addingTimeInterval(30), quotaCalendar: utcCalendar, activeSession: nil,
            authorized: true, pass: .init(eligibility: .coolingDown, recoveryUntil: nil),
            timeIntegrity: .consistent
        ))
        XCTAssertNil(FlintGlanceActivityPlan.make(
            FlintGlanceReader.project(passEndedSnap, at: now.addingTimeInterval(30)),
            optedIn: true, systemEnabled: true, at: now.addingTimeInterval(30)
        ))
    }

    // MARK: - LA-BP-09: Zero target leakage & backward-compatible Codable

    func testLABP09_BackwardCompatibleCodableAndZeroTargetLeakage() throws {
        // 1. Legacy v1 FlintProtectionStatusSnapshot JSON (no ordinaryBreak / recoveryID / recoveryStartedAt).
        let legacyStatusJSON: [String: Any] = [
            "version": 1,
            "observedAt": now.timeIntervalSince1970,
            "validUntil": now.addingTimeInterval(600).timeIntervalSince1970,
            "state": "protected",
            "causes": [],
            "pass": ["eligibility": "available"],
            "degradedReasons": [],
        ]
        let legacyStatusData = try JSONSerialization.data(withJSONObject: legacyStatusJSON)
        let decodedStatus = try XCTUnwrap(FlintProtectionStatus.decode(legacyStatusData, now: now))
        XCTAssertNil(decodedStatus.ordinaryBreak)
        XCTAssertNil(decodedStatus.pass.recoveryID)
        XCTAssertNil(decodedStatus.pass.recoveryStartedAt)

        if #available(iOS 16.1, *) {
            // 2. Legacy ContentState without mode or windowEndsAt.
            let legacyPayload: [String: Any] = [
                "cause": "Deep study",
                "tier": "Harder",
                "startedAt": now.addingTimeInterval(-300).timeIntervalSinceReferenceDate,
                "endsAt": now.addingTimeInterval(1200).timeIntervalSinceReferenceDate,
                "staleAt": now.addingTimeInterval(1200).timeIntervalSinceReferenceDate,
                "needsCheck": false,
            ]
            let decodedLegacy = try JSONDecoder().decode(
                FlintFocusActivityAttributes.ContentState.self,
                from: try JSONSerialization.data(withJSONObject: legacyPayload)
            )
            XCTAssertNil(decodedLegacy.mode)
            XCTAssertNil(decodedLegacy.windowEndsAt)
            XCTAssertEqual(decodedLegacy.effectiveMode, .focus)
            XCTAssertFalse(decodedLegacy.needsCheck)

            // 3. Unknown future mode string does not throw; falls back to mode == nil & needsCheck == true.
            var futurePayload = legacyPayload
            futurePayload["mode"] = "future_v99_mode"
            let decodedFuture = try JSONDecoder().decode(
                FlintFocusActivityAttributes.ContentState.self,
                from: try JSONSerialization.data(withJSONObject: futurePayload)
            )
            XCTAssertNil(decodedFuture.mode)
            XCTAssertTrue(decodedFuture.needsCheck)
            XCTAssertEqual(decodedFuture.compactLeadingSymbol(stale: true, privacyRedacted: false), "questionmark")

            // 4. Round-trip Codable for ordinaryBreak and emergencyRecovery.
            let breakState = FlintFocusActivityAttributes.ContentState(
                cause: "5-min break", tier: "Harder", startedAt: now.addingTimeInterval(-60),
                endsAt: now.addingTimeInterval(1800), staleAt: now.addingTimeInterval(240),
                needsCheck: false, mode: .ordinaryBreak, windowEndsAt: now.addingTimeInterval(240)
            )
            let roundTrippedBreak = try JSONDecoder().decode(
                FlintFocusActivityAttributes.ContentState.self,
                from: try JSONEncoder().encode(breakState)
            )
            XCTAssertEqual(roundTrippedBreak, breakState)

            // 5. Zero leakage of custom session names, app names, domains, or rule titles during break or recovery.
            let secretSession = makeSession(id: "sess-secret", name: "Secret Banking Instagram.com Rule")
            let breakInput = FlintGlanceInput(
                protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
                validUntil: now.addingTimeInterval(240), session: secretSession,
                protectionEndsAt: now.addingTimeInterval(1800), next: nil,
                history: emptyHistory, ordinaryBreak: makeOrdinaryBreak(id: "grant-opaque", tier: "Harder")
            )
            let breakPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(breakInput, optedIn: true, systemEnabled: true, at: now))
            let encodedBreak = String(decoding: try JSONEncoder().encode(FlintFocusActivityAttributes.ContentState(
                cause: breakPlan.cause, tier: breakPlan.tier, startedAt: breakPlan.startedAt,
                endsAt: breakPlan.endsAt, staleAt: breakPlan.staleAt, needsCheck: false,
                mode: breakPlan.mode, windowEndsAt: breakPlan.windowEndsAt
            )), as: UTF8.self)
            for forbidden in ["Secret", "Banking", "Instagram", "Rule", "com."] {
                XCTAssertFalse(encodedBreak.contains(forbidden), "Leak detected in break ContentState: \(forbidden)")
            }

            let passInput = FlintGlanceInput(
                protection: .pass, checkedAt: now.addingTimeInterval(-5),
                validUntil: now.addingTimeInterval(3000), session: secretSession,
                protectionEndsAt: now.addingTimeInterval(3000), next: nil,
                history: emptyHistory, passRecovery: makePassRecovery(id: "op-opaque")
            )
            let passPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(passInput, optedIn: true, systemEnabled: true, at: now))
            let encodedPass = String(decoding: try JSONEncoder().encode(FlintFocusActivityAttributes.ContentState(
                cause: passPlan.cause, tier: passPlan.tier, startedAt: passPlan.startedAt,
                endsAt: passPlan.endsAt, staleAt: passPlan.staleAt, needsCheck: false,
                mode: passPlan.mode, windowEndsAt: passPlan.windowEndsAt
            )), as: UTF8.self)
            for forbidden in ["Secret", "Banking", "Instagram", "Rule", "com."] {
                XCTAssertFalse(encodedPass.contains(forbidden), "Leak detected in recovery ContentState: \(forbidden)")
            }
        }
    }

    // MARK: - LA-BP-10: User dismissal respected

    func testLABP10_UserDismissalRespectedAndNewWindowOrReOptInAllowsRequest() throws {
        let untimedBreak1 = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240), session: nil,
            protectionEndsAt: nil, next: nil, history: emptyHistory,
            ordinaryBreak: makeOrdinaryBreak(id: "grant-1", tier: "Easy")
        )
        let plan1 = try XCTUnwrap(FlintGlanceActivityPlan.make(untimedBreak1, optedIn: true, systemEnabled: true, at: now))
        XCTAssertFalse(plan1.mayRequest(lastRequestedSession: "break:grant-1"))
        XCTAssertTrue(plan1.mayRequest(lastRequestedSession: nil), "Toggling opt-in off->on clears dismissal marker")

        let untimedBreak2 = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240), session: nil,
            protectionEndsAt: nil, next: nil, history: emptyHistory,
            ordinaryBreak: makeOrdinaryBreak(id: "grant-2", tier: "Easy")
        )
        let plan2 = try XCTUnwrap(FlintGlanceActivityPlan.make(untimedBreak2, optedIn: true, systemEnabled: true, at: now))
        XCTAssertTrue(plan2.mayRequest(lastRequestedSession: "break:grant-1"))

        let pass1 = FlintGlanceInput(
            protection: .pass, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(3000), session: nil,
            protectionEndsAt: now.addingTimeInterval(3000), next: nil,
            history: emptyHistory, passRecovery: makePassRecovery(id: "op-1")
        )
        let passPlan1 = try XCTUnwrap(FlintGlanceActivityPlan.make(pass1, optedIn: true, systemEnabled: true, at: now))
        XCTAssertFalse(passPlan1.mayRequest(lastRequestedSession: "recovery:op-1"))
        XCTAssertTrue(passPlan1.mayRequest(lastRequestedSession: "recovery:op-0"))
        XCTAssertTrue(passPlan1.mayRequest(lastRequestedSession: nil))
    }

    // MARK: - VoiceOver summaries & Dynamic Island privacy redaction (§4, §6)

    func testVoiceOverSummariesAndDynamicIslandPrivacyRedaction() {
        guard #available(iOS 16.1, *) else { return }
        let breakEnd = now.addingTimeInterval(240)
        let checkInAt = now.addingTimeInterval(90)
        let passEnd = now.addingTimeInterval(3000)

        let breakNormal = FlintFocusActivityAttributes.ContentState(
            cause: "5-min break", tier: "Harder", startedAt: now.addingTimeInterval(-60),
            endsAt: now.addingTimeInterval(1800), staleAt: breakEnd, needsCheck: false,
            mode: .ordinaryBreak, windowEndsAt: breakEnd
        )
        let breakCheckIn = FlintFocusActivityAttributes.ContentState(
            cause: "5-min break", tier: "Easy", startedAt: now.addingTimeInterval(-60),
            endsAt: now.addingTimeInterval(1800), staleAt: checkInAt, needsCheck: false,
            mode: .ordinaryBreak, windowEndsAt: breakEnd
        )
        let passNormal = FlintFocusActivityAttributes.ContentState(
            cause: "Emergency Pass", tier: "Recovery", startedAt: now.addingTimeInterval(-600),
            endsAt: passEnd, staleAt: passEnd, needsCheck: false,
            mode: .emergencyRecovery, windowEndsAt: passEnd
        )
        let passCheckIn = FlintFocusActivityAttributes.ContentState(
            cause: "Emergency Pass", tier: "Recovery", startedAt: now.addingTimeInterval(-600),
            endsAt: passEnd, staleAt: checkInAt, needsCheck: false,
            mode: .emergencyRecovery, windowEndsAt: passEnd
        )

        let utcZone = TimeZone(secondsFromGMT: 0)!
        let enUS = Locale(identifier: "en_US")
        let timeStyle = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: enUS,
            calendar: utcCalendar,
            timeZone: utcZone
        )
        let breakEndStr = breakEnd.formatted(timeStyle)
        let checkInStr = checkInAt.formatted(timeStyle)
        let passEndStr = passEnd.formatted(timeStyle)

        XCTAssertEqual(
            FlintFocusActivityView.accessibilitySummary(
                state: breakNormal, needsCheck: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Flint 5-minute break, Harder. Break ends at \(breakEndStr). At zero, open Flint to check."
        )
        XCTAssertEqual(
            FlintFocusActivityView.accessibilitySummary(
                state: breakCheckIn, needsCheck: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Flint 5-minute break, Easy. Check in before \(checkInStr). Break ends at \(breakEndStr)."
        )
        XCTAssertEqual(
            FlintFocusActivityView.accessibilitySummary(
                state: passNormal, needsCheck: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Flint Emergency Pass recovery. Protection scheduled to resume around \(passEndStr). At zero, open Flint to check."
        )
        XCTAssertEqual(
            FlintFocusActivityView.accessibilitySummary(
                state: passCheckIn, needsCheck: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Flint Emergency Pass recovery. Check in before \(checkInStr). Protection scheduled to resume around \(passEndStr)."
        )
        XCTAssertEqual(
            FlintFocusActivityView.accessibilitySummary(
                state: passNormal, needsCheck: true, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Flint Emergency Pass recovery. Status needs checking. Open Flint to check."
        )

        // Privacy redaction collapses VoiceOver, Lock Screen header icon, and Dynamic Island icons.
        for state in [breakNormal, breakCheckIn, passNormal, passCheckIn] {
            XCTAssertEqual(
                FlintFocusActivityView.accessibilitySummary(
                    state: state, needsCheck: false, privacyRedacted: true,
                    calendar: utcCalendar, timeZone: utcZone, locale: enUS
                ),
                "Flint. Open Flint to check."
            )
            XCTAssertEqual(FlintFocusActivityView.headerSymbol(state: state, privacyRedacted: true), "flame.fill")
            XCTAssertEqual(state.compactLeadingSymbol(stale: false, privacyRedacted: true), "flame.fill")
            XCTAssertEqual(state.minimalSymbol(stale: false, privacyRedacted: true), "flame.fill")
            XCTAssertEqual(state.minimalAccessibilityLabel(stale: false, privacyRedacted: true), "Flint")
            XCTAssertEqual(
                state.expandedCenterAccessibilityLabel(
                    stale: false, privacyRedacted: true,
                    calendar: utcCalendar, timeZone: utcZone, locale: enUS
                ),
                "Flint"
            )
            XCTAssertEqual(
                state.expandedCenterAccessibilityLabel(
                    stale: true, privacyRedacted: true,
                    calendar: utcCalendar, timeZone: utcZone, locale: enUS
                ),
                "Flint"
            )
        }

        // Unredacted Lock Screen header icon, Dynamic Island symbols, and static Expanded Center labels.
        XCTAssertEqual(FlintFocusActivityView.headerSymbol(state: breakNormal, privacyRedacted: false), "timer")
        XCTAssertEqual(FlintFocusActivityView.headerSymbol(state: passNormal, privacyRedacted: false), "key.viewfinder")
        XCTAssertEqual(breakNormal.compactLeadingSymbol(stale: false, privacyRedacted: false), "timer")
        XCTAssertEqual(breakNormal.minimalSymbol(stale: false, privacyRedacted: false), "timer")
        XCTAssertEqual(breakNormal.compactTrailingAccessibilityLabel(stale: false, privacyRedacted: false), "5-minute break")
        XCTAssertEqual(breakCheckIn.compactTrailingAccessibilityLabel(stale: false, privacyRedacted: false), "Check in")
        XCTAssertEqual(breakNormal.minimalAccessibilityLabel(stale: false, privacyRedacted: false), "Flint 5-minute break")
        XCTAssertEqual(
            breakNormal.expandedCenterAccessibilityLabel(
                stale: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Break time left, ends at \(breakEndStr)"
        )
        XCTAssertEqual(
            breakCheckIn.expandedCenterAccessibilityLabel(
                stale: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Check in before \(checkInStr)"
        )
        XCTAssertEqual(
            breakNormal.expandedCenterAccessibilityLabel(
                stale: true, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Open Flint to check"
        )

        XCTAssertEqual(passNormal.compactLeadingSymbol(stale: false, privacyRedacted: false), "key.viewfinder")
        XCTAssertEqual(passNormal.minimalSymbol(stale: false, privacyRedacted: false), "key.viewfinder")
        XCTAssertEqual(passNormal.compactTrailingAccessibilityLabel(stale: false, privacyRedacted: false), "Emergency Pass recovery")
        XCTAssertEqual(passCheckIn.compactTrailingAccessibilityLabel(stale: false, privacyRedacted: false), "Check in")
        XCTAssertEqual(passNormal.minimalAccessibilityLabel(stale: false, privacyRedacted: false), "Flint Emergency Pass recovery")
        XCTAssertEqual(
            passNormal.expandedCenterAccessibilityLabel(
                stale: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Recovery left, resumes around \(passEndStr)"
        )
        XCTAssertEqual(
            passCheckIn.expandedCenterAccessibilityLabel(
                stale: false, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Check in before \(checkInStr)"
        )
        XCTAssertEqual(
            passNormal.expandedCenterAccessibilityLabel(
                stale: true, privacyRedacted: false,
                calendar: utcCalendar, timeZone: utcZone, locale: enUS
            ),
            "Open Flint to check"
        )
    }

    // MARK: - B2: Ordinary break service publishes status on confirm, resumeNow, and natural reconcile

    func testB2_OrdinaryBreakServicePublishesOnConfirmResumeNowAndNaturalReconcile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-la-bp-b2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var wall = now
        var monotonic: TimeInterval = 500
        let clock = FlintClock(now: { wall }, monotonic: { monotonic },
                               bootSessionID: { "boot-b2" }, calendar: { self.utcCalendar })
        let ledger = FlintProtectionLedger(directory: dir, clock: clock,
                                           initializedMarker: { nil }, setInitializedMarker: { _ in })

        let target = FlintBreakScope.Target(kind: .application, token: Data("b2-app-token".utf8))
        let scope = FlintBreakScope(targets: [target])
        let sessionEnd = now.addingTimeInterval(3600)
        var shouldFailApply = false
        var publishCount = 0
        var registeredActivities = Set<String>()

        let service = FlintOrdinaryBreakService(
            ledger: ledger,
            clock: clock,
            transition: { body in body(); return true },
            context: { _, instant in
                let remaining = sessionEnd.timeIntervalSince(instant.wall)
                let logicalEnd = FlintLedgerInstant(wall: sessionEnd,
                                                    monotonic: instant.monotonic + max(0, remaining),
                                                    bootID: instant.bootID)
                let cause = FlintCauseState(causeID: "sess-b2", occurrenceID: "occ-1", revision: 1,
                                            kind: .session, tier: .easy, isActive: remaining > 0, end: sessionEnd)
                let contributor = FlintBreakContributor(cause: cause, selection: .blockList(scope),
                                                        logicalEnd: logicalEnd, timeKnown: true, harder: .init())
                return FlintBreakContext(owners: [.init(contributor, storeName: "flint")])
            },
            register: { record, _ in registeredActivities.insert(record.activityName) },
            registered: { registeredActivities.contains($0) },
            stop: { registeredActivities.remove($0) },
            apply: { _, _, _ in
                if shouldFailApply { throw FlintOrdinaryBreakError.unavailable }
            },
            publish: { publishCount += 1 }
        )

        // Idle reconcile with no grants should not spuriously publish.
        XCTAssertTrue(service.reconcile())
        XCTAssertEqual(publishCount, 0)

        // 1. Confirm break -> publishes status once and projects active break.
        let req1: FlintBreakAuthorization.Request
        switch service.request(scope: scope) {
        case let .confirmation(request): req1 = request
        default: return XCTFail("Expected Easy break confirmation")
        }
        XCTAssertEqual(publishCount, 0)

        let grantID1: String
        switch service.confirm(req1) {
        case let .active(record, _): grantID1 = record.grant.id
        default: return XCTFail("Expected active break after confirm")
        }
        XCTAssertEqual(publishCount, 1)
        let afterConfirm = FlintProtectionStatusSnapshot.OrdinaryBreak.project(
            from: try ledger.peek().get().ordinaryGrants,
            at: FlintLedgerInstant(clock: clock)
        )
        XCTAssertEqual(afterConfirm.ordinaryBreak?.id, grantID1)
        XCTAssertFalse(afterConfirm.isRestoring)

        // 2. resumeNow -> publishes status immediately and clears ordinaryBreak.
        XCTAssertEqual(service.resumeNowOutcome(grantID: grantID1), .ended)
        XCTAssertEqual(publishCount, 2)
        let afterResume = FlintProtectionStatusSnapshot.OrdinaryBreak.project(
            from: try ledger.peek().get().ordinaryGrants,
            at: FlintLedgerInstant(clock: clock)
        )
        XCTAssertNil(afterResume.ordinaryBreak)
        XCTAssertFalse(afterResume.isRestoring)

        // 3. Natural deadline expiry via reconcile -> publishes status immediately and clears ordinaryBreak.
        // Advance past the 10-minute Easy Session Break Budget cooldown before requesting break #2.
        wall = wall.addingTimeInterval(FlintProtectionConstants.easyBreakCooldown)
        monotonic += FlintProtectionConstants.easyBreakCooldown
        let req2: FlintBreakAuthorization.Request
        switch service.request(scope: scope) {
        case let .confirmation(request): req2 = request
        default: return XCTFail("Expected second Easy break confirmation")
        }
        guard case .active = service.confirm(req2) else {
            return XCTFail("Expected second active break after confirm")
        }
        XCTAssertEqual(publishCount, 3)

        wall = wall.addingTimeInterval(305)
        monotonic += 305
        XCTAssertTrue(service.reconcile())
        XCTAssertEqual(publishCount, 4)
        let afterExpiry = FlintProtectionStatusSnapshot.OrdinaryBreak.project(
            from: try ledger.peek().get().ordinaryGrants,
            at: FlintLedgerInstant(clock: clock)
        )
        XCTAssertNil(afterExpiry.ordinaryBreak)
        XCTAssertFalse(afterExpiry.isRestoring)

        // 4. Failed apply on resumeNow still publishes degraded/restoring state immediately.
        // Advance past the 10-minute Easy Session Break Budget cooldown before requesting break #3.
        wall = wall.addingTimeInterval(FlintProtectionConstants.easyBreakCooldown)
        monotonic += FlintProtectionConstants.easyBreakCooldown
        let req3: FlintBreakAuthorization.Request
        switch service.request(scope: scope) {
        case let .confirmation(request): req3 = request
        default: return XCTFail("Expected third Easy break confirmation")
        }
        let grantID3: String
        switch service.confirm(req3) {
        case let .active(record, _): grantID3 = record.grant.id
        default: return XCTFail("Expected third active break after confirm")
        }
        XCTAssertEqual(publishCount, 5)

        shouldFailApply = true
        XCTAssertEqual(service.resumeNowOutcome(grantID: grantID3), .applying)
        XCTAssertEqual(publishCount, 6)
        let whileApplying = FlintProtectionStatusSnapshot.OrdinaryBreak.project(
            from: try ledger.peek().get().ordinaryGrants,
            at: FlintLedgerInstant(clock: clock)
        )
        XCTAssertNil(whileApplying.ordinaryBreak)
        XCTAssertTrue(whileApplying.isRestoring)
    }

    // MARK: - B4: Active ordinary break with applicationPending == true is suppressed as applying

    func testB4_ActiveOrdinaryBreakWithApplicationPendingIsSuppressed() throws {
        let instant = FlintLedgerInstant(wall: now, monotonic: 160, bootID: "boot-1")
        let pendingGrants = try makeGrantState(tier: .harder, grantID: "grant-applying",
                                               ended: nil, applicationPending: true)
        let projection = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: pendingGrants, at: instant)
        XCTAssertNil(projection.ordinaryBreak, "Must not publish active break before native shield release succeeds")
        XCTAssertTrue(projection.isRestoring, "Unapplied active break must project as restoring/applying")

        let activeSession = FlintActiveSession(
            id: "sess-b4", name: "Study", startedAt: now.addingTimeInterval(-600),
            endsAt: now.addingTimeInterval(1800), breakLevel: .harder, monitorName: "m"
        )
        let snap = FlintProtectionStatusBuilder.make(.init(
            now: now, quotaCalendar: utcCalendar, activeSession: .init(activeSession, armed: true),
            authorized: true, pass: .init(eligibility: .available), timeIntegrity: .consistent,
            ordinaryBreak: projection.ordinaryBreak, ordinaryBreakRestoring: projection.isRestoring
        ))
        XCTAssertEqual(snap.state, .degraded)
        XCTAssertNil(snap.ordinaryBreak)
        XCTAssertNil(FlintGlanceActivityPlan.make(FlintGlanceReader.project(snap, at: now),
                                                  optedIn: true, systemEnabled: true, at: now))
    }

    // MARK: - NB1: Expired, unarmed, future-start, or invalid finite sessions never fall through to detached break

    func testNB1_ExpiredUnarmedOrFutureFiniteSessionNeverFallsThroughToDetachedBreak() throws {
        let invalidSessions: [FlintGlanceInput.Session] = [
            makeSession(id: "expired", tier: "Harder", armed: true, startedOffset: -600, endsOffset: -10),
            makeSession(id: "unarmed", tier: "Harder", armed: false, startedOffset: -600, endsOffset: 1800),
            makeSession(id: "future", tier: "Easy", armed: true, startedOffset: 60, endsOffset: 1800),
            .init(id: "other-cause", cause: .other, tier: "Easy", isArmed: true,
                  startedAt: now.addingTimeInterval(-600), endsAt: now.addingTimeInterval(1800)),
            makeSession(id: "", tier: "Easy", armed: true, startedOffset: -600, endsOffset: 1800),
        ]
        for session in invalidSessions {
            let input = FlintGlanceInput(
                protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
                validUntil: now.addingTimeInterval(240), session: session,
                protectionEndsAt: now.addingTimeInterval(1800), next: nil,
                history: emptyHistory, ordinaryBreak: makeOrdinaryBreak(id: "grant-detached", tier: "Easy")
            )
            XCTAssertNil(
                FlintGlanceActivityPlan.make(input, optedIn: true, systemEnabled: true, at: now),
                "Invalid finite session (\(session.id)) must return nil instead of detached break:\(session.id)"
            )
        }

        // Untimed Easy session / non-session rule (session == nil) still produces break:<id>.
        let untimedInput = FlintGlanceInput(
            protection: .enforcing, checkedAt: now.addingTimeInterval(-5),
            validUntil: now.addingTimeInterval(240), session: nil,
            protectionEndsAt: nil, next: nil, history: emptyHistory,
            ordinaryBreak: makeOrdinaryBreak(id: "grant-untimed-nb1", tier: "Easy")
        )
        let untimedPlan = try XCTUnwrap(FlintGlanceActivityPlan.make(untimedInput, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(untimedPlan.sessionID, "break:grant-untimed-nb1")
        XCTAssertEqual(untimedPlan.mode, .ordinaryBreak)
    }

    // MARK: - NB2: Out-of-range finite recovery dates never trap & legacy nil-ID quantizes to 60s buckets

    func testNB2_ExtremeRecoveryDatesNeverTrapAndNilIDQuantizesTo60sBuckets() throws {
        let recoveryUntil = now.addingTimeInterval(3000)
        let extremeDates: [Date] = [
            Date(timeIntervalSince1970: -1e20),
            Date(timeIntervalSince1970: 1e20),
            .distantPast,
            .distantFuture,
        ]
        let expectedFallbackStart = min(now.addingTimeInterval(-5), recoveryUntil.addingTimeInterval(-3600))
        for extreme in extremeDates {
            let input = FlintGlanceStatusAdapter.project(
                version: 1, observedAt: now.addingTimeInterval(-5), validUntil: recoveryUntil,
                state: "suspended", session: nil, enforcingEnds: [], next: nil,
                recoveryUntil: recoveryUntil, degradedReasons: [], history: emptyHistory,
                recoveryID: nil, recoveryStartedAt: extreme, at: now
            )
            let recovery = try XCTUnwrap(input.passRecovery)
            XCTAssertFalse(recovery.id.isEmpty)
            if extreme.timeIntervalSince1970 < -1e12 || extreme.timeIntervalSince1970 > 1e12 {
                XCTAssertEqual(recovery.startedAt, expectedFallbackStart)
            }
            let plan = try XCTUnwrap(FlintGlanceActivityPlan.make(input, optedIn: true, systemEnabled: true, at: now))
            XCTAssertEqual(plan.mode, .emergencyRecovery)
        }

        // Legacy recoveryID == nil with sub-second wall/monotonic drift stays in the same 60s bucket.
        let baseInput = FlintGlanceStatusAdapter.project(
            version: 1, observedAt: now.addingTimeInterval(-5), validUntil: recoveryUntil,
            state: "suspended", session: nil, enforcingEnds: [], next: nil,
            recoveryUntil: recoveryUntil, degradedReasons: [], history: emptyHistory,
            recoveryID: nil, recoveryStartedAt: nil, at: now
        )
        let driftedPlusInput = FlintGlanceStatusAdapter.project(
            version: 1, observedAt: now.addingTimeInterval(-5), validUntil: recoveryUntil.addingTimeInterval(0.7),
            state: "suspended", session: nil, enforcingEnds: [], next: nil,
            recoveryUntil: recoveryUntil.addingTimeInterval(0.7), degradedReasons: [], history: emptyHistory,
            recoveryID: nil, recoveryStartedAt: nil, at: now
        )
        let driftedMinusInput = FlintGlanceStatusAdapter.project(
            version: 1, observedAt: now.addingTimeInterval(-5), validUntil: recoveryUntil.addingTimeInterval(-0.7),
            state: "suspended", session: nil, enforcingEnds: [], next: nil,
            recoveryUntil: recoveryUntil.addingTimeInterval(-0.7), degradedReasons: [], history: emptyHistory,
            recoveryID: nil, recoveryStartedAt: nil, at: now
        )
        let planBase = try XCTUnwrap(FlintGlanceActivityPlan.make(baseInput, optedIn: true, systemEnabled: true, at: now))
        let planPlus = try XCTUnwrap(FlintGlanceActivityPlan.make(driftedPlusInput, optedIn: true, systemEnabled: true, at: now))
        let planMinus = try XCTUnwrap(FlintGlanceActivityPlan.make(driftedMinusInput, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(planBase.sessionID, planPlus.sessionID)
        XCTAssertEqual(planBase.sessionID, planMinus.sessionID)
        XCTAssertFalse(planPlus.mayRequest(lastRequestedSession: planBase.sessionID),
                       "Sub-second drift on legacy nil-ID snapshot must not bypass user dismissal")
    }

    // MARK: - Live Activity Lock Screen Privacy (P1-6, LA-U01..LA-U05)

    @available(iOS 16.1, *)
    private func makePrivacyModeFixtures() -> [(name: String, state: FlintFocusActivityAttributes.ContentState, stale: Bool)] {
        let restEnd = now.addingTimeInterval(300)
        let breakEnd = now.addingTimeInterval(240)
        let passEnd = now.addingTimeInterval(3000)
        let chainEnd = now.addingTimeInterval(1800)

        let baseStates: [(String, FlintFocusActivityAttributes.ContentState)] = [
            ("focus", .init(
                cause: "Deep Work", tier: "Hardcore", startedAt: now.addingTimeInterval(-300),
                endsAt: chainEnd, staleAt: chainEnd, needsCheck: false, mode: .focus
            )),
            ("plannedRest", .init(
                cause: "Deep Work", tier: "Harder", startedAt: now.addingTimeInterval(-300),
                endsAt: chainEnd, staleAt: restEnd, needsCheck: false,
                phase: .rest, phaseEndsAt: restEnd, mode: .plannedRest
            )),
            ("ordinaryBreak", .init(
                cause: "5-min break", tier: "Harder", startedAt: now.addingTimeInterval(-60),
                endsAt: chainEnd, staleAt: breakEnd, needsCheck: false,
                mode: .ordinaryBreak, windowEndsAt: breakEnd
            )),
            ("emergencyRecovery", .init(
                cause: "Emergency Pass", tier: "Recovery", startedAt: now.addingTimeInterval(-600),
                endsAt: passEnd, staleAt: passEnd, needsCheck: false,
                mode: .emergencyRecovery, windowEndsAt: passEnd
            )),
        ]

        var fixtures: [(String, FlintFocusActivityAttributes.ContentState, Bool)] = []
        for (name, state) in baseStates {
            fixtures.append((name, state, false))
            let staleState = FlintFocusActivityAttributes.ContentState(
                cause: state.cause, tier: state.tier, startedAt: state.startedAt,
                endsAt: state.endsAt, staleAt: state.staleAt, needsCheck: true,
                phase: state.phase, phaseEndsAt: state.phaseEndsAt,
                mode: state.mode, windowEndsAt: state.windowEndsAt
            )
            fixtures.append(("\(name)-stale", staleState, true))
        }
        return fixtures
    }

    private func assertColorEqual(_ actual: Color, _ expected: Color,
                                  context: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
            var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            XCTAssertTrue(
                UIColor(actual).resolvedColor(with: traits).getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
                "\(context): failed to resolve actual color", file: file, line: line
            )
            XCTAssertTrue(
                UIColor(expected).resolvedColor(with: traits).getRed(&r2, green: &g2, blue: &b2, alpha: &a2),
                "\(context): failed to resolve expected color", file: file, line: line
            )
            XCTAssertEqual(r1, r2, accuracy: 0.001, "\(context) red (\(style.rawValue))", file: file, line: line)
            XCTAssertEqual(g1, g2, accuracy: 0.001, "\(context) green (\(style.rawValue))", file: file, line: line)
            XCTAssertEqual(b1, b2, accuracy: 0.001, "\(context) blue (\(style.rawValue))", file: file, line: line)
            XCTAssertEqual(a1, a2, accuracy: 0.001, "\(context) alpha (\(style.rawValue))", file: file, line: line)
        }
    }

    // LA-U01: Header symbol collapses to flame.fill for all 4 modes x stale when privacy redacted.
    func testLAU01_HeaderSymbolCollapsesToFlameFillWhenPrivacyRedacted() {
        guard #available(iOS 16.1, *) else { return }
        let fixtures = makePrivacyModeFixtures()
        XCTAssertEqual(fixtures.count, 8)
        for fixture in fixtures {
            XCTAssertEqual(
                FlintFocusActivityView.headerSymbol(state: fixture.state, privacyRedacted: true),
                "flame.fill",
                "Redacted headerSymbol must return flame.fill for \(fixture.name)"
            )
            let expectedUnlocked: String
            switch fixture.state.effectiveMode {
            case .focus: expectedUnlocked = "flame.fill"
            case .plannedRest: expectedUnlocked = "pause.circle.fill"
            case .ordinaryBreak: expectedUnlocked = "timer"
            case .emergencyRecovery: expectedUnlocked = "key.viewfinder"
            }
            XCTAssertEqual(
                FlintFocusActivityView.headerSymbol(state: fixture.state, privacyRedacted: false),
                expectedUnlocked,
                "Unlocked headerSymbol mismatch for \(fixture.name)"
            )
        }
    }

    // LA-U02: Lock Screen and Dynamic Island trailing tints stay neutral when privacy redacted.
    func testLAU02_TrailingTintsStayNeutralWhenPrivacyRedactedAndDistinctWhenUnlocked() {
        guard #available(iOS 16.1, *) else { return }
        for fixture in makePrivacyModeFixtures() {
            // Redacted: zero emberText orange leak across all 4 modes x stale.
            assertColorEqual(
                FlintFocusActivityView.headerTrailingTint(state: fixture.state, privacyRedacted: true),
                FlintBrand.bone,
                context: "Lock Screen redacted tint (\(fixture.name))"
            )
            assertColorEqual(
                DynamicIslandExpandedTrailingView.tint(for: fixture.state, privacyRedacted: true),
                FlintBrand.mist,
                context: "DI Expanded Trailing redacted tint (\(fixture.name))"
            )

            // Unlocked: break/recovery uses emberText as specified.
            let expectedLockScreenUnlocked = fixture.state.isBreakOrRecovery ? FlintBrand.emberText : FlintBrand.bone
            assertColorEqual(
                FlintFocusActivityView.headerTrailingTint(state: fixture.state, privacyRedacted: false),
                expectedLockScreenUnlocked,
                context: "Lock Screen unlocked tint (\(fixture.name))"
            )
            let expectedDIUnlocked = fixture.state.isEmergencyRecovery ? FlintBrand.emberText : FlintBrand.mist
            assertColorEqual(
                DynamicIslandExpandedTrailingView.tint(for: fixture.state, privacyRedacted: false),
                expectedDIUnlocked,
                context: "DI Expanded Trailing unlocked tint (\(fixture.name))"
            )
        }
    }

    // LA-U03: VoiceOver labels evaluate privacyRedacted BEFORE stale across all 4 modes x freshness.
    func testLAU03_VoiceOverLabelsEvaluatePrivacyBeforeStaleAcrossAllModes() {
        guard #available(iOS 16.1, *) else { return }
        for fixture in makePrivacyModeFixtures() {
            XCTAssertEqual(
                FlintFocusActivityView.accessibilitySummary(
                    state: fixture.state, needsCheck: fixture.stale, privacyRedacted: true
                ),
                "Flint. Open Flint to check.",
                "Lock Screen VoiceOver mismatch for \(fixture.name)"
            )
            XCTAssertEqual(
                fixture.state.expandedCenterAccessibilityLabel(stale: fixture.stale, privacyRedacted: true),
                "Flint",
                "DI Expanded Center VoiceOver must prioritize privacyRedacted before stale for \(fixture.name)"
            )
            XCTAssertEqual(
                fixture.state.compactTrailingAccessibilityLabel(stale: fixture.stale, privacyRedacted: true),
                "Flint",
                "DI Compact Trailing VoiceOver mismatch for \(fixture.name)"
            )
            XCTAssertEqual(
                fixture.state.minimalAccessibilityLabel(stale: fixture.stale, privacyRedacted: true),
                "Flint",
                "DI Minimal VoiceOver mismatch for \(fixture.name)"
            )

            if fixture.stale {
                XCTAssertEqual(
                    fixture.state.expandedCenterAccessibilityLabel(stale: true, privacyRedacted: false),
                    "Open Flint to check",
                    "Unlocked stale DI Expanded Center mismatch for \(fixture.name)"
                )
                XCTAssertEqual(
                    fixture.state.compactTrailingAccessibilityLabel(stale: true, privacyRedacted: false),
                    "Open Flint to check",
                    "Unlocked stale DI Compact Trailing mismatch for \(fixture.name)"
                )
                XCTAssertEqual(
                    fixture.state.minimalAccessibilityLabel(stale: true, privacyRedacted: false),
                    "Open Flint to check",
                    "Unlocked stale DI Minimal mismatch for \(fixture.name)"
                )
            }
        }
    }

    // LA-U04: Compact Leading and Minimal symbols collapse to flame.fill for all 4 modes x stale.
    func testLAU04_CompactLeadingAndMinimalSymbolsCollapseToFlameFillWhenPrivacyRedacted() {
        guard #available(iOS 16.1, *) else { return }
        let fixtures = makePrivacyModeFixtures()
        XCTAssertEqual(fixtures.count, 8)
        for fixture in fixtures {
            XCTAssertEqual(
                fixture.state.compactLeadingSymbol(stale: fixture.stale, privacyRedacted: true),
                "flame.fill",
                "Redacted compactLeadingSymbol mismatch for \(fixture.name)"
            )
            XCTAssertEqual(
                fixture.state.minimalSymbol(stale: fixture.stale, privacyRedacted: true),
                "flame.fill",
                "Redacted minimalSymbol mismatch for \(fixture.name)"
            )
        }
    }

    // LA-U05: Static source audit for unconditional .privacySensitive(), zero raw FlintBrand.ember,
    // and privacy-before-stale ordering in Live Activity surfaces.
    func testLAU05_StaticSourceAuditUnconditionalPrivacySensitiveAndZeroRawEmber() throws {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let viewURL = iosRoot.appendingPathComponent("GlanceShared/FlintFocusActivityView.swift")
        let liveURL = iosRoot.appendingPathComponent("Extensions/FlintWidgetsExtension/FlintFocusLiveActivity.swift")

        let stripComments: (String) -> String = { source in
            source
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
        }

        let viewCode = stripComments(try String(contentsOf: viewURL, encoding: .utf8))
        let liveCode = stripComments(try String(contentsOf: liveURL, encoding: .utf8))

        // Zero conditional .privacySensitive(state.isBreakOrRecovery) or any conditional argument.
        for (name, code) in [("FlintFocusActivityView.swift", viewCode), ("FlintFocusLiveActivity.swift", liveCode)] {
            XCTAssertFalse(
                code.contains(".privacySensitive(state.isBreakOrRecovery)"),
                "\(name) must not use conditional .privacySensitive(state.isBreakOrRecovery)"
            )
            let conditionalSensitive = code
                .components(separatedBy: ".privacySensitive(")
                .dropFirst()
                .filter { !$0.hasPrefix(")") }
            XCTAssertTrue(
                conditionalSensitive.isEmpty,
                "\(name) must only use unconditional .privacySensitive()"
            )
            XCTAssertTrue(
                code.contains(".privacySensitive()"),
                "\(name) must retain unconditional .privacySensitive() defense-in-depth"
            )
        }

        // Zero raw FlintBrand.ember (only FlintBrand.emberText) on adaptive Light ground in FlintFocusActivityView.swift.
        let rawEmberMatches = viewCode
            .components(separatedBy: "FlintBrand.ember")
            .dropFirst()
            .filter { !$0.hasPrefix("Text") }
        XCTAssertTrue(
            rawEmberMatches.isEmpty,
            "FlintFocusActivityView.swift must never use raw FlintBrand.ember on Light ground"
        )

        // Verify tint helper delegation and AX5 wrapping guards remain wired.
        XCTAssertTrue(viewCode.contains("Self.headerTrailingTint("))
        XCTAssertTrue(viewCode.contains(".fixedSize(horizontal: false, vertical: true)"))
        XCTAssertTrue(liveCode.contains("DynamicIslandExpandedTrailingView(state:"))
        XCTAssertTrue(liveCode.contains("if isPrivacyRedacted || stale"))
        XCTAssertTrue(liveCode.contains("if isPrivacyRedacted {\n            Image(systemName: \"ellipsis\")"))
    }
}
