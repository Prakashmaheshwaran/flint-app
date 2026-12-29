#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import XCTest
import AppIntents
import CryptoKit
import DeviceActivity
import FamilyControls
import ManagedSettings
@testable import Flint
@testable import FlintCore

final class FlintStatusIntentAndReapplyTests: XCTestCase {
    private let baseWall = Date(timeIntervalSince1970: 1_800_000_000)

    private func instant(offset: TimeInterval = 0, boot: String = "boot-status") -> FlintLedgerInstant {
        FlintLedgerInstant(wall: baseWall.addingTimeInterval(offset), monotonic: 10_000 + offset, bootID: boot)
    }

    private func makeClock(at now: FlintLedgerInstant) -> FlintClock {
        FlintClock(
            now: { now.wall },
            monotonic: { now.monotonic },
            bootSessionID: { now.bootID },
            calendar: {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: 0)!
                return cal
            }
        )
    }

    private func makeValidOrdinaryGrants(
        at now: FlintLedgerInstant,
        sessionID: String = "sess-break",
        level: BreakLevel = .easy
    ) throws -> (FlintOrdinaryGrantState, FlintOrdinaryGrantState.Record) {
        var grants = FlintOrdinaryGrantState()
        let operationID = "\(grants.generation):\(UUID().uuidString)"
        let scope = FlintBreakScope(targets: [.init(kind: .application, token: Data([1]))])
        let cause = FlintCauseState(
            causeID: sessionID,
            occurrenceID: "occ-1",
            revision: 0,
            kind: .session,
            tier: level,
            isActive: true,
            end: nil
        )
        let contributor = FlintBreakContributor(
            cause: cause,
            selection: .blockList(scope),
            logicalEnd: level == .easy ? nil : FlintLedgerInstant(
                wall: now.wall.addingTimeInterval(1800),
                monotonic: now.monotonic + 1800,
                bootID: now.bootID
            ),
            timeKnown: true
        )
        let authority = try FlintBreakAuthority(contributor: contributor, storeName: "flint")
        let grant = FlintBreakGrant(
            id: UUID().uuidString,
            operationID: operationID,
            scope: scope,
            causes: [.init(cause)],
            acceptedAt: now,
            deadline: FlintLedgerInstant(
                wall: now.wall.addingTimeInterval(300),
                monotonic: now.monotonic + 300,
                bootID: now.bootID
            )
        )
        var record = FlintOrdinaryGrantState.Record(grant: grant, authorities: [authority])
        record.applicationPending = false
        grants.records = [record]
        grants.acceptedOperations.insert(operationID)
        XCTAssertTrue(grants.isValid, "Test fixture must construct a valid FlintOrdinaryGrantState")
        return (grants, record)
    }

    private func makeLedgerState(
        onBreak: Bool = false,
        recovering: Bool = false,
        at now: FlintLedgerInstant
    ) throws -> FlintLedgerState {
        var state = FlintLedgerState(initializedAt: baseWall)
        if onBreak {
            let (grants, _) = try makeValidOrdinaryGrants(at: now)
            state.ordinaryGrants = grants
        }
        if recovering {
            let passSession = makeSession(id: "sess-recovered", level: .hardcore, endsAt: now.wall.addingTimeInterval(1800))
            state.pass.usage = .used
            state.pass.checkpoint = now
            state.pass.recoveryRemaining = 3600
            state.pass.cooldownRemaining = 7 * 86400
            state.pass.lastOperationID = "op-pass-1"
            state.passLimitThresholds = [:]
            state.passSuppressedFocusOwners = []
            var rec = FlintPassRecovery(
                operationID: "op-pass-1",
                at: now,
                scope: FlintPassScope(revision: "rev-0", sessions: [passSession], rules: [], stores: ["flint"]),
                carrierName: "\(FlintEmergencyPassController.carrierPrefix)\(UUID().uuidString)"
            )
            rec.releasePending = false
            rec.eventPending = false
            state.emergencyRecovery = rec
        }
        return state
    }

    private func makeSession(
        id: String = "sess-\(UUID().uuidString)",
        name: String = "Focus",
        level: BreakLevel = .easy,
        endsAt: Date? = nil,
        naturalEndObservedAt: Date? = nil
    ) -> FlintActiveSession {
        FlintActiveSession(
            id: id,
            name: name,
            startedAt: baseWall.addingTimeInterval(-300),
            endsAt: endsAt,
            breakLevel: level,
            monitorName: "flint.session.test",
            monotonicStart: 9_700,
            bootSessionID: "boot-status",
            contractVersion: FlintActiveSession.currentContractVersion,
            plannedDuration: endsAt.map { $0.timeIntervalSince(baseWall.addingTimeInterval(-300)) },
            naturalEndObservedAt: naturalEndObservedAt
        )
    }

    // MARK: - STAT-U01..U06 (Read-Only Check Focus Status AppIntent)

    /// STAT-U01 / P2-3: `GetFocusStatusIntent` is NOT in `FlintShortcuts.appShortcuts` (verified
    /// via `preparedIntent -> intent` runtime types and `shortTitle` `LocalizedStringResource.key`,
    /// never via vacuous `String(reflecting: AppShortcut)`).
    func testGetFocusStatusIntentMetadataAndSpotlightExclusionSTATU01() {
        let shortcuts = FlintShortcuts.appShortcuts
        XCTAssertEqual(shortcuts.count, 3)

        var intentTypeIDs: [ObjectIdentifier] = []
        var shortTitleKeys: [String] = []
        for shortcut in shortcuts {
            let mirror = Mirror(reflecting: shortcut)
            if let prepared = mirror.children.first(where: { $0.label == "preparedIntent" })?.value,
               let concreteIntent = Mirror(reflecting: prepared).children.first(where: { $0.label == "intent" })?.value {
                intentTypeIDs.append(ObjectIdentifier(type(of: concreteIntent)))
            }
            if let titleResource = mirror.children.first(where: { $0.label == "shortTitle" })?.value as? LocalizedStringResource {
                shortTitleKeys.append(titleResource.key)
            }
        }

        XCTAssertEqual(intentTypeIDs.count, 3, "Mirror must extract all 3 concrete AppShortcut intent types")
        XCTAssertTrue(intentTypeIDs.contains(ObjectIdentifier(StartSessionIntent.self)))
        XCTAssertTrue(intentTypeIDs.contains(ObjectIdentifier(StartPomodoroIntent.self)))
        XCTAssertTrue(intentTypeIDs.contains(ObjectIdentifier(StartDelayedBlockIntent.self)))
        XCTAssertFalse(intentTypeIDs.contains(ObjectIdentifier(StopSessionIntent.self)))
        XCTAssertFalse(intentTypeIDs.contains(ObjectIdentifier(GetFocusStatusIntent.self)))

        XCTAssertEqual(
            Set(shortTitleKeys),
            Set(["Start Session", "Start Pomodoro", "Start Delayed Block"])
        )
        XCTAssertFalse(shortTitleKeys.contains("Check Focus Status"))
        XCTAssertFalse(GetFocusStatusIntent.openAppWhenRun)
        XCTAssertEqual(GetFocusStatusIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        if #available(iOS 17.0, *) {
            XCTAssertTrue(GetFocusStatusIntent.isDiscoverable)
        }
    }

    /// STAT-U02: `FlintFocusStatusSnapshot.read(...)` across idle, timed Easy/Harder/Hardcore,
    /// open-ended Easy, active 5-min break, and active Emergency Pass recovery.
    func testFocusStatusSnapshotMatrixAndSpokenDialogsSTATU02() throws {
        let now = instant()
        let end = baseWall.addingTimeInterval(1800)
        let endText = end.formatted(date: .omitted, time: .shortened)
        let baseState = try makeLedgerState(at: now)
        let breakState = try makeLedgerState(onBreak: true, at: now)
        let recoveryState = try makeLedgerState(recovering: true, at: now)

        // 1. Idle
        let idle = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(baseState) }
        )
        XCTAssertEqual(idle, FlintFocusStatusSnapshot(
            isActive: false, strictness: nil, endsAt: nil, isOnBreak: false, isEmergencyRecovery: false
        ))
        XCTAssertEqual(idle.spokenDialog, "No focus session is running right now.")

        // 2. Timed Easy / Harder / Hardcore
        let timedCases: [(BreakLevel, SessionBreakLevel, String)] = [
            (.easy, .easy, "An Easy focus session is running until \(endText)."),
            (.harder, .harder, "A Harder focus session is running until \(endText)."),
            (.hardcore, .hardcore, "A Hardcore focus session is running until \(endText)."),
        ]
        for (level, expectedLevel, expectedDialog) in timedCases {
            let snap = try FlintFocusStatusSnapshot.read(
                at: now,
                pinStorageState: { .notSet },
                loadActiveSession: { makeSession(level: level, endsAt: end) },
                hasActiveSessionRecord: { true },
                peekLedger: { .success(baseState) }
            )
            XCTAssertEqual(snap.isActive, true)
            XCTAssertEqual(snap.strictness, expectedLevel)
            XCTAssertEqual(snap.endsAt, end)
            XCTAssertEqual(snap.isOnBreak, false)
            XCTAssertEqual(snap.isEmergencyRecovery, false)
            XCTAssertEqual(snap.spokenDialog, expectedDialog)
        }

        // 3. Open-ended Easy
        let openEnded = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { makeSession(level: .easy, endsAt: nil) },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(baseState) }
        )
        XCTAssertEqual(openEnded.isActive, true)
        XCTAssertEqual(openEnded.strictness, .easy)
        XCTAssertNil(openEnded.endsAt)
        XCTAssertEqual(openEnded.spokenDialog, "An Easy focus session is running until you stop it.")

        // 4. Active 5-minute break (timed Harder & open-ended Easy)
        let timedBreak = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { makeSession(level: .harder, endsAt: end) },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(breakState) }
        )
        XCTAssertTrue(timedBreak.isActive)
        XCTAssertTrue(timedBreak.isOnBreak)
        XCTAssertEqual(timedBreak.spokenDialog, "A Harder focus session is on a break. The session runs until \(endText).")

        let openBreak = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { makeSession(level: .easy, endsAt: nil) },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(breakState) }
        )
        XCTAssertTrue(openBreak.isActive)
        XCTAssertTrue(openBreak.isOnBreak)
        XCTAssertEqual(openBreak.spokenDialog, "An Easy focus session is on a break.")

        // 5. Active Emergency Pass recovery
        let recovery = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(recoveryState) }
        )
        XCTAssertFalse(recovery.isActive)
        XCTAssertTrue(recovery.isEmergencyRecovery)
        XCTAssertEqual(recovery.spokenDialog, "Emergency Pass recovery is active. Protection is paused temporarily.")
    }

    /// STAT-U03: Active session named "Private Therapy" with App Lock PIN `.set(_)` succeeds
    /// with generic status and never leaks "Private Therapy" in dialog or entity.
    func testFocusStatusWithPINSetNeverLeaksCustomSessionNameSTATU03() throws {
        let now = instant()
        let end = baseWall.addingTimeInterval(1800)
        let baseState = try makeLedgerState(at: now)
        let pinRecord = FlintPINRecord(
            version: 2,
            algorithm: .pbkdf2SHA256,
            hash: String(repeating: "b", count: 64),
            salt: "0123456789abcdef0123456789abcdef",
            iterations: 100_000
        )
        let snapshot = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .set(pinRecord) },
            loadActiveSession: { makeSession(name: "Private Therapy", level: .hardcore, endsAt: end) },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(baseState) }
        )
        let entity = FlintFocusStatusEntity(snapshot: snapshot)
        XCTAssertTrue(entity.isActive)
        XCTAssertEqual(entity.strictness, .hardcore)
        XCTAssertEqual(entity.endsAt, end)
        XCTAssertFalse(snapshot.spokenDialog.contains("Private Therapy"))
        XCTAssertFalse(String(reflecting: entity).contains("Private Therapy"))
    }

    /// STAT-U04: Failed `ledger.peek()` OR `pinStorageState == .unavailable` throws
    /// `FlintFocusStatusError.unavailable` and never reports idle (`isActive == false`).
    func testFocusStatusFailsClosedWhenLedgerOrPINStorageUnavailableSTATU04() throws {
        let now = instant()
        let baseState = try makeLedgerState(at: now)

        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .unavailable },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(baseState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
            XCTAssertEqual(
                (error as? LocalizedError)?.errorDescription,
                "Flint couldn’t read its protection state right now. Open Flint to check."
            )
        }

        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .failure(.busy) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(at: now, store: nil, ledger: nil)) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }
    }

    /// P1-1 (`F1-a..e`): Fails closed on corrupt `flint.activeSession`, missing UserDefaults vs
    /// applied `sessionAuthority`, `.installing` generation, stripped v3 authority, unapplied
    /// Emergency Pass recovery, invalid `ordinaryGrants`, and invalid observation; tombstoned
    /// lingering UserDefaults projects to idle; `isEmergencyRecovery == true` never reports active.
    func testFocusStatusFailClosedAuthorityAndRecoveryInvariantsP11() throws {
        let now = instant()
        let end = baseWall.addingTimeInterval(1800)
        let session = makeSession(id: "sess-auth", level: .hardcore, endsAt: end)

        // F1-a: Corrupt `flint.activeSession` bytes (record present, decode returns nil) -> unavailable.
        let idleState = try makeLedgerState(at: now)
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(idleState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // F1-b: Missing/unreadable UserDefaults while ledger `sessionAuthority` proves live applied session.
        var appliedState = try makeLedgerState(at: now)
        appliedState.sessionAuthority?.adopt(session)
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(appliedState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // F1-b (installing): In-flight `.installing` generation fails closed.
        var installingState = try makeLedgerState(at: now)
        try installingState.sessionAuthority?.install(
            session,
            selection: Data([1]),
            source: .manual,
            operationID: "op-install-1",
            fingerprint: "fp-1",
            expectedRevision: 0,
            at: now
        )
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { session },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(installingState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // F1-b (v3 missing authority): v3 ledger with stripped `sessionAuthority == nil` fails closed.
        var strippedState = try makeLedgerState(at: now)
        strippedState.sessionAuthority = nil
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(strippedState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // F1-c: Stale UserDefaults lingering after ledger terminal tombstone -> projected idle.
        var tombstonedState = try makeLedgerState(at: now)
        tombstonedState.sessionAuthority?.adopt(session)
        try tombstonedState.sessionAuthority?.terminate(session, outcome: .stopped, route: "pass", at: now.wall)
        let tombstonedSnap = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { session },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(tombstonedState) }
        )
        XCTAssertFalse(tombstonedSnap.isActive)
        XCTAssertNil(tombstonedSnap.strictness)
        XCTAssertNil(tombstonedSnap.endsAt)

        // F1-d (1): Unapplied Emergency Pass recovery (`releasePending == true`) fails closed.
        var pendingRecoveryState = try makeLedgerState(recovering: true, at: now)
        let passScope = FlintPassScope(
            revision: "rev-1",
            sessions: [session],
            rules: [],
            stores: ["flint"]
        )
        var recovery = FlintPassRecovery(
            operationID: "op-pass-1",
            at: now,
            scope: passScope,
            carrierName: "\(FlintEmergencyPassController.carrierPrefix)\(UUID().uuidString)"
        )
        pendingRecoveryState.passLimitThresholds = [:]
        pendingRecoveryState.passSuppressedFocusOwners = []
        pendingRecoveryState.emergencyRecovery = recovery
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(pendingRecoveryState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // F1-d (2): Applied recovery (`isRecovering == true`, release/event applied) NEVER reports
        // `isActive == true` or `isOnBreak == true` even if a legacy session record is present.
        recovery.releasePending = false
        recovery.eventPending = false
        var appliedRecoveryState = try makeLedgerState(onBreak: true, recovering: true, at: now)
        appliedRecoveryState.passLimitThresholds = [:]
        appliedRecoveryState.passSuppressedFocusOwners = []
        appliedRecoveryState.emergencyRecovery = recovery
        let recoveringSnap = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { session },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(appliedRecoveryState) }
        )
        XCTAssertTrue(recoveringSnap.isEmergencyRecovery)
        XCTAssertFalse(recoveringSnap.isActive)
        XCTAssertNil(recoveringSnap.strictness)
        XCTAssertNil(recoveringSnap.endsAt)
        XCTAssertFalse(recoveringSnap.isOnBreak)

        // F1-d (3): Recovery window ended (`isRecovering == false`) but `resumePending == true` -> fails closed.
        let afterRecovery = instant(offset: 4_000)
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: afterRecovery,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(appliedRecoveryState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // F1-e: Invalid `ordinaryGrants` (record missing matching authority/operation) fails closed.
        var badGrantsState = try makeLedgerState(at: now)
        var badGrants = FlintOrdinaryGrantState()
        let badCause = FlintCauseState(
            causeID: "bad", occurrenceID: "occ", revision: 0,
            kind: .session, tier: .easy, isActive: true, end: nil
        )
        let badGrant = FlintBreakGrant(
            id: "g-bad",
            operationID: "not-a-valid-op",
            scope: FlintBreakScope(targets: [.init(kind: .application, token: Data([1]))]),
            causes: [.init(badCause)],
            acceptedAt: now,
            deadline: FlintLedgerInstant(wall: now.wall.addingTimeInterval(300), monotonic: now.monotonic + 300, bootID: now.bootID)
        )
        badGrants.records = [FlintOrdinaryGrantState.Record(grant: badGrant, authorities: [])]
        badGrantsState.ordinaryGrants = badGrants
        XCTAssertFalse(badGrants.isValid)
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(badGrantsState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // Invalid observation instant (`monotonic < 0`) fails closed.
        let invalidNow = FlintLedgerInstant(wall: baseWall, monotonic: -5, bootID: "boot-status")
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: invalidNow,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(idleState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }
    }

    /// P2-R1: Selectively corrupted `ledger.json` with `pass.usage == .used` and either
    /// `pass.recoveryRemaining > 0` or `pass.lastOperationID != nil` (without an `emergencyRecovery`
    /// outbox) fails closed (`FlintFocusStatusError.unavailable`), while a fresh `.pendingImport`
    /// ledger stays unaffected.
    func testFocusStatusCorruptedPassWithoutOutboxFailsClosedWhilePendingImportStaysHealthyP2R1() throws {
        let now = instant()

        // 1. Corrupted pass: `usage == .used` + `recoveryRemaining > 0` without `emergencyRecovery`.
        var corruptRecoveryState = try makeLedgerState(at: now)
        corruptRecoveryState.pass.usage = .used
        corruptRecoveryState.pass.checkpoint = now
        corruptRecoveryState.pass.recoveryRemaining = 1800
        corruptRecoveryState.pass.cooldownRemaining = 7 * 86400
        corruptRecoveryState.pass.lastOperationID = nil
        corruptRecoveryState.emergencyRecovery = nil
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(corruptRecoveryState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // 2. Corrupted pass: `usage == .used` + `lastOperationID != nil` without `emergencyRecovery`.
        var corruptOpState = try makeLedgerState(at: now)
        corruptOpState.pass.usage = .used
        corruptOpState.pass.checkpoint = now
        corruptOpState.pass.recoveryRemaining = 0
        corruptOpState.pass.cooldownRemaining = 7 * 86400
        corruptOpState.pass.lastOperationID = "op-missing-outbox"
        corruptOpState.emergencyRecovery = nil
        XCTAssertThrowsError(try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(corruptOpState) }
        )) { error in
            XCTAssertEqual(error as? FlintFocusStatusError, .unavailable)
        }

        // 3. Fresh `.pendingImport` ledger remains healthy (idle and active session reads succeed).
        let pendingImportState = FlintLedgerState(initializedAt: baseWall)
        XCTAssertEqual(pendingImportState.pass.usage, .pendingImport)
        let pendingIdle = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            peekLedger: { .success(pendingImportState) }
        )
        XCTAssertFalse(pendingIdle.isActive)
        XCTAssertFalse(pendingIdle.isEmergencyRecovery)

        let session = makeSession(id: "sess-pending-import", level: .easy, endsAt: baseWall.addingTimeInterval(1800))
        let pendingActive = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { session },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(pendingImportState) }
        )
        XCTAssertTrue(pendingActive.isActive)
        XCTAssertEqual(pendingActive.strictness, .easy)
        XCTAssertFalse(pendingActive.isEmergencyRecovery)
    }

    /// P1-2 (`F2-a`, `F2-b`): Active session liveness and `endsAt` follow ADR-012 §9 logical clock
    /// (`!isLogicallyExpired(clock:)` and `stableLogicalEnd(clock:)`), resisting same-boot wall jumps.
    func testFocusStatusUsesLogicalClockAcrossWallClockJumpsP12() throws {
        // 60-minute Hardcore session started 5 minutes ago (55 minutes = 3300s remaining).
        let recordedEnd = baseWall.addingTimeInterval(3300)
        let session = makeSession(id: "sess-clock", level: .hardcore, endsAt: recordedEnd)
        let baseState = try makeLedgerState(at: instant())

        // F2-a: Same-boot forward wall jump (+2h) while 55 minutes remain monotonically.
        // Must STILL report active Hardcore and return logical end (`now.wall + 3300s`), not idle.
        let jumpedForward = FlintLedgerInstant(
            wall: baseWall.addingTimeInterval(7200),
            monotonic: 10_000,
            bootID: "boot-status"
        )
        let forwardSnap = try FlintFocusStatusSnapshot.read(
            at: jumpedForward,
            pinStorageState: { .notSet },
            loadActiveSession: { session },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(baseState) }
        )
        let expectedLogicalEnd = session.stableLogicalEnd(clock: makeClock(at: jumpedForward))
        XCTAssertTrue(forwardSnap.isActive)
        XCTAssertEqual(forwardSnap.strictness, .hardcore)
        XCTAssertEqual(forwardSnap.endsAt, expectedLogicalEnd)
        XCTAssertNotEqual(forwardSnap.endsAt, recordedEnd)
        XCTAssertEqual(forwardSnap.endsAt, jumpedForward.wall.addingTimeInterval(3300))

        // F2-b: Same-boot backward wall rollback AFTER monotonic expiry (4000s > 3600s elapsed).
        // Wall is still before `recordedEnd`, yet logically expired -> must report idle.
        let rolledBackAfterExpiry = FlintLedgerInstant(
            wall: baseWall.addingTimeInterval(600),
            monotonic: 13_700,
            bootID: "boot-status"
        )
        let expiredSnap = try FlintFocusStatusSnapshot.read(
            at: rolledBackAfterExpiry,
            pinStorageState: { .notSet },
            loadActiveSession: { session },
            hasActiveSessionRecord: { true },
            peekLedger: { .success(baseState) }
        )
        XCTAssertFalse(expiredSnap.isActive)
        XCTAssertNil(expiredSnap.strictness)
        XCTAssertNil(expiredSnap.endsAt)
    }

    /// STAT-U05: `FlintFocusStatusSnapshot.read(...)` performs zero writes, zero reconciles,
    /// and zero ledger mutations.
    func testFocusStatusReadPerformsZeroWritesOrMutationsSTATU05() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-stat-u05-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suite = "FlintStatusIntentReadOnlyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = instant()
        let clock = makeClock(at: now)
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: {
                guard let seconds = defaults.object(forKey: FlintProtectionLedger.initializedMarkerKey) as? Double else {
                    return nil
                }
                return Date(timeIntervalSince1970: seconds)
            },
            setInitializedMarker: { date in
                defaults.set(date.timeIntervalSince1970, forKey: FlintProtectionLedger.initializedMarkerKey)
            },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )
        _ = try ledger.read().get()
        let ledgerURL = dir.appendingPathComponent("ledger.json")
        let ledgerBefore = try Data(contentsOf: ledgerURL)

        let store = FlintGroupStore(projectionDefaults: defaults)
        let session = makeSession(name: "Focus", level: .harder, endsAt: baseWall.addingTimeInterval(1200))
        store.saveActiveSession(session)
        let defaultsBefore = defaults.dictionaryRepresentation().keys.sorted()
        let sessionBefore = defaults.data(forKey: "flint.activeSession")

        let snap = try FlintFocusStatusSnapshot.read(at: now, store: store, ledger: ledger)
        XCTAssertTrue(snap.isActive)
        XCTAssertEqual(snap.strictness, .harder)
        XCTAssertEqual(try Data(contentsOf: ledgerURL), ledgerBefore, "STAT-U05: read must not mutate ledger")
        XCTAssertEqual(defaults.data(forKey: "flint.activeSession"), sessionBefore, "STAT-U05: read must not mutate store")
        XCTAssertEqual(defaults.dictionaryRepresentation().keys.sorted(), defaultsBefore)
    }

    /// STAT-U06: Expired session (`endsAt < now` or `naturalEndObservedAt != nil`) reports
    /// `isActive == false`, `strictness == nil`, `endsAt == nil` without mutating store.
    func testFocusStatusExpiredOrNaturallyEndedSessionReportsIdleWithoutMutatingSTATU06() throws {
        let now = instant()
        let baseState = try makeLedgerState(at: now)
        let suite = "FlintStatusIntentExpiredTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FlintGroupStore(projectionDefaults: defaults)

        // 1. Logically expired (endsAt <= now, plannedDuration <= elapsed)
        let pastSession = makeSession(level: .hardcore, endsAt: baseWall.addingTimeInterval(-60))
        store.saveActiveSession(pastSession)
        let rawBefore1 = defaults.data(forKey: "flint.activeSession")
        let snap1 = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { store.loadActiveSession() },
            hasActiveSessionRecord: { store.hasActiveSessionRecord() },
            peekLedger: { .success(baseState) }
        )
        XCTAssertFalse(snap1.isActive)
        XCTAssertNil(snap1.strictness)
        XCTAssertNil(snap1.endsAt)
        XCTAssertEqual(defaults.data(forKey: "flint.activeSession"), rawBefore1, "STAT-U06: must not mutate store")

        // 2. naturalEndObservedAt != nil
        let endedSession = makeSession(
            level: .easy,
            endsAt: baseWall.addingTimeInterval(600),
            naturalEndObservedAt: baseWall.addingTimeInterval(-5)
        )
        store.saveActiveSession(endedSession)
        let rawBefore2 = defaults.data(forKey: "flint.activeSession")
        let snap2 = try FlintFocusStatusSnapshot.read(
            at: now,
            pinStorageState: { .notSet },
            loadActiveSession: { store.loadActiveSession() },
            hasActiveSessionRecord: { store.hasActiveSessionRecord() },
            peekLedger: { .success(baseState) }
        )
        XCTAssertFalse(snap2.isActive)
        XCTAssertNil(snap2.strictness)
        XCTAssertNil(snap2.endsAt)
        XCTAssertEqual(defaults.data(forKey: "flint.activeSession"), rawBefore2, "STAT-U06: must not mutate store")
    }

    // MARK: - SYNC-U01..U04 (Monotonic Re-apply Active Rules)

    /// SYNC-U01: `FlintProtectionTrigger.manualRepair` sets `reappliesOpenLimitShields == true`,
    /// reconciles all layers, updates `observation.observedAt`, and posts `.flintProtectionReconciled`.
    @MainActor
    func testManualRepairTriggerReappliesOpenLimitShieldsAndPostsNotificationSYNCU01() async throws {
        XCTAssertTrue(FlintProtectionTrigger.manualRepair.reappliesOpenLimitShields)
        XCTAssertTrue(FlintProtectionTrigger.launch.reappliesOpenLimitShields)
        XCTAssertFalse(FlintProtectionTrigger.foreground.reappliesOpenLimitShields)

        var seenTriggers: [FlintProtectionTrigger] = []
        var openLimitReappliedShields: Bool?
        var persisted: FlintProtectionObservation?
        var notificationCount = 0
        let token = NotificationCenter.default.addObserver(
            forName: .flintProtectionReconciled, object: nil, queue: nil
        ) { _ in notificationCount += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        let probeTime = baseWall.addingTimeInterval(123)
        struct SpyLayer: FlintProtectionLayer {
            let domain: String
            let onRun: (FlintProtectionTrigger) -> FlintArmingHealth.DomainReport
            func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
                onRun(trigger)
            }
        }
        let openLayer = FlintOpenLimitProtectionLayer { reapply in
            openLimitReappliedShields = reapply
            return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
        }
        let reconciler = FlintProtectionReconciler(
            layers: [
                SpyLayer(domain: "schedules") { trigger in
                    seenTriggers.append(trigger)
                    return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
                },
                openLayer
            ],
            now: { probeTime },
            persist: { persisted = $0 }
        )

        let obs = await reconciler.reconcile(trigger: .manualRepair)
        XCTAssertEqual(seenTriggers, [.manualRepair])
        XCTAssertEqual(openLimitReappliedShields, true)
        XCTAssertEqual(obs.trigger, .manualRepair)
        XCTAssertEqual(obs.observedAt, probeTime)
        XCTAssertEqual(persisted, obs)
        XCTAssertEqual(notificationCount, 1)
    }

    /// SYNC-U02 / P1-3: Real `FlintCore` reconcile paths (`FlintSessionController.reconcile()`,
    /// `FlintOpenLimitsController.reload(reapplyShields: true, allowHostDeletes: true)`, and
    /// `FlintUsageCooldownController.reconcile(reconcileRemovalGuard: false)`) executed under
    /// `FlintProtectionReconciler.reconcile(trigger: .manualRepair)` against shared test `defaults`,
    /// `store`, and `ledger` never end/shorten an active session or reset spent Easy break budgets,
    /// spent Open credits, or active usage cooldowns.
    @MainActor
    func testManualRepairNeverResetsSpentCountersOrWeakensActiveSessionSYNCU02() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-sync-u02-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suite = "FlintSyncU02Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = instant()
        let clock = makeClock(at: now)
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: {
                guard let seconds = defaults.object(forKey: FlintProtectionLedger.initializedMarkerKey) as? Double else {
                    return nil
                }
                return Date(timeIntervalSince1970: seconds)
            },
            setInitializedMarker: { date in
                defaults.set(date.timeIntervalSince1970, forKey: FlintProtectionLedger.initializedMarkerKey)
            },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )

        let activeSession = makeSession(id: "sess-monotonic", level: .easy, endsAt: baseWall.addingTimeInterval(3600))
        let cooldownSelection = try JSONEncoder().encode(FamilyActivitySelection())
        var cooldownRule = FlintUsageCooldownRule(
            id: "cd-1", name: "Social", selectionData: cooldownSelection,
            usageMinutes: 5, cooldownMinutes: 25, now: now
        )
        cooldownRule.cooling = true
        cooldownRule.cooldownEnd = now.wall.addingTimeInterval(25 * 60)
        cooldownRule.anchor = now
        cooldownRule.carried = 0

        try ledger.transaction { state in
            state.sessionAuthority?.adopt(activeSession)
            var grants = FlintOrdinaryGrantState()
            grants.easyBudgets = [
                activeSession.id: .init(
                    sessionID: activeSession.id,
                    consumedCount: 2,
                    cooldownRemaining: 600,
                    checkpoint: now
                )
            ]
            state.ordinaryGrants = grants
            state.openCredits.availability = .ready
            state.openCredits.quotaZone = "UTC"
            state.openCredits.periodStart = baseWall
            state.openCredits.checkpoint = now
            state.openCredits.trustedWall = now.wall
            state.openCredits.resetRemaining = 3600
            state.openCredits.counters = [
                "app:test": .init(targetKey: "app:test", periodStart: baseWall, used: 3)
            ]
            state.openCredits.knownTargets = ["app:test"]
            state.openCredits.enrolled = true
            state.usageCooldowns = FlintUsageCooldownState(rules: [cooldownRule])
        }.get()

        let store = FlintGroupStore(projectionDefaults: defaults)
        store.saveActiveSession(activeSession)
        store.saveSessionSelection(FamilyActivitySelection(), sessionID: activeSession.id)

        let shield = SyncTestShield()
        let registrar = SyncTestSessionRegistrar()
        registrar.registered.insert(activeSession.monitorName)
        let sessionEnv = FlintSessionEnvironment(
            store: { store },
            shield: shield,
            webRestrictions: SyncTestWebRestrictions(),
            registrar: registrar,
            isAuthorized: { true },
            clock: clock,
            healthDefaults: { defaults },
            ledger: { ledger },
            publishStatus: {},
            transitionLock: { FlintSessionTransitionLock(directory: dir, timeout: 0.25) },
            monitorLockTimeout: 1,
            wait: { _ in },
            reconcileEmergencyPass: { true },
            prepareNewSession: { _ in .success(()) },
            recoveryGate: { .enforcing },
            captureRemovalGuard: { false },
            removalGuardOffPending: { false },
            reconcileRemovalGuard: {}
        )

        let center = SyncTestActivityCenter()
        var recordedReports: [String: FlintArmingHealth.DomainReport] = [:]
        var openShieldApplyCalls = 0
        var openRuleEnv = FlintRuleReloadEnvironment(
            defaults: defaults,
            center: center,
            clearStore: { _ in },
            applyOpenShield: { _ in
                openShieldApplyCalls += 1
                return true
            },
            record: { domain, report in
                recordedReports[domain] = report
            },
            loadHealth: { store.loadArmingHealth() },
            reconcileOpenCredits: {},
            clock: clock,
            ledger: { ledger },
            lockDirectory: dir,
            validateSelection: { _, _ in nil },
            recoveryDirectory: dir,
            existingWebStores: { false },
            reconcileRemovalGuard: {}
        )
        openRuleEnv.withTransitionBoundary = { body in body(); return true }

        let openRule = FlintOpenLimitRule(
            id: "open-1",
            name: "Feeds",
            opensAllowed: 5,
            breakLevel: .harder,
            enabled: true
        )
        XCTAssertEqual(
            FlintOpenLimitsController(environment: openRuleEnv, selectionIssue: { _ in nil })
                .upsert(openRule, creating: true),
            .applied
        )
        let openShieldAppliesBeforeRepair = openShieldApplyCalls

        var usageMonitors: [String: FlintUsageCooldownRegistration.MonitorSpec] = [:]
        var usageShields: [String: Data] = [:]
        let usageEnv = FlintUsageEngineEnvironment(
            ledger: { ledger },
            clock: clock,
            wait: { _ in },
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { Set(usageMonitors.keys) },
            hasMonitorEvent: { activity, event in usageMonitors[activity]?.eventMinutes[event] != nil },
            ensureMonitor: { spec, _ in
                usageMonitors[spec.name] = spec
                return true
            },
            stopMonitors: { names in
                for name in names { usageMonitors.removeValue(forKey: name) }
            },
            applyShield: { storeName, data in
                if let data { usageShields[storeName] = data }
                else { usageShields.removeValue(forKey: storeName) }
                return true
            },
            publishStatus: {},
            recordHealth: { domain, report in recordedReports[domain] = report }
        )

        var sessionReconciled = false
        var openReloadSawReapply: Bool?
        var usageReconciled = false

        struct RealLayer: FlintProtectionLayer {
            let domain: String
            let run: (FlintProtectionTrigger) -> FlintArmingHealth.DomainReport
            func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
                run(trigger)
            }
        }

        let reconciler = FlintProtectionReconciler(
            layers: [
                RealLayer(domain: "session") { _ in
                    sessionReconciled = true
                    let controller = FlintSessionController(environment: sessionEnv)
                    let recovery = controller.reconcile()
                    return FlintSessionProtectionReport.make(
                        active: controller.activeSession,
                        recovery: recovery,
                        health: FlintSessionHealth.load(from: defaults),
                        observedActivities: Array(registrar.registered),
                        hasActiveSessionRecord: store.hasActiveSessionRecord(),
                        scheduleIsCurrent: true,
                        now: now.wall
                    )
                },
                FlintOpenLimitProtectionLayer { reapply in
                    openReloadSawReapply = reapply
                    FlintOpenLimitsController(environment: openRuleEnv, selectionIssue: { _ in nil })
                        .reload(reapplyShields: reapply, allowHostDeletes: true)
                    return recordedReports["openLimits"]
                        ?? .init(enabled: 1, attempted: 1, armed: 1, failures: [])
                },
                RealLayer(domain: "usageCooldowns") { _ in
                    usageReconciled = true
                    return FlintUsageCooldownController(environment: usageEnv)
                        .reconcile(reconcileRemovalGuard: false)
                }
            ],
            now: { now.wall },
            persist: { _ in }
        )

        XCTAssertTrue(
            store.isProtectionStateReadable(),
            "SYNC-U02: defaults-backed init marker must make FlintGroupStore.isProtectionStateReadable() true"
        )
        let obs = await reconciler.reconcile(trigger: .manualRepair)

        XCTAssertTrue(sessionReconciled, "SYNC-U02: real FlintSessionController.reconcile must execute")
        XCTAssertEqual(obs.domains["session"]?.recordUnreadable, false)
        XCTAssertEqual(obs.domains["session"]?.rearmFailed, false)
        XCTAssertEqual(obs.domains["session"]?.armed, 1)
        XCTAssertEqual(obs.domains["session"]?.failures, [])
        XCTAssertEqual(
            shield.appliedBlockLists.count,
            1,
            "SYNC-U02: real FlintSessionController.reconcile must re-apply active session shield"
        )
        XCTAssertEqual(openReloadSawReapply, true, "SYNC-U02: manualRepair must pass reapplyShields == true")
        XCTAssertGreaterThan(openShieldApplyCalls, openShieldAppliesBeforeRepair, "SYNC-U02: Open Limit reload must re-apply shield")
        XCTAssertTrue(usageReconciled, "SYNC-U02: real FlintUsageCooldownController.reconcile must execute")
        XCTAssertEqual(shield.clearCount, 0, "SYNC-U02: manualRepair must not clear active session shields")
        XCTAssertNotNil(usageShields[cooldownRule.storeName], "SYNC-U02: active usage cooldown shield must stay armed")

        let afterSession = try XCTUnwrap(store.loadActiveSession())
        XCTAssertEqual(afterSession.id, activeSession.id)
        XCTAssertEqual(afterSession.endsAt, activeSession.endsAt)
        let afterState = try ledger.peek().get()
        XCTAssertEqual(afterState.ordinaryGrants?.easyBudgets?[activeSession.id]?.consumedCount, 2)
        XCTAssertEqual(afterState.ordinaryGrants?.easyBudgets?[activeSession.id]?.cooldownRemaining, 600)
        XCTAssertEqual(afterState.openCredits.counters["app:test"]?.used, 3)
        XCTAssertEqual(afterState.usageCooldowns?.rules.first?.cooling, true)
        XCTAssertEqual(afterState.usageCooldowns?.rules.first?.cooldownEnd, cooldownRule.cooldownEnd)
    }

    /// SYNC-U03 / P2-1 (`F3`): `SettingsReapplyPresentation` states for unauthorized,
    /// `notAuthorized == true` report, busy/unreadable storage, Emergency Pass recovery
    /// (`suspendedUntil != nil`), historical `session.lastAttempt` parity with `evidenceHealthy`,
    /// passive refresh vs active re-apply progress gating, domain failure, and healthy completion.
    func testSettingsReapplyPresentationStatesSYNCU03() {
        let checkedAt = baseWall.addingTimeInterval(60)
        let timeText = checkedAt.formatted(date: .omitted, time: .shortened)
        let healthyObs = FlintProtectionObservation(
            observedAt: checkedAt,
            trigger: .manualRepair,
            domains: ["schedules": .init(enabled: 1, attempted: 1, armed: 1, failures: [])]
        )

        XCTAssertEqual(SettingsReapplyPresentation.lastCheckedLine(observation: nil), "Not checked yet")
        XCTAssertEqual(
            SettingsReapplyPresentation.lastCheckedLine(observation: healthyObs),
            "Last checked: \(timeText)"
        )

        // Passive refresh (`showsRecheckProgress == false`, `isCheckInProgress == true`) keeps
        // button disabled WITHOUT flashing "Re-applying rules…".
        XCTAssertEqual(SettingsReapplyPresentation.buttonTitle(isRunning: true, healthy: true), "Re-applying rules…")
        XCTAssertEqual(SettingsReapplyPresentation.buttonTitle(isRunning: false, healthy: true), "Re-apply active rules")
        XCTAssertEqual(SettingsReapplyPresentation.buttonTitle(isRunning: false, healthy: false), "Check & re-apply rules")

        XCTAssertTrue(SettingsReapplyPresentation.isButtonDisabled(isRunning: false, allowsScreenTime: false))
        XCTAssertTrue(SettingsReapplyPresentation.isButtonDisabled(isRunning: true, allowsScreenTime: true))
        XCTAssertFalse(SettingsReapplyPresentation.isButtonDisabled(isRunning: false, allowsScreenTime: true))

        XCTAssertEqual(
            SettingsReapplyPresentation.disabledAccessibilityHint(
                allowsScreenTime: false, isReapplying: false, isCheckInProgress: false
            ),
            "Allow Screen Time access in Settings before re-applying rules."
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.disabledAccessibilityHint(
                allowsScreenTime: true, isReapplying: true, isCheckInProgress: true
            ),
            "Re-applying active rules now."
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.disabledAccessibilityHint(
                allowsScreenTime: true, isReapplying: false, isCheckInProgress: true
            ),
            "Checking protection status now."
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.disabledAccessibilityHint(
                allowsScreenTime: true, isReapplying: false, isCheckInProgress: false
            ),
            ""
        )

        // 1. Unauthorized (`allowsScreenTime == false` OR domain `notAuthorized == true`)
        let unauthExpected = SettingsReapplyFeedback(
            text: "Screen Time access is off. Turn it on in Settings, then re-apply active rules.",
            isError: true
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: healthyObs, allowsScreenTime: false, storageReadable: true
            ),
            unauthExpected
        )
        let domainUnauthObs = FlintProtectionObservation(
            observedAt: checkedAt,
            trigger: .manualRepair,
            domains: ["session": .init(enabled: 1, attempted: 0, armed: 0, failures: [], notAuthorized: true)]
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: domainUnauthObs, allowsScreenTime: true, storageReadable: true
            ),
            unauthExpected
        )

        // 2. Unreadable / busy storage (`storageReadable == false` OR recovery failure OR `.unavailable`)
        let unreadableExpected = SettingsReapplyFeedback(
            text: "Couldn’t read saved rules right now. Your existing blocks weren’t changed. Try again in a moment.",
            isError: true
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: healthyObs, allowsScreenTime: true, storageReadable: false
            ),
            unreadableExpected
        )
        let busyRecoveryObs = FlintProtectionObservation(
            observedAt: checkedAt,
            trigger: .manualRepair,
            domains: ["schedules": .init(attempted: 0, failures: [
                .init(activityName: "schedules", reason: "Saved schedules need recovery. Try again.")
            ])]
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: busyRecoveryObs, allowsScreenTime: true, storageReadable: true
            ),
            unreadableExpected
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: healthyObs, allowsScreenTime: true, storageReadable: true, recovery: .unavailable
            ),
            unreadableExpected
        )

        // 2b. P3-R2: Emergency Pass recovery still finishing (`recovery == .applying`)
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: healthyObs,
                allowsScreenTime: true,
                storageReadable: true,
                recovery: .applying
            ),
            SettingsReapplyFeedback(
                text: "Emergency Pass recovery is still finishing. Try again in a moment.",
                isError: true
            )
        )

        // 3. F3: Emergency Pass recovery (`suspendedUntil != nil` / `.paused`) must NEVER claim
        // "Active rules re-applied…".
        let resumeAt = baseWall.addingTimeInterval(3600)
        let resumeText = resumeAt.formatted(date: .omitted, time: .shortened)
        let suspendedObs = FlintProtectionObservation(
            observedAt: checkedAt,
            trigger: .manualRepair,
            domains: ["schedules": .init(enabled: 1, attempted: 0, armed: 0, failures: [], suspendedUntil: resumeAt)]
        )
        let pausedFeedback = SettingsReapplyPresentation.feedbackMessage(
            observation: suspendedObs,
            allowsScreenTime: true,
            storageReadable: true,
            recovery: .paused(resumeAt)
        )
        XCTAssertFalse(pausedFeedback.isError)
        XCTAssertFalse(pausedFeedback.text.contains("Active rules re-applied"))
        XCTAssertEqual(
            pausedFeedback.text,
            "Protection is paused for Emergency Pass recovery until \(resumeText). Active rules weren’t re-applied."
        )
        // Even if `recovery` is nil while domain reports `suspendedUntil != nil`, never false-succeed.
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: suspendedObs,
                allowsScreenTime: true,
                storageReadable: true,
                recovery: nil
            ),
            pausedFeedback
        )
        // Stale `suspendedUntil` while `recovery == .enforcing` matches `evidenceHealthy` -> needs attention.
        let staleSuspendedFeedback = SettingsReapplyPresentation.feedbackMessage(
            observation: suspendedObs,
            allowsScreenTime: true,
            storageReadable: true,
            recovery: .enforcing
        )
        XCTAssertEqual(staleSuspendedFeedback, SettingsReapplyFeedback(
            text: "Some rules still need attention. Review the items above.",
            isError: true
        ))

        // 4. Historical `session.lastAttempt` parity with `evidenceHealthy`:
        // Idle (`activeSession == false`) ignores historical `session.lastAttempt`, while an active
        // session with a current issue flags attention.
        let historicalAttemptObs = FlintProtectionObservation(
            observedAt: checkedAt,
            trigger: .manualRepair,
            domains: ["session": .init(enabled: 0, attempted: 0, armed: 0, failures: [
                .init(activityName: "session.lastAttempt", reason: "Old start refused")
            ])]
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: historicalAttemptObs,
                allowsScreenTime: true,
                storageReadable: true,
                recovery: .enforcing,
                activeSession: false,
                sessionHasCurrentIssue: false
            ),
            SettingsReapplyFeedback(
                text: "Active rules re-applied. Last checked at \(timeText).",
                isError: false
            )
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: historicalAttemptObs,
                allowsScreenTime: true,
                storageReadable: true,
                recovery: .enforcing,
                activeSession: true,
                sessionHasCurrentIssue: true
            ),
            SettingsReapplyFeedback(
                text: "Some rules still need attention. Review the items above.",
                isError: true
            )
        )

        // 5. Domain failure
        let failedObs = FlintProtectionObservation(
            observedAt: checkedAt,
            trigger: .manualRepair,
            domains: ["limits": .init(enabled: 1, attempted: 1, armed: 0, failures: [
                .init(activityName: "limit.1", reason: "Monitor failed")
            ])]
        )
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: failedObs, allowsScreenTime: true, storageReadable: true
            ),
            SettingsReapplyFeedback(
                text: "Some rules still need attention. Review the items above.",
                isError: true
            )
        )

        // 6. Healthy completion
        XCTAssertEqual(
            SettingsReapplyPresentation.feedbackMessage(
                observation: healthyObs, allowsScreenTime: true, storageReadable: true, recovery: .enforcing
            ),
            SettingsReapplyFeedback(
                text: "Active rules re-applied. Last checked at \(timeText).",
                isError: false
            )
        )
    }

    // MARK: - CNT-U01..U02 & P2-2 / P2-4 (Post-Spend, Observer, Contention & Refusal Refresh)

    /// CNT-U01 / P2-2 / P2-4: Exercises production `.activeGrant(remainingBreaks: nil)` -> post-break
    /// `.easyCooldown` transition, `.flintProtectionConfigurationChanged` observer delivery (external
    /// refresh vs no redundant double refresh on self-post), transient `.busy` contention preserving
    /// freshly confirmed `ordinaryBreak`, and preview refresh on `.refused(.easyCooldown/.easyBudgetExhausted)`.
    @MainActor
    func testSessionViewModelBreakLifecycleObserverAndBusyContentionCNTU01() async throws {
        let now = instant()
        let session = makeSession(level: .easy, endsAt: baseWall.addingTimeInterval(3600))
        let (_, record) = try makeValidOrdinaryGrants(at: now, sessionID: session.id, level: .easy)
        let testCenter = NotificationCenter()

        var statusReadCount = 0
        var currentPreview = FlintOrdinaryBreakPreview(
            kind: .confirm,
            message: "Confirm up to 5 minutes of access to this session’s targets.",
            statusLine: "3 breaks left · 5 min each",
            remainingBreaks: 3
        )
        var currentStatus = FlintOrdinaryBreakStatus()

        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            observeConfigurationChanges: true,
            notificationCenter: testCenter,
            breakStatus: {
                statusReadCount += 1
                return currentStatus
            },
            breakPreview: { currentPreview }
        )
        vm.sessionClock = makeClock(at: now)
        vm.refreshBreakStatus()
        XCTAssertEqual(vm.breakPreview.remainingBreaks, 3)
        XCTAssertEqual(vm.breakCooldownRemainingCount, 3)
        let readsAfterInitial = statusReadCount

        var configChangeCount = 0
        let token = testCenter.addObserver(
            forName: .flintProtectionConfigurationChanged, object: nil, queue: nil
        ) { _ in configChangeCount += 1 }
        defer { testCenter.removeObserver(token) }

        // 1. Production `.activeGrant` (`remainingBreaks: nil`) immediately upon `applyBreak(.active)`,
        // without triggering a redundant second `refreshBreakStatus()` from self-posted notification.
        currentStatus = FlintOrdinaryBreakStatus(record: record)
        currentPreview = FlintOrdinaryBreakPreview(
            kind: .activeGrant,
            message: "A break is already active",
            statusLine: nil,
            remainingBreaks: nil
        )
        vm.applyBreak(.active(record, remaining: 300))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(vm.ordinaryBreak?.grant.id, record.grant.id)
        XCTAssertEqual(vm.breakPreview.kind, .activeGrant)
        XCTAssertNil(vm.breakPreview.remainingBreaks)
        XCTAssertEqual(configChangeCount, 1)
        XCTAssertEqual(statusReadCount, readsAfterInitial + 1, "Self-posted config change must not trigger redundant double refresh")

        // 2. External `.flintProtectionConfigurationChanged` (e.g. monitor ends break) delivers
        // through the production Combine observer and projects `.easyCooldown(remainingBreaks: 2)`.
        currentStatus = FlintOrdinaryBreakStatus()
        currentPreview = FlintOrdinaryBreakPreview(
            kind: .easyCooldown(remaining: 600, remainingBreaks: 2),
            message: "Next break in 10:00 · 2 breaks left",
            statusLine: "Next break in 10:00 · 2 breaks left",
            remainingBreaks: 2
        )
        testCenter.post(name: .flintProtectionConfigurationChanged, object: nil)
        for _ in 0..<10 where vm.breakPreview.remainingBreaks != 2 {
            await Task.yield()
        }
        XCTAssertNil(vm.ordinaryBreak)
        XCTAssertEqual(vm.breakPreview.remainingBreaks, 2)
        XCTAssertEqual(vm.breakCooldownRemainingCount, 2)
        XCTAssertGreaterThan(vm.breakCooldownRemaining, 0)

        // 3. Transient `.busy` contention during `applyBreak(.active)` preserves freshly confirmed
        // `ordinaryBreak` and `breakRemaining` (never hiding "Resume now").
        currentStatus = FlintOrdinaryBreakStatus(record: nil)
        currentPreview = .unavailable
        vm.applyBreak(.active(record, remaining: 295))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(vm.ordinaryBreak?.grant.id, record.grant.id)
        XCTAssertEqual(vm.breakRemaining, 295, accuracy: 0.001)
        XCTAssertEqual(vm.breakPreview, .unavailable)
        XCTAssertNil(vm.breakCooldownRemainingCount)

        // 3b. P3-R1: Split-read (`status.record == nil`, `preview.kind == .activeGrant`) also
        // preserves freshly confirmed `ordinaryBreak` and `breakRemaining`.
        currentStatus = FlintOrdinaryBreakStatus(record: nil)
        currentPreview = FlintOrdinaryBreakPreview(
            kind: .activeGrant,
            message: "A break is already active",
            statusLine: nil,
            remainingBreaks: nil
        )
        vm.applyBreak(.active(record, remaining: 290))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(vm.ordinaryBreak?.grant.id, record.grant.id)
        XCTAssertEqual(vm.breakRemaining, 290, accuracy: 0.001)
        XCTAssertEqual(vm.breakPreview.kind, .activeGrant)
        XCTAssertNil(vm.breakCooldownRemainingCount)

        // 4. `.refused(.easyCooldown)` and `.refused(.easyBudgetExhausted)` refresh stale preview.
        currentStatus = FlintOrdinaryBreakStatus()
        currentPreview = FlintOrdinaryBreakPreview(
            kind: .easyCooldown(remaining: 420, remainingBreaks: 1),
            message: "Next break in 07:00 · 1 break left",
            statusLine: "Next break in 07:00 · 1 break left",
            remainingBreaks: 1
        )
        vm.applyBreak(.refused(.easyCooldown(420)))
        XCTAssertEqual(vm.breakPreview.remainingBreaks, 1)
        XCTAssertEqual(vm.breakCooldownRemainingCount, 1)
        XCTAssertGreaterThan(vm.breakCooldownRemaining, 0)

        currentPreview = FlintOrdinaryBreakPreview(
            kind: .easyBudgetExhausted,
            message: "No breaks left this session",
            statusLine: "No breaks left this session",
            remainingBreaks: 0
        )
        vm.applyBreak(.refused(.easyBudgetExhausted))
        XCTAssertEqual(vm.breakPreview.kind, .easyBudgetExhausted)
        XCTAssertEqual(vm.breakCooldownRemainingCount, 0)
        XCTAssertEqual(vm.breakCooldownRemaining, 0)
    }

    /// CNT-U02: When `readBreakPreview()` returns `.unavailable`, `refreshBreakStatus()` clears
    /// cached `breakCooldownRemainingCount` (`nil`) instead of retaining a stale pre-spend count.
    @MainActor
    func testSessionViewModelClearsStaleBreakCountWhenUnavailableCNTU02() {
        let session = makeSession(level: .easy, endsAt: baseWall.addingTimeInterval(3600))
        var currentPreview = FlintOrdinaryBreakPreview(
            kind: .confirm,
            message: "Confirm up to 5 minutes of access to this session’s targets.",
            statusLine: "2 breaks left · 5 min each",
            remainingBreaks: 2
        )
        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { FlintOrdinaryBreakStatus() },
            breakPreview: { currentPreview }
        )
        vm.refreshBreakStatus()
        XCTAssertEqual(vm.breakPreview.remainingBreaks, 2)
        XCTAssertEqual(vm.breakCooldownRemainingCount, 2)

        // Storage becomes unreadable -> must clear cached count to nil and surface .unavailable.
        currentPreview = .unavailable
        vm.refreshBreakStatus()
        XCTAssertEqual(vm.breakPreview, FlintOrdinaryBreakPreview.unavailable)
        XCTAssertNil(vm.breakCooldownRemainingCount)
        XCTAssertEqual(vm.breakCooldownRemaining, 0)
    }
}

// MARK: - Isolated Test Doubles for SYNC-U02 Real FlintCore Reconcile Paths

private final class SyncTestShield: FlintSessionShielding {
    var clearCount = 0
    var appliedBlockLists: [FamilyActivitySelection] = []
    var appliedAllowLists: [FamilyActivitySelection] = []

    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        FlintSelectionCounts(
            applications: selection.applicationTokens.count,
            categories: selection.categoryTokens.count,
            webDomains: selection.webDomainTokens.count
        )
    }

    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        FlintSessionTargets(
            applications: Set(selection.applicationTokens.map(AnyHashable.init)),
            categories: Set(selection.categoryTokens.map(AnyHashable.init)),
            webDomains: Set(selection.webDomainTokens.map(AnyHashable.init))
        )
    }

    func fingerprint(of selection: FamilyActivitySelection) -> String {
        let data = (try? JSONEncoder().encode(selection)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func applyBlockList(_ selection: FamilyActivitySelection) throws {
        appliedBlockLists.append(selection)
    }

    func applyAllowList(_ selection: FamilyActivitySelection) throws {
        appliedAllowLists.append(selection)
    }

    func clear() {
        clearCount += 1
    }

    func retainsAppliedSettings() -> Bool {
        !appliedBlockLists.isEmpty || !appliedAllowLists.isEmpty
    }
}

private final class SyncTestSessionRegistrar: FlintSessionActivityRegistering {
    var registered: Set<String> = []
    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        registered.insert(name)
    }
    func stopMonitoring(_ names: [String]) {
        for name in names { registered.remove(name) }
    }
    func registeredActivityNames() -> Set<String> { registered }
}

private final class SyncTestWebRestrictions: FlintSessionWebRestricting {
    func prepareReplacement(_ next: FlintActiveSession, replacing previous: FlintActiveSession?, clock: FlintClock) -> Bool { true }
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class SyncTestActivityCenter: FlintActivityRegistering {
    var held: [DeviceActivityName: (schedule: DeviceActivitySchedule, events: [DeviceActivityEvent.Name: DeviceActivityEvent])] = [:]
    var activities: [DeviceActivityName] { Array(held.keys) }
    func schedule(for name: DeviceActivityName) -> DeviceActivitySchedule? { held[name]?.schedule }
    func events(for name: DeviceActivityName) -> [DeviceActivityEvent.Name: DeviceActivityEvent] { held[name]?.events ?? [:] }
    func startMonitoring(
        _ name: DeviceActivityName,
        during schedule: DeviceActivitySchedule,
        events: [DeviceActivityEvent.Name: DeviceActivityEvent]
    ) throws {
        held[name] = (schedule, events)
    }
    func stopMonitoring(_ names: [DeviceActivityName]) {
        for name in names { held.removeValue(forKey: name) }
    }
}
#endif
