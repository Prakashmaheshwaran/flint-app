#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import XCTest
import AppIntents
import FamilyControls
import DeviceActivity
import ManagedSettings
@testable import Flint
@testable import FlintCore

/// Regression tests for Batch 5B Anti-Bypass Hardening (Scout 0780b7ba):
///  - P1-2: Harder friction escalation (`committedCount`) cannot be laundered back to 0 / 60s
///    by starting a dominating Harder replacement (via Today UI or Shortcuts).
///  - P1-5: Hardcore Shortcuts decouple Hardcore start confirmation from running-session
///    replacement confirmation so replacing an active session always asks explicitly.
///  - P1-6: Adjacent handover `freezeOccurrences` paths (`mutate`, `discardDeletes`, monitor)
///    apply newly active observed siblings before clearing ended siblings, and
///    `drainSchedules` / `needsRepair` never arm shields for unmonitored rules.
///  - P1-8: Crash recovery between `save(all)` (disabling/deleting/ending a rule) and
///    `finish()` clears orphaned shields in `FlintRuleMonitor` and controller `reload()`
///    without ever clearing an active replacement owner's shared store.
final class FlintBatch5BAntiBypassTests: XCTestCase {

    // MARK: - P1-2: Harder friction laundering via dominating replacement

    func testDominatingHarderReplacementPreservesCommittedCountAndWaitAcrossUIAndShortcuts() throws {
        let h = try Session5BHarness()
        defer { h.tearDown() }
        let appA = try h.appSelection("social")
        let appAB = try h.appSelection("social", "video")

        // Start a Harder session and commit 1 weakening wait -> committedCount = 1 (next wait = 300s).
        let s1 = try h.controller.startBlockNow(
            selection: appA, duration: 30 * 60, breakLevel: .harder,
            origin: .appUI, confirmed: true
        )
        try h.ledger().transaction { state in
            state.harder[s1.id] = .init(committedCount: 1)
        }.get()
        XCTAssertEqual(h.controller.requestStop(route: .manualStop, confirmed: false), .waiting(remaining: 300))
        h.controller.cancelPendingStop()

        // Dominating Harder replacement via Today UI (longer duration + superset apps).
        let s2 = try h.controller.startBlockNow(
            selection: appAB, duration: 60 * 60, breakLevel: .harder,
            origin: .appUI, replacing: true, confirmed: true
        )
        XCTAssertNotEqual(s2.id, s1.id)
        XCTAssertEqual(try h.ledger().peek().get().harder[s2.id]?.committedCount, 1,
                       "dominating Harder replacement must preserve committedCount=1")
        XCTAssertNil(try h.ledger().peek().get().harder[s1.id],
                     "superseded session's stale harder entry is cleaned once replacement is applied")
        XCTAssertEqual(h.controller.requestStop(route: .manualStop, confirmed: false), .waiting(remaining: 300),
                       "stop wait after dominating replacement must remain 300s, not launder back to 60s")
        h.controller.cancelPendingStop()

        // Escalate to committedCount = 2 (900s wait), then replace via Shortcuts (dominating Harder).
        try h.ledger().transaction { state in
            state.harder[s2.id] = .init(committedCount: 2)
        }.get()
        let shortcutReq = FlintSessionRequest(durationMinutes: 90, breakLevel: .harder, name: "Focus")
        let s3 = try FlintShortcutsRunner.start(
            shortcutReq, confirmed: true, replacing: true, controller: h.controller,
            selectionResolver: { _ in appAB }, pinStorageState: { .notSet }
        )
        XCTAssertNotEqual(s3.id, s2.id)
        XCTAssertEqual(try h.ledger().peek().get().harder[s3.id]?.committedCount, 2,
                       "dominating Harder Shortcut replacement must preserve committedCount=2")
        XCTAssertEqual(h.controller.requestStop(route: .manualStop, confirmed: false), .waiting(remaining: 900),
                       "stop wait after dominating Shortcut replacement must remain 900s, not launder back to 60s")

        // Failed shield apply rollback keeps s3's committedCount intact.
        enum ShieldFault: Error { case denied }
        h.shield.failApply = ShieldFault.denied
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appAB, duration: 120 * 60, breakLevel: .harder,
            origin: .appUI, replacing: true, confirmed: true
        ))
        h.shield.failApply = nil
        XCTAssertEqual(h.store.active?.id, s3.id)
        XCTAssertEqual(try h.ledger().peek().get().harder[s3.id]?.committedCount, 2)

        // Genuine completion resets Harder friction so a brand-new later session starts from 0 (60s).
        h.advance(90 * 60 + 5)
        h.controller.finishIfExpired()
        XCTAssertNil(h.store.active)
        let s4 = try h.controller.startBlockNow(
            selection: appA, duration: 30 * 60, breakLevel: .harder,
            origin: .appUI, confirmed: true
        )
        XCTAssertNil(try h.ledger().peek().get().harder[s4.id])
        XCTAssertEqual(h.controller.requestStop(route: .manualStop, confirmed: false), .waiting(remaining: 60))

        // Legacy Codable round-trip remains backward-compatible.
        let legacyJSON = Data(#"{"id":"legacy-1","name":"Focus","startedAt":1800000000,"endsAt":1800001800,"breakLevel":"harder","monitorName":"flint.session.legacy"}"#.utf8)
        let decoded = try JSONDecoder().decode(FlintActiveSession.self, from: legacyJSON)
        XCTAssertEqual(decoded.id, "legacy-1")
        XCTAssertEqual(decoded.breakLevel, .harder)
    }

    func testAfterStartCommitCrashRecoveryPreservesHarderFrictionAndCleansAbandonedLegacyReplacement() throws {
        enum Crash: Error { case afterCommit }

        // 1. Crash right after start commit (before projection/shield/markApplied):
        //    recovery completes installation, preserves carried-forward committedCount=1 on the
        //    new session, and cleans up the superseded session's Harder entry.
        do {
            let h = try Session5BHarness()
            defer { h.tearDown() }
            let appA = try h.appSelection("social")
            let appAB = try h.appSelection("social", "video")

            let s1 = try h.controller.startBlockNow(
                selection: appA, duration: 30 * 60, breakLevel: .harder,
                origin: .appUI, confirmed: true
            )
            try h.ledger().transaction { state in
                state.harder[s1.id] = .init(committedCount: 1)
            }.get()

            h.afterStartCommit = { throw Crash.afterCommit }
            XCTAssertThrowsError(try h.controller.startBlockNow(
                selection: appAB, duration: 60 * 60, breakLevel: .harder,
                origin: .appUI, replacing: true, confirmed: true
            )) { error in
                XCTAssertTrue(error is Crash)
            }
            h.afterStartCommit = {}

            // Trigger crash recovery via controller reconcile.
            _ = h.controller.reconcile()
            let recovered = try XCTUnwrap(h.store.active)
            XCTAssertNotEqual(recovered.id, s1.id)
            let state = try h.ledger().peek().get()
            XCTAssertEqual(state.harder[recovered.id]?.committedCount, 1,
                           "recovered replacement must keep carried-forward committedCount=1")
            XCTAssertNil(state.harder[s1.id],
                         "superseded session's Harder entry must be cleaned once recovered replacement applies")
            XCTAssertEqual(h.controller.requestStop(route: .manualStop, confirmed: false), .waiting(remaining: 300))
        }

        // 2. Legacy predecessor (no saved target snapshot): crash after start commit, then the
        //    interrupted replacement expires while the legacy predecessor is still active ->
        //    restoring the legacy predecessor cleans up the abandoned replacement's state.harder entry
        //    while retaining the predecessor's own Harder escalation.
        do {
            let h = try Session5BHarness()
            defer { h.tearDown() }
            let appA = try h.appSelection("social")
            let appAB = try h.appSelection("social", "video")

            let legacy = try h.controller.startBlockNow(
                selection: appA, duration: 120 * 60, breakLevel: .harder,
                origin: .appUI, confirmed: true
            )
            try h.ledger().transaction { state in
                state.harder[legacy.id] = .init(committedCount: 1)
            }.get()
            // Simulate legacy predecessor without a saved session selection snapshot.
            h.store.sessionSelections.removeAll()

            // Mature a Harder wait so the weaker replacement (30 min < 120 min) can commit.
            XCTAssertThrowsError(try h.controller.startBlockNow(
                selection: appAB, duration: 30 * 60, breakLevel: .harder,
                origin: .appUI, replacing: true, confirmed: true
            )) { error in
                XCTAssertEqual(error as? FlintSessionError, .replacementWaiting(remaining: 300))
            }
            h.advance(300)

            h.afterStartCommit = { throw Crash.afterCommit }
            XCTAssertThrowsError(try h.controller.startBlockNow(
                selection: appAB, duration: 30 * 60, breakLevel: .harder,
                origin: .appUI, replacing: true, confirmed: true
            )) { error in
                XCTAssertTrue(error is Crash)
            }
            h.afterStartCommit = {}

            let installingID = try XCTUnwrap(h.ledger().peek().get().sessionAuthority?.latest?.session.id)
            XCTAssertNotEqual(installingID, legacy.id)
            XCTAssertEqual(try h.ledger().peek().get().harder[installingID]?.committedCount, 2,
                           "installing replacement inherited post-wait committedCount=2 before crash")

            // Advance past the unapplied 30m replacement's end while the 120m legacy predecessor is still active.
            h.advance(31 * 60)
            _ = h.controller.reconcile()
            let restored = try XCTUnwrap(h.store.active)
            XCTAssertEqual(restored.id, legacy.id)
            let state = try h.ledger().peek().get()
            XCTAssertNil(state.harder[installingID],
                         "abandoned replacement's state.harder entry must be cleaned on legacy-predecessor restoration")
            XCTAssertEqual(state.harder[legacy.id]?.committedCount, 2,
                           "restored legacy predecessor retains its committedCount")
        }
    }

    // MARK: - P1-5: Hardcore Shortcut confirmation order, combined dialog, and exact Luma copy (SC-P1-01..05)

    func testHardcoreShortcutConfirmationOrderCombinedDialogAndExactCopy() async throws {
        enum UserCancelled: Error { case declined }
        let h = try Session5BHarness()
        defer { h.tearDown() }
        let appA = try h.appSelection("social")
        let appB = try h.appSelection("video")

        // Verify lock-screen-safe copy helpers for all Luma cases (SHRT-U10 / SC-P1-01..05):
        // custom runningName is never spoken aloud, always falling back to "your running session".
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .hardcoreStart, minutes: 25),
            "Start a 25 minutes Hardcore block? You can’t end it early. It ends on its own, or with your Emergency Pass in Flint."
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .hardcoreStart, minutes: 1),
            "Start a 1 minute Hardcore block? You can’t end it early. It ends on its own, or with your Emergency Pass in Flint."
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .replaceRunning(runningName: "Focus"), minutes: 30),
            "Replace your running session with this 30 minutes block?"
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .replaceRunning(runningName: "Focus"), minutes: 1),
            "Replace your running session with this 1 minute block?"
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .replaceRunning(runningName: "Focus"), minutes: 0),
            "Replace your running session with an open-ended block?"
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .replaceRunning(runningName: nil), minutes: 30),
            "Replace your running session with this 30 minutes block?"
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .replaceRunning(runningName: "   "), minutes: 0),
            "Replace your running session with an open-ended block?"
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .hardcoreReplacing(runningName: "Focus"), minutes: 30),
            "Replace your running session with a 30 minutes Hardcore block? You can’t end a Hardcore block early. It ends on its own, or with your Emergency Pass in Flint."
        )
        XCTAssertEqual(
            FlintShortcutsRunner.confirmationDialogText(for: .hardcoreReplacing(runningName: ""), minutes: 1),
            "Replace your running session with a 1 minute Hardcore block? You can’t end a Hardcore block early. It ends on its own, or with your Emergency Pass in Flint."
        )
        XCTAssertEqual(FlintShortcutsRunner.durationText(minutes: 1), "1 minute")
        XCTAssertEqual(FlintShortcutsRunner.durationText(minutes: 25), "25 minutes")
        XCTAssertEqual(
            FlintShortcutsError.noSelectionAvailable.errorDescription,
            "Open Flint and choose the apps or websites to block first. Shortcuts reuses your saved selection."
        )
        XCTAssertEqual(
            FlintShortcutsError.hardcoreLocked(until: nil).errorDescription,
            "This is a Hardcore session and can’t be stopped early. It ends on its own, or use the Emergency Pass in Flint."
        )

        // SC-P1-01: Idle Hardcore Shortcut (25 min) prompts once with (a) copy; declining leaves
        // no session; confirming passes (confirmed: true, replacementConfirmed: false) and starts Hardcore.
        let hc25Req = FlintSessionRequest(durationMinutes: 25, breakLevel: .hardcore, name: "Focus")
        let prepIdleDecline = try FlintShortcutsRunner.prepare(
            hc25Req, requestID: "sc-p1-01-decline", controller: h.controller, selectionResolver: { _ in appA }
        )
        var promptCount = 0
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 25, replaying: prepIdleDecline.replaying,
                confirm: { _ in promptCount += 1; throw UserCancelled.declined },
                start: { try FlintShortcutsRunner.start(prepIdleDecline, confirmed: $0, replacementConfirmed: $1, controller: h.controller) }
            )
            XCTFail("declining Hardcore start must abort")
        } catch is UserCancelled {}
        XCTAssertEqual(promptCount, 1)
        XCTAssertNil(h.store.active)

        let prepIdleAccept = try FlintShortcutsRunner.prepare(
            hc25Req, requestID: "sc-p1-01-accept", controller: h.controller, selectionResolver: { _ in appA }
        )
        var seenFlags: [(Bool, Bool)] = []
        promptCount = 0
        let idleHardcore = try await FlintShortcutsRunner.runConfirmingIfNeeded(
            minutes: 25, replaying: prepIdleAccept.replaying,
            confirm: { _ in promptCount += 1 },
            start: { confirmed, replacementConfirmed in
                seenFlags.append((confirmed, replacementConfirmed))
                return try FlintShortcutsRunner.start(prepIdleAccept, confirmed: confirmed, replacementConfirmed: replacementConfirmed, controller: h.controller)
            }
        )
        XCTAssertEqual(promptCount, 1, "SC-P1-01: idle Hardcore prompts once")
        XCTAssertEqual(seenFlags.count, 2)
        XCTAssertTrue(seenFlags[0] == (false, false))
        XCTAssertTrue(seenFlags[1] == (true, false), "Hardcore-only confirmation must NOT set replacementConfirmed=true")
        XCTAssertEqual(idleHardcore.breakLevel, .hardcore)

        // Expire idleHardcore to set up SC-P1-02 / SC-P1-03.
        h.advance(25 * 60 + 5)
        h.controller.finishIfExpired()
        XCTAssertNil(h.store.active)

        // SC-P1-02: Active Easy "Focus" session replaced by Easy 30-min Shortcut (explicit replacing: true) -> prompts once
        // with (b) copy; declining preserves original; confirming passes (false, true).
        let runningEasy = try h.controller.startBlockNow(
            selection: appA, duration: 20 * 60, breakLevel: .easy, name: "Focus",
            origin: .appUI, confirmed: true
        )
        let easy30Req = FlintSessionRequest(durationMinutes: 30, breakLevel: .easy, name: "Focus")
        let prepEasyDecline = try FlintShortcutsRunner.prepare(
            easy30Req, requestID: "sc-p1-02-decline", replacing: true,
            controller: h.controller, selectionResolver: { _ in appA }, pinStorageState: { .notSet }
        )
        promptCount = 0
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 30, replaying: prepEasyDecline.replaying,
                confirm: { _ in promptCount += 1; throw UserCancelled.declined },
                start: { try FlintShortcutsRunner.start(prepEasyDecline, confirmed: $0, replacementConfirmed: $1, controller: h.controller, pinStorageState: { .notSet }) }
            )
            XCTFail("declining Easy replacement must abort")
        } catch is UserCancelled {}
        XCTAssertEqual(promptCount, 1)
        XCTAssertEqual(h.store.active?.id, runningEasy.id)

        let prepEasyAccept = try FlintShortcutsRunner.prepare(
            easy30Req, requestID: "sc-p1-02-accept", replacing: true,
            controller: h.controller, selectionResolver: { _ in appA }, pinStorageState: { .notSet }
        )
        seenFlags.removeAll()
        promptCount = 0
        let replacedEasy = try await FlintShortcutsRunner.runConfirmingIfNeeded(
            minutes: 30, replaying: prepEasyAccept.replaying,
            confirm: { _ in promptCount += 1 },
            start: { confirmed, replacementConfirmed in
                seenFlags.append((confirmed, replacementConfirmed))
                return try FlintShortcutsRunner.start(prepEasyAccept, confirmed: confirmed, replacementConfirmed: replacementConfirmed, controller: h.controller, pinStorageState: { .notSet })
            }
        )
        XCTAssertEqual(promptCount, 1, "SC-P1-02: Easy replacement prompts once")
        XCTAssertTrue(seenFlags[1] == (false, true), "Replacement-only confirmation must pass (false, true)")
        XCTAssertNotEqual(replacedEasy.id, runningEasy.id)

        // Controller-level structural separation check:
        // confirmed=true, replacementConfirmed=false over active session throws .needsConfirmation(.replaceRunning),
        // confirmed=false, replacementConfirmed=true for Hardcore over active session throws .needsConfirmation(.hardcoreStart).
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appA, duration: 60 * 60, breakLevel: .hardcore,
            origin: .shortcut, replacing: true, confirmed: true, replacementConfirmed: false
        )) { error in
            XCTAssertEqual(error as? FlintSessionError, .needsConfirmation(.replaceRunning(runningName: "Focus")))
        }
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appA, duration: 60 * 60, breakLevel: .hardcore,
            origin: .shortcut, replacing: true, confirmed: false, replacementConfirmed: true
        )) { error in
            XCTAssertEqual(error as? FlintSessionError, .needsConfirmation(.hardcoreStart))
        }
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appA, duration: 60 * 60, breakLevel: .hardcore,
            origin: .shortcut, replacing: true, confirmed: false, replacementConfirmed: false
        )) { error in
            XCTAssertEqual(error as? FlintSessionError, .needsConfirmation(.hardcoreReplacing(runningName: "Focus")))
        }

        // SC-P1-03: Hardcore Shortcut replacing active Easy "Focus" session prompts ONCE with
        // combined (c) copy. Declining preserves Easy session; confirming replaces with Hardcore.
        let hc30Req = FlintSessionRequest(durationMinutes: 30, breakLevel: .hardcore, name: "Focus")
        let prepCombinedDecline = try FlintShortcutsRunner.prepare(
            hc30Req, requestID: "sc-p1-03-decline", replacing: true,
            controller: h.controller, selectionResolver: { _ in appA }, pinStorageState: { .notSet }
        )
        promptCount = 0
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 30, replaying: prepCombinedDecline.replaying,
                confirm: { _ in promptCount += 1; throw UserCancelled.declined },
                start: { try FlintShortcutsRunner.start(prepCombinedDecline, confirmed: $0, replacementConfirmed: $1, controller: h.controller, pinStorageState: { .notSet }) }
            )
            XCTFail("declining combined Hardcore+replacement dialog must abort")
        } catch is UserCancelled {}
        XCTAssertEqual(promptCount, 1, "SC-P1-03: must show ONE combined dialog, never two sequential prompts")
        XCTAssertEqual(h.store.active?.id, replacedEasy.id, "declining combined dialog leaves Easy session intact")

        let hc60Req = FlintSessionRequest(durationMinutes: 60, breakLevel: .hardcore, name: "Focus")
        let prepCombinedAccept = try FlintShortcutsRunner.prepare(
            hc60Req, requestID: "sc-p1-03-accept", replacing: true,
            controller: h.controller, selectionResolver: { _ in appA }, pinStorageState: { .notSet }
        )
        seenFlags.removeAll()
        promptCount = 0
        let replacedHardcore = try await FlintShortcutsRunner.runConfirmingIfNeeded(
            minutes: 60, replaying: prepCombinedAccept.replaying,
            confirm: { _ in promptCount += 1 },
            start: { confirmed, replacementConfirmed in
                seenFlags.append((confirmed, replacementConfirmed))
                return try FlintShortcutsRunner.start(prepCombinedAccept, confirmed: confirmed, replacementConfirmed: replacementConfirmed, controller: h.controller, pinStorageState: { .notSet })
            }
        )
        XCTAssertEqual(promptCount, 1, "SC-P1-03: combined dialog prompts exactly once")
        XCTAssertTrue(seenFlags[1] == (true, true))
        XCTAssertEqual(replacedHardcore.breakLevel, .hardcore)
        XCTAssertEqual(h.store.active?.id, replacedHardcore.id)

        // Replaying the accepted Hardcore Shortcut asks ZERO dialogs and returns the running session.
        let prepReplay = try FlintShortcutsRunner.prepare(
            hc60Req, requestID: "sc-p1-03-accept", replacing: true,
            controller: h.controller, selectionResolver: { _ in appA }, pinStorageState: { .notSet }
        )
        XCTAssertTrue(prepReplay.replaying)
        promptCount = 0
        let replayed = try await FlintShortcutsRunner.runConfirmingIfNeeded(
            minutes: 60, replaying: prepReplay.replaying,
            confirm: { _ in promptCount += 1 },
            start: { try FlintShortcutsRunner.start(prepReplay, confirmed: $0, replacementConfirmed: $1, controller: h.controller, pinStorageState: { .notSet }) }
        )
        XCTAssertEqual(promptCount, 0, "replaying accepted start must not prompt again")
        XCTAssertEqual(replayed.id, replacedHardcore.id)

        // SC-P1-04 (Part 1): Weaker Hardcore Shortcut over stronger Hardcore fails immediately
        // with replacementDenied and ZERO confirmation prompts.
        let weakerHCReq = FlintSessionRequest(durationMinutes: 30, breakLevel: .hardcore, name: "Focus")
        let prepWeakerHC = try FlintShortcutsRunner.prepare(
            weakerHCReq, requestID: "sc-p1-04-hc", replacing: true,
            controller: h.controller, selectionResolver: { _ in appA }, pinStorageState: { .notSet }
        )
        promptCount = 0
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 30, replaying: prepWeakerHC.replaying,
                confirm: { _ in promptCount += 1 },
                start: { try FlintShortcutsRunner.start(prepWeakerHC, confirmed: $0, replacementConfirmed: $1, controller: h.controller, pinStorageState: { .notSet }) }
            )
            XCTFail("expected replacementDenied")
        } catch FlintSessionError.replacementDenied {
            XCTAssertEqual(promptCount, 0, "SC-P1-04: denied Hardcore replacement must show 0 prompts")
        }
        XCTAssertEqual(h.store.active?.id, replacedHardcore.id)

        // SC-P1-04 (Part 2): Weaker Hardcore Shortcut over active Harder session fails immediately
        // with replacementWaiting (and after wait matures, confirmInFlint) with ZERO prompts.
        h.advance(60 * 60 + 5)
        h.controller.finishIfExpired()
        let activeHarder = try h.controller.startBlockNow(
            selection: appA, duration: 60 * 60, breakLevel: .harder, name: "Deep Work",
            origin: .appUI, confirmed: true
        )
        let prepWeakerOverHarder1 = try FlintShortcutsRunner.prepare(
            weakerHCReq, requestID: "sc-p1-04-harder-wait", replacing: true,
            controller: h.controller, selectionResolver: { _ in appB }, pinStorageState: { .notSet }
        )
        promptCount = 0
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 30, replaying: prepWeakerOverHarder1.replaying,
                confirm: { _ in promptCount += 1 },
                start: { try FlintShortcutsRunner.start(prepWeakerOverHarder1, confirmed: $0, replacementConfirmed: $1, controller: h.controller, pinStorageState: { .notSet }) }
            )
            XCTFail("expected replacementWaiting")
        } catch let FlintSessionError.replacementWaiting(remaining) {
            XCTAssertEqual(remaining, 60)
            XCTAssertEqual(promptCount, 0, "SC-P1-04: Harder replacementWaiting must show 0 prompts")
        }
        XCTAssertEqual(h.store.active?.id, activeHarder.id)

        // After the 60s Harder wait matures, background Shortcut must fail with confirmInFlint and 0 prompts.
        h.advance(60)
        let prepWeakerOverHarder2 = try FlintShortcutsRunner.prepare(
            weakerHCReq, requestID: "sc-p1-04-harder-ready", replacing: true,
            controller: h.controller, selectionResolver: { _ in appB }, pinStorageState: { .notSet }
        )
        promptCount = 0
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 30, replaying: prepWeakerOverHarder2.replaying,
                confirm: { _ in promptCount += 1 },
                start: { try FlintShortcutsRunner.start(prepWeakerOverHarder2, confirmed: $0, replacementConfirmed: $1, controller: h.controller, pinStorageState: { .notSet }) }
            )
            XCTFail("expected confirmInFlint")
        } catch FlintSessionError.confirmInFlint {
            XCTAssertEqual(promptCount, 0, "SC-P1-04: Harder confirmInFlint must show 0 prompts")
        }
        XCTAssertEqual(h.store.active?.id, activeHarder.id)

        // SC-P1-05: Active Easy session starts BETWEEN prepare/prompt and commit -> staleStartRevision,
        // running session is never silently replaced.
        h.advance(60 * 60 + 5)
        h.controller.finishIfExpired()
        XCTAssertNil(h.store.active)
        let prepRace = try FlintShortcutsRunner.prepare(
            hc25Req, requestID: "sc-p1-05-race", replacing: true,
            controller: h.controller, selectionResolver: { _ in appA }, pinStorageState: { .notSet }
        )
        var interveningEasy: FlintActiveSession?
        promptCount = 0
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 25, replaying: prepRace.replaying,
                confirm: { _ in
                    promptCount += 1
                    // Simulate another session starting while user is reading prompt (a).
                    interveningEasy = try h.controller.startBlockNow(
                        selection: appB, duration: 20 * 60, breakLevel: .easy, name: "Intervening",
                        origin: .appUI, confirmed: true
                    )
                },
                start: { try FlintShortcutsRunner.start(prepRace, confirmed: $0, replacementConfirmed: $1, controller: h.controller, pinStorageState: { .notSet }) }
            )
            XCTFail("expected staleStartRevision when a session starts between prepare and commit")
        } catch FlintSessionError.staleStartRevision {
            XCTAssertEqual(promptCount, 1)
        }
        XCTAssertEqual(h.store.active?.id, interveningEasy?.id,
                       "SC-P1-05: intervening Easy session must never be silently replaced")
    }

    // MARK: - P1-6 Part A: Adjacent handover sister sites (mutate, discardDeletes, monitor)

    func testMutateAndDiscardDeletesFreezeOccurrencesApplyNewlyActiveSiblingBeforeClearingEnded() throws {
        // Path 1: FlintRuleArbiter.mutate -> load(freezing: true) -> freezeOccurrences
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z")!
            var morning = h.schedule(tier: .hardcore)
            morning.id = "morning"; morning.name = "Morning"
            morning.schedule = .init(startHour: 9, endHour: 12)
            var afternoon = h.schedule(tier: .hardcore)
            afternoon.id = "afternoon"; afternoon.name = "Afternoon"
            afternoon.schedule = .init(startHour: 12, endHour: 17)
            var evening = h.schedule(tier: .easy)
            evening.id = "evening"; evening.name = "Evening"
            evening.schedule = .init(startHour: 19, endHour: 21)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            let initial = [morning, afternoon, evening].map { rule -> FlintScheduleRule in
                var r = rule
                let occ = r.templateOccurrence(at: h.now)
                r.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&r, clock: h.clock)
                return r
            }
            XCTAssertTrue(FlintDesiredRules.save(initial, key: .schedules, to: h.defaults))
            for r in initial { h.center.held[.init(r.activityName)] = r.registration() }

            var events: [String] = []
            var env = h.environment
            env.applyRuleShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
            env.clearStore = { store in events.append("clear:\(store)") }

            // Advance to exact handover boundary (12:00): morning ends, afternoon starts.
            h.advance(3600)
            var renameEvening = initial[2]
            renameEvening.name = "Evening Renamed"
            XCTAssertEqual(FlintRuleArbiter(environment: env).upsert(renameEvening), .applied)

            XCTAssertEqual(Array(events.prefix(2)), ["apply:afternoon", "clear:flint.morning"],
                           "mutate freezeOccurrences must shield newly active afternoon BEFORE clearing ended morning")
        }

        // Path 2: FlintRuleArbiter.discardDeletes -> freezeOccurrences
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z")!
            var morning = h.schedule(tier: .hardcore)
            morning.id = "morning"; morning.name = "Morning"
            morning.schedule = .init(startHour: 9, endHour: 12)
            var afternoon = h.schedule(tier: .hardcore)
            afternoon.id = "afternoon"; afternoon.name = "Afternoon"
            afternoon.schedule = .init(startHour: 12, endHour: 17)
            var legacyDelete = h.schedule(tier: .hardcore)
            legacyDelete.id = "legacy-del"; legacyDelete.name = "Legacy"
            legacyDelete.schedule = .init(startHour: 19, endHour: 21)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            var initial = [morning, afternoon, legacyDelete].map { rule -> FlintScheduleRule in
                var r = rule
                let occ = r.templateOccurrence(at: h.now)
                r.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&r, clock: h.clock)
                return r
            }
            let baseRev = initial[2].revision
            initial[2].protection?.queuedChange = .init(
                action: .delete,
                baseRevision: baseRev,
                window: .init(start: h.now.addingTimeInterval(-3600), end: h.now.addingTimeInterval(3600)),
                snapshot: nil,
                fingerprint: "legacy-delete"
            )
            XCTAssertTrue(FlintDesiredRules.save(initial, key: .schedules, to: h.defaults))
            for r in initial { h.center.held[.init(r.activityName)] = r.registration() }

            var events: [String] = []
            var env = h.environment
            env.applyRuleShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
            env.clearStore = { store in events.append("clear:\(store)") }

            h.advance(3600) // 12:00 handover
            XCTAssertTrue(FlintRuleArbiter(environment: env).applyQueued(FlintScheduleRule.self))

            XCTAssertEqual(events, ["apply:afternoon", "clear:flint.morning"],
                           "discardDeletes freezeOccurrences must shield newly active afternoon BEFORE clearing ended morning")
        }

        // Path 3: FlintRuleMonitor.handle(.end, activity: morning) at 12:00 handover
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z")!
            var morning = h.schedule(tier: .hardcore)
            morning.id = "morning"; morning.name = "Morning"
            morning.schedule = .init(startHour: 9, endHour: 12)
            var afternoon = h.schedule(tier: .hardcore)
            afternoon.id = "afternoon"; afternoon.name = "Afternoon"
            afternoon.schedule = .init(startHour: 12, endHour: 17)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            let initial = [morning, afternoon].map { rule -> FlintScheduleRule in
                var r = rule
                let occ = r.templateOccurrence(at: h.now)
                r.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&r, clock: h.clock)
                return r
            }
            XCTAssertTrue(FlintDesiredRules.save(initial, key: .schedules, to: h.defaults))
            for r in initial { h.center.held[.init(r.activityName)] = r.registration() }

            var events: [String] = []
            var env = h.environment
            env.applyRuleShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
            env.clearStore = { store in events.append("clear:\(store)") }

            h.advance(3600) // 12:00 handover
            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: initial[0].activityName))
            XCTAssertEqual(events, ["apply:afternoon", "clear:flint.morning"],
                           "monitor .end handover must shield newly active afternoon BEFORE clearing ended morning")
        }

        // Path 4: Unmonitored newly active sibling MUST NOT be armed during handover freeze
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z")!
            var morning = h.schedule(tier: .hardcore)
            morning.id = "morning"; morning.name = "Morning"
            morning.schedule = .init(startHour: 9, endHour: 12)
            var unmonitoredAfternoon = h.schedule(tier: .hardcore)
            unmonitoredAfternoon.id = "afternoon"; unmonitoredAfternoon.name = "Afternoon"
            unmonitoredAfternoon.schedule = .init(startHour: 12, endHour: 17)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            let initial = [morning, unmonitoredAfternoon].map { rule -> FlintScheduleRule in
                var r = rule
                let occ = r.templateOccurrence(at: h.now)
                r.protection?.occurrence = occ
                FlintRuleOccurrenceClock.observe(&r, clock: h.clock)
                return r
            }
            XCTAssertTrue(FlintDesiredRules.save(initial, key: .schedules, to: h.defaults))
            // Only morning is monitored; afternoon failed registration (pool full).
            h.center.held[.init(initial[0].activityName)] = initial[0].registration()

            h.advance(3600)
            XCTAssertTrue(FlintRuleMonitor(environment: h.environment).handle(.end, activity: initial[0].activityName))
            XCTAssertTrue(h.appliedSchedules.isEmpty, "unmonitored sibling must not be shielded")
            XCTAssertEqual(h.cleared, ["flint.morning"])
        }
    }

    // MARK: - P1-6 Part A-2: Non-empty `due` `applyQueued` handover + web restriction reconcile

    func testApplyQueuedNonEmptyDueHandoverWithStalePriorDayOccurrenceMidnightRolloverAndWebRestrictions() throws {
        final class RecordingWebWriter: FlintWebRestrictionWriting {
            var applied: [String: FlintWebRestrictions] = [:]
            var cleared: [String] = []
            func apply(_ config: FlintWebRestrictions, toStore storeName: String) { applied[storeName] = config }
            func clear(store storeName: String) { cleared.append(storeName) }
        }

        // (a) + (c): Non-empty `due` applyQueued handover where the newly active recurring sibling
        // holds a STALE prior-day `protection?.occurrence`, verifying:
        //   1. Sibling is frozen & saved with today's occurrence + removalGuard capture,
        //   2. FlintWebRestrictionRuleAdapter.freeze + live FlintWebRestrictionRuleAdapter.reconcile
        //      succeed across the handover with ZERO spurious `webRestrictions` failures,
        //   3. Sibling is shielded strictly BEFORE `finish()` clears the due rule's store.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            let webConfig = FlintWebRestrictions(applyDuringSchedules: true, blockedDomains: ["social.example"])
            XCTAssertTrue(webConfig.save(to: h.defaults))
            let children = FlintWebRestrictionChildren(defaults: h.defaults)
            let webWriter = RecordingWebWriter()

            // Day 1 at 13:00: afternoon (12:00-17:00) is active and gets Day 1's occurrence.
            h.now = ISO8601DateFormatter().date(from: "2026-10-27T13:00:00Z")!
            var afternoon = h.schedule(tier: .hardcore)
            afternoon.id = "afternoon"; afternoon.name = "Afternoon"
            afternoon.schedule = .init(startHour: 12, endHour: 17)
            let staleAfternoonOcc = try XCTUnwrap(afternoon.templateOccurrence(at: h.now))
            afternoon.protection?.occurrence = staleAfternoonOcc
            FlintRuleOccurrenceClock.observe(&afternoon, clock: h.clock)

            // Day 2 at 11:00: morning (09:00-12:00) is active with a queued turnOff due at 12:00;
            // afternoon STILL holds its stale Day 1 occurrence (`protection?.occurrence != nil`).
            h.advance(22 * 3600) // 2026-10-28T11:00:00Z
            var morning = h.schedule(tier: .hardcore)
            morning.id = "morning"; morning.name = "Morning"
            morning.schedule = .init(startHour: 9, endHour: 12)
            let morningOcc = try XCTUnwrap(morning.templateOccurrence(at: h.now))
            morning.protection?.occurrence = morningOcc
            FlintRuleOccurrenceClock.observe(&morning, clock: h.clock)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            var morningDisabled = morning
            morningDisabled.enabled = false
            let morningBaseRev = morning.revision
            morningDisabled.protection?.revision = morningBaseRev + 1
            morningDisabled.protection?.activityRevision = morningBaseRev + 1
            morningDisabled.protection?.queuedChange = nil
            morningDisabled.protection?.occurrence = nil
            let morningSnapshot = try JSONEncoder().encode(morningDisabled)
            let morningFingerprint = try morningDisabled.fingerprint(action: FlintQueuedRuleChange.Action.turnOff.rawValue)
            morning.protection?.queuedChange = .init(
                action: .turnOff,
                baseRevision: morningBaseRev,
                window: morningOcc,
                snapshot: morningSnapshot,
                fingerprint: morningFingerprint
            )
            XCTAssertTrue(FlintDesiredRules.save([morning, afternoon], key: .schedules, to: h.defaults))
            for r in [morning, afternoon] { h.center.held[.init(r.activityName)] = r.registration() }

            var events: [String] = []
            var webNotes: [String] = []
            var env = h.environment
            env.captureRemovalGuard = { _ in true }
            env.existingWebStores = { false }
            env.applyRuleShield = { rule, clock in
                events.append("apply:\(rule.id)")
                FlintRuleShield.applyLocked(
                    rule, clock: clock,
                    applyShield: {},
                    readWeb: {
                        FlintWebRestrictions.loadForEnforcement(from: h.defaults, existingWebStores: { false })
                            .map(FlintWebRestrictionRead.available) ?? .unavailable
                    },
                    webOwners: { FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: h.defaults, migrating: false) },
                    webChildren: children,
                    webWriter: webWriter,
                    recordWeb: { webNotes.append($0) }
                )
                return true
            }
            env.clearStore = { store in events.append("clear:\(store)") }

            // Advance to exact 12:00 handover on Day 2: morning's queued turnOff is due, afternoon starts Day 2!
            h.advance(3600)
            XCTAssertTrue(FlintRuleArbiter(environment: env).applyQueued(FlintScheduleRule.self))

            XCTAssertEqual(events, ["apply:afternoon", "clear:flint.morning"],
                           "applyQueued must shield newly active stale-prior-day sibling BEFORE finish() clears due store")
            XCTAssertEqual(webWriter.applied[afternoon.storeName], webConfig,
                           "live FlintWebRestrictionRuleAdapter.reconcile must apply Safari restrictions across handover")
            XCTAssertTrue(webNotes.isEmpty, "zero spurious webRestrictions reconcile notes expected, got: \(webNotes)")
            XCTAssertNil(h.reports["webRestrictions"]?.failures.first,
                         "zero spurious webRestrictions health failures expected across handover")

            let saved = try XCTUnwrap(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: h.defaults, migrating: false))
            let savedAfternoon = try XCTUnwrap(saved.first { $0.id == "afternoon" })
            XCTAssertNotEqual(savedAfternoon.protection?.occurrence, staleAfternoonOcc)
            XCTAssertEqual(savedAfternoon.protection?.occurrence, savedAfternoon.occurrence(at: h.now, clock: h.clock))
            XCTAssertEqual(savedAfternoon.protection?.removalGuard, true,
                           "occurrence identity change during applyQueued handover must update removalGuard capture")
        }

        // (b-1) Midnight-rolling daily schedule handover via non-empty `due` applyQueued.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-27T23:00:00Z")!
            var lateNight = h.schedule(tier: .hardcore)
            lateNight.id = "late"; lateNight.name = "Late"
            lateNight.schedule = .init(startHour: 22, endHour: 0)
            let lateOcc = try XCTUnwrap(lateNight.templateOccurrence(at: h.now))
            lateNight.protection?.occurrence = lateOcc
            FlintRuleOccurrenceClock.observe(&lateNight, clock: h.clock)

            var midnightRoll = h.schedule(tier: .hardcore)
            midnightRoll.id = "early"; midnightRoll.name = "Early"
            midnightRoll.schedule = .init(startHour: 0, endHour: 6)
            // Stale prior-day occurrence from 2026-10-27 00:00-06:00.
            let priorDayMidnight = ISO8601DateFormatter().date(from: "2026-10-27T01:00:00Z")!
            let staleEarlyOcc = try XCTUnwrap(midnightRoll.templateOccurrence(at: priorDayMidnight))
            midnightRoll.protection?.occurrence = staleEarlyOcc
            FlintRuleOccurrenceClock.observe(&midnightRoll, clock: h.clock)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            var lateDisabled = lateNight
            lateDisabled.enabled = false
            let lateBaseRev = lateNight.revision
            lateDisabled.protection?.revision = lateBaseRev + 1
            lateDisabled.protection?.activityRevision = lateBaseRev + 1
            lateDisabled.protection?.queuedChange = nil
            lateDisabled.protection?.occurrence = nil
            lateNight.protection?.queuedChange = .init(
                action: .turnOff,
                baseRevision: lateBaseRev,
                window: lateOcc,
                snapshot: try JSONEncoder().encode(lateDisabled),
                fingerprint: try lateDisabled.fingerprint(action: FlintQueuedRuleChange.Action.turnOff.rawValue)
            )
            XCTAssertTrue(FlintDesiredRules.save([lateNight, midnightRoll], key: .schedules, to: h.defaults))
            for r in [lateNight, midnightRoll] { h.center.held[.init(r.activityName)] = r.registration() }

            var events: [String] = []
            var env = h.environment
            env.applyRuleShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
            env.clearStore = { store in events.append("clear:\(store)") }

            h.advance(3600) // 2026-10-28T00:00:00Z midnight handover
            XCTAssertTrue(FlintRuleArbiter(environment: env).applyQueued(FlintScheduleRule.self))
            XCTAssertEqual(events, ["apply:early", "clear:flint.late"],
                           "midnight-rolling daily schedule must shield BEFORE due rule clears")
        }

        // (b-2) Midnight-rolling 0-min Time Limit handover via non-empty `due` applyQueued
        // (and verify >0-min Time Limit sibling is NOT falsely shielded).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-27T23:00:00Z")!
            var dueLimit = FlintLimitRule(id: "due-lim", name: "Due Limit", thresholdMinutes: 15,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
            let day1Occ = try XCTUnwrap(dueLimit.templateOccurrence(at: h.now))
            dueLimit.protection?.occurrence = day1Occ
            FlintRuleOccurrenceClock.observe(&dueLimit, clock: h.clock)

            var zeroLimit = FlintLimitRule(id: "zero-lim", name: "Zero Limit", thresholdMinutes: 0,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
            zeroLimit.protection?.occurrence = day1Occ
            FlintRuleOccurrenceClock.observe(&zeroLimit, clock: h.clock)

            var normalLimit = FlintLimitRule(id: "normal-lim", name: "Normal Limit", thresholdMinutes: 30,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
            normalLimit.protection?.occurrence = day1Occ
            FlintRuleOccurrenceClock.observe(&normalLimit, clock: h.clock)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            var dueDisabled = dueLimit
            dueDisabled.enabled = false
            let dueLimitBaseRev = dueLimit.revision
            dueDisabled.protection?.revision = dueLimitBaseRev + 1
            dueDisabled.protection?.activityRevision = dueLimitBaseRev + 1
            dueDisabled.protection?.queuedChange = nil
            dueDisabled.protection?.occurrence = nil
            dueLimit.protection?.queuedChange = .init(
                action: .turnOff,
                baseRevision: dueLimitBaseRev,
                window: day1Occ,
                snapshot: try JSONEncoder().encode(dueDisabled),
                fingerprint: try dueDisabled.fingerprint(action: FlintQueuedRuleChange.Action.turnOff.rawValue)
            )
            XCTAssertTrue(FlintDesiredRules.save([dueLimit, zeroLimit, normalLimit], key: .limits, to: h.defaults))
            for r in [dueLimit, zeroLimit, normalLimit] { h.center.held[.init(r.activityName)] = r.registration() }

            var events: [String] = []
            var markedThresholds: [String] = []
            var env = h.environment
            env.applyLimitShield = { rule, _ in events.append("apply:\(rule.id)"); return true }
            env.markLimitThreshold = { rule, _ in markedThresholds.append(rule.id) }
            env.clearStore = { store in events.append("clear:\(store)") }

            h.advance(3600) // 2026-10-28T00:00:00Z midnight handover
            XCTAssertTrue(FlintRuleArbiter(environment: env).applyQueued(FlintLimitRule.self))
            XCTAssertEqual(events, ["apply:zero-lim", "clear:flintL.due-lim"],
                           "midnight-rolling 0-min limit must shield BEFORE due limit clears, without falsely shielding >0-min limit")
            XCTAssertEqual(markedThresholds, ["zero-lim"])
        }

        // (b-3) Midnight-rolling Open Limit handover via non-empty `due` applyQueued.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-27T23:00:00Z")!
            var dueOpen = FlintOpenLimitRule(id: "due-open", name: "Due Open", opensAllowed: 3,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
            let day1Occ = try XCTUnwrap(dueOpen.templateOccurrence(at: h.now))
            dueOpen.protection?.occurrence = day1Occ
            FlintRuleOccurrenceClock.observe(&dueOpen, clock: h.clock)

            var rollingOpen = FlintOpenLimitRule(id: "rolling-open", name: "Rolling Open", opensAllowed: 2,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
            rollingOpen.protection?.occurrence = day1Occ
            FlintRuleOccurrenceClock.observe(&rollingOpen, clock: h.clock)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            var dueDisabled = dueOpen
            dueDisabled.enabled = false
            let dueOpenBaseRev = dueOpen.revision
            dueDisabled.protection?.revision = dueOpenBaseRev + 1
            dueDisabled.protection?.activityRevision = dueOpenBaseRev + 1
            dueDisabled.protection?.queuedChange = nil
            dueDisabled.protection?.occurrence = nil
            dueOpen.protection?.queuedChange = .init(
                action: .turnOff,
                baseRevision: dueOpenBaseRev,
                window: day1Occ,
                snapshot: try JSONEncoder().encode(dueDisabled),
                fingerprint: try dueDisabled.fingerprint(action: FlintQueuedRuleChange.Action.turnOff.rawValue)
            )
            XCTAssertTrue(FlintDesiredRules.save([dueOpen, rollingOpen], key: .openLimits, to: h.defaults))
            for r in [dueOpen, rollingOpen] { h.center.held[.init(r.activityName)] = r.registration() }

            var events: [String] = []
            var env = h.environment
            env.applyOpenShield = { rule in events.append("apply:\(rule.id)"); return true }
            env.clearStore = { store in events.append("clear:\(store)") }

            h.advance(3600) // 2026-10-28T00:00:00Z midnight handover
            XCTAssertTrue(FlintRuleArbiter(environment: env).applyQueued(FlintOpenLimitRule.self))
            XCTAssertEqual(events, ["apply:rolling-open", "clear:flintO.due-open"],
                           "midnight-rolling open limit must shield BEFORE due open limit clears")
        }
    }

    // MARK: - P1-6 Part B: Unmonitored drainSchedules / needsRepair must never arm shields

    func testDrainSchedulesAndNeedsRepairNeverArmUnmonitoredRuleWhenPoolIsFull() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let unmonitored = h.install(h.schedule(tier: .hardcore))
        // Simulate 20-monitor pool full: OS does NOT hold this schedule's activity.
        h.center.held.removeAll()
        let directory = try XCTUnwrap(FlintSleepPair.directory(h.defaults))

        var env = h.environment
        env.scheduleStoreMismatch = { _, active in
            active != (!h.appliedSchedules.isEmpty && h.cleared.isEmpty)
        }
        let monitor = FlintRuleMonitor(environment: env)

        // 1. Empty queue + needsRepair check: must NOT arm unmonitored schedule.
        XCTAssertTrue(monitor.drainSchedules(in: directory))
        XCTAssertTrue(h.appliedSchedules.isEmpty,
                      "needsRepair/drainSchedules must never arm a shield without an observed OS monitor")

        // 2. Explicit deferred request / fallback drain: still must NOT arm unmonitored schedule.
        XCTAssertTrue(monitor.drainSchedules(in: directory, fallback: unmonitored.activityName))
        XCTAssertTrue(h.appliedSchedules.isEmpty,
                      "drainSchedules with a pending request must still never arm an unmonitored schedule")

        // 3. Once OS monitor IS observed, drainSchedules repairs and applies the shield cleanly.
        h.center.held[.init(unmonitored.activityName)] = unmonitored.registration()
        XCTAssertTrue(monitor.drainSchedules(in: directory))
        XCTAssertEqual(h.appliedSchedules.map(\.id), [unmonitored.id])
    }

    // MARK: - P1-8: Crash-recovery permanent orphaned shield on disabled/ended rules

    func testMonitorClearsOrphanedShieldWhenCrashOccurredBetweenSaveAndFinishAcrossDomains() throws {
        // Schedule disabled after save(all) before finish()
        do {
            let h = try RuleHarness(); defer { h.clean() }
            var rule = h.install(h.schedule(tier: .easy))
            let oldActivity = rule.activityName
            rule.enabled = false
            rule.protection?.revision += 1
            rule.protection?.activityRevision += 1
            rule.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([rule], key: .schedules, to: h.defaults))
            // Activity still held in OS; shield still orphaned.
            XCTAssertTrue(FlintRuleMonitor(environment: h.environment).handle(.end, activity: oldActivity))
            XCTAssertEqual(h.cleared, [rule.storeName],
                           "monitor must clear orphaned schedule shield instead of only stopping the activity")
            XCTAssertNil(h.center.held[.init(oldActivity)])
        }

        // Daily Time Limit disabled after save(all) before finish()
        do {
            let h = try RuleHarness(); defer { h.clean() }
            var limit = h.install(FlintLimitRule(id: "orphan-limit", name: "Limit", thresholdMinutes: 10,
                breakLevel: .easy, protection: .init(timeZoneID: "UTC")))
            let oldActivity = limit.activityName
            var clearedThresholds: [String] = []
            var env = h.environment
            env.clearLimitThreshold = { clearedThresholds.append($0) }

            limit.enabled = false
            limit.protection?.revision += 1
            limit.protection?.activityRevision += 1
            limit.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))

            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: oldActivity))
            XCTAssertEqual(h.cleared, [limit.storeName],
                           "monitor must clear orphaned time-limit shield when rule was disabled before crash")
            XCTAssertEqual(clearedThresholds, [limit.id],
                           "monitor must also clear orphaned time-limit threshold when rule was disabled before crash")
            XCTAssertNil(h.center.held[.init(oldActivity)])
        }

        // Open Limit disabled after save(all) before finish()
        do {
            let h = try RuleHarness(); defer { h.clean() }
            var open = h.install(FlintOpenLimitRule(id: "orphan-open", name: "Open", opensAllowed: 3,
                breakLevel: .easy, protection: .init(timeZoneID: "UTC")))
            let oldActivity = open.activityName
            open.enabled = false
            open.protection?.revision += 1
            open.protection?.activityRevision += 1
            open.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([open], key: .openLimits, to: h.defaults))

            XCTAssertTrue(FlintRuleMonitor(environment: h.environment).handle(.end, activity: oldActivity))
            XCTAssertEqual(h.cleared, [open.storeName],
                           "monitor must clear orphaned open-limit shield when rule was disabled before crash")
            XCTAssertNil(h.center.held[.init(oldActivity)])
        }
    }

    func testControllersReloadClearsOrphanedDisabledAndEndedStoresEvenAfterActivityVanished() throws {
        // 1. Schedules: disabled rule + ended one-shot with orphaned native store and vanished activity
        do {
            let h = try RuleHarness(); defer { h.clean() }
            var disabled = h.install(h.schedule(tier: .easy))
            let oldActivity = disabled.activityName
            disabled.enabled = false
            disabled.protection?.revision += 1
            disabled.protection?.occurrence = nil
            var endedOneShot = h.schedule(tier: .hardcore)
            endedOneShot.id = "ended-oneshot"
            endedOneShot.oneShot = .init(start: h.now.addingTimeInterval(-7200), end: h.now.addingTimeInterval(-3600))
            FlintRuleOccurrenceClock.observe(&endedOneShot, clock: h.clock)
            XCTAssertTrue(FlintDesiredRules.save([disabled, endedOneShot], key: .schedules, to: h.defaults))
            h.center.held.removeAll()
            FlintPendingRuleCleanup.record([oldActivity], in: h.defaults)

            var shieldedStores: Set<String> = [disabled.storeName, endedOneShot.storeName]
            var env = h.environment
            env.storeHasAppliedSettings = { shieldedStores.contains($0) }
            env.clearStore = { store in
                h.cleared.append(store)
                shieldedStores.remove(store)
            }
            _ = FlintSchedulesController(environment: env).reload()
            XCTAssertEqual(Set(h.cleared), [disabled.storeName, endedOneShot.storeName])
            // Second reload does not double-clear already-empty stores.
            h.cleared.removeAll()
            _ = FlintSchedulesController(environment: env).reload()
            XCTAssertTrue(h.cleared.isEmpty)
        }

        // 2. Daily Time Limits: disabled limit with orphaned shield/threshold and vanished activity
        do {
            let h = try RuleHarness(); defer { h.clean() }
            var limit = h.install(FlintLimitRule(id: "reload-orphan-limit", name: "Limit", thresholdMinutes: 10,
                breakLevel: .easy, protection: .init(timeZoneID: "UTC")))
            limit.enabled = false
            limit.protection?.revision += 1
            limit.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))
            h.center.held.removeAll()

            var shielded = true
            var clearedThresholds: [String] = []
            var env = h.environment
            env.storeHasAppliedSettings = { $0 == limit.storeName && shielded }
            env.clearStore = { store in
                h.cleared.append(store)
                if store == limit.storeName { shielded = false }
            }
            env.clearLimitThreshold = { clearedThresholds.append($0) }

            FlintLimitsController(environment: env).reload()
            XCTAssertEqual(h.cleared, [limit.storeName])
            XCTAssertEqual(clearedThresholds, [limit.id])
        }

        // 3. Open Limits: deleted rule with pending cleanup receipt and vanished activity
        do {
            let h = try RuleHarness(); defer { h.clean() }
            let open = h.install(FlintOpenLimitRule(id: "reload-orphan-open", name: "Open", opensAllowed: 3,
                breakLevel: .easy, protection: .init(timeZoneID: "UTC")))
            XCTAssertTrue(FlintDesiredRules.save([] as [FlintOpenLimitRule], key: .openLimits, to: h.defaults))
            h.center.held.removeAll()
            FlintPendingRuleCleanup.record([open.activityName], in: h.defaults)

            FlintOpenLimitsController(environment: h.environment).reload()
            XCTAssertEqual(h.cleared, [open.storeName])
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.openLimit.", from: h.defaults).isEmpty)
        }
    }

    func testStaleActivityAndPendingCleanupNeverClearActiveReplacementOwnersSharedStore() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let old = h.install(h.schedule(tier: .hardcore))
        var upgraded = old
        upgraded.schedule.endHour = 18
        let arbiter = FlintRuleArbiter(environment: h.environment)
        guard case let .confirmationRequired(ticket, _) = arbiter.upsert(upgraded) else {
            return XCTFail("expected confirmationRequired")
        }
        XCTAssertEqual(arbiter.upsert(upgraded, confirmation: ticket), .applied)
        h.cleared.removeAll()

        // 1. Late monitor callback for old revision MUST NOT clear active replacement's shared store.
        XCTAssertTrue(FlintRuleMonitor(environment: h.environment).handle(.end, activity: old.activityName))
        XCTAssertTrue(h.cleared.isEmpty, "stale revision callback must never clear active replacement owner's shared store")

        // 2. Stale pending cleanup receipt for old revision MUST NOT clear active replacement's shared store on reload.
        FlintPendingRuleCleanup.record([old.activityName], in: h.defaults)
        var env = h.environment
        env.storeHasAppliedSettings = { $0 == old.storeName }
        _ = FlintSchedulesController(environment: env).reload()
        XCTAssertTrue(h.cleared.isEmpty, "stale pending cleanup must never clear active replacement owner's shared store")
        XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults).isEmpty)
    }

    func testPendingRuleCleanupCoversInactiveWindowEditsLimitBudgetRolloversAndClearsOnSaveRollback() throws {
        // 1. Save failure rolls back and clears FlintPendingRuleCleanup immediately.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            let rule = h.install(h.schedule(tier: .easy))
            var recordedBeforeRollback: Set<String> = []
            var env = h.environment
            env.acceptSave = {
                let pending = FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults)
                if !pending.isEmpty {
                    recordedBeforeRollback = pending
                    return false
                }
                return true
            }
            let arbiter = FlintRuleArbiter(environment: env)
            let result = arbiter.setEnabled(FlintScheduleRule.self, id: rule.id, enabled: false, revision: rule.revision, confirmation: nil)
            if case .confirmationRequired(let ticket, _) = result {
                XCTAssertEqual(
                    arbiter.setEnabled(FlintScheduleRule.self, id: rule.id, enabled: false, revision: rule.revision, confirmation: ticket),
                    .unavailable
                )
            } else {
                XCTAssertEqual(result, .unavailable)
            }
            XCTAssertEqual(recordedBeforeRollback, [rule.activityName],
                           "retiringActivities must record disabled rule before save(all)")
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults).isEmpty,
                          "FlintPendingRuleCleanup.clear must run when save(all) fails")
        }

        // 2. Enabled-to-inactive-window schedule edit: if crash occurs after save(all) before finish(),
        //    reconcileOrphaned clears the orphaned shield when the replacement's new window is inactive.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z")!
            var rule = h.schedule(tier: .easy)
            rule.id = "moved-window"
            rule.schedule = .init(startHour: 9, endHour: 12)
            rule = h.install(rule)
            let oldActivity = rule.activityName

            // Simulate commit of an enabled-to-inactive-window edit (19:00-21:00) followed by crash before finish().
            var moved = rule
            moved.schedule = .init(startHour: 19, endHour: 21)
            let movedRev = rule.revision + 1
            moved.protection?.revision = movedRev
            moved.protection?.activityRevision = movedRev
            moved.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([moved], key: .schedules, to: h.defaults))
            FlintPendingRuleCleanup.record([oldActivity], in: h.defaults)
            h.center.held.removeAll()
            h.center.held[.init(moved.activityName)] = moved.registration()

            _ = FlintSchedulesController(environment: h.environment).reload()
            XCTAssertEqual(h.cleared, [moved.storeName],
                           "reload must clear orphaned shield from enabled-to-inactive-window edit crash")
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults).isEmpty)
        }

        // 3. Enabled-to-inactive-window schedule edit rollback on save failure also clears pending cleanup.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z")!
            var rule = h.schedule(tier: .easy)
            rule.id = "moved-rollback"
            rule.schedule = .init(startHour: 9, endHour: 12)
            rule = h.install(rule)

            var moved = rule
            moved.schedule = .init(startHour: 19, endHour: 21)
            var recordedBeforeRollback: Set<String> = []
            var env = h.environment
            env.acceptSave = {
                let pending = FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults)
                if !pending.isEmpty {
                    recordedBeforeRollback = pending
                    return false
                }
                return true
            }
            let arbiter = FlintRuleArbiter(environment: env)
            guard case let .confirmationRequired(ticket, _) = arbiter.upsert(moved) else {
                return XCTFail("expected confirmationRequired for weakening window move")
            }
            XCTAssertEqual(arbiter.upsert(moved, confirmation: ticket), .unavailable)
            XCTAssertEqual(recordedBeforeRollback, [rule.activityName],
                           "retiringActivities must record enabled-to-inactive-window edit before save(all)")
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults).isEmpty,
                          "failed enabled-to-inactive-window edit save must clear pending cleanup")
        }

        // 4. Time Limit resetTimeBudget rollover via applyQueued: if save(all) fails, pending cleanup
        //    is cleared; if crash happens after save(all) before finish(), reload clears the orphaned store.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-27T23:00:00Z")!
            var limit = FlintLimitRule(id: "rollover-lim", name: "Rollover", thresholdMinutes: 15,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
            let day1Occ = try XCTUnwrap(limit.templateOccurrence(at: h.now))
            limit.protection?.occurrence = day1Occ
            FlintRuleOccurrenceClock.observe(&limit, clock: h.clock)

            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            var nextLimit = limit
            nextLimit.thresholdMinutes = 30
            let limitBaseRev = limit.revision
            nextLimit.protection?.revision = limitBaseRev + 1
            nextLimit.protection?.activityRevision = limitBaseRev + 1
            nextLimit.protection?.queuedChange = nil
            nextLimit.protection?.occurrence = nil
            limit.protection?.queuedChange = .init(
                action: .edit,
                baseRevision: limitBaseRev,
                window: day1Occ,
                snapshot: try JSONEncoder().encode(nextLimit),
                fingerprint: try nextLimit.fingerprint(action: FlintQueuedRuleChange.Action.edit.rawValue)
            )
            XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))
            h.center.held[.init(limit.activityName)] = limit.registration()

            // Advance past midnight; fail save -> pending cleanup must be recorded before save and cleared on rollback.
            h.advance(3600)
            var recordedBeforeRollback: Set<String> = []
            var failEnv = h.environment
            failEnv.acceptSave = {
                let pending = FlintPendingRuleCleanup.load(prefix: "flint.limit.", from: h.defaults)
                if !pending.isEmpty {
                    recordedBeforeRollback = pending
                    return false
                }
                return true
            }
            XCTAssertFalse(FlintRuleArbiter(environment: failEnv).applyQueued(FlintLimitRule.self))
            XCTAssertEqual(recordedBeforeRollback, [limit.activityName],
                           "retiringActivities must record Time Limit resetTimeBudget rollover before save(all)")
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.limit.", from: h.defaults).isEmpty,
                          "applyQueued Time Limit rollover save failure must clear FlintPendingRuleCleanup")

            // Simulate crash between save(all) and finish() for the rollover -> reload clears orphaned store & threshold.
            let nextLimitDay2Occ = nextLimit.templateOccurrence(at: h.now)
            nextLimit.protection?.occurrence = nextLimitDay2Occ
            FlintRuleOccurrenceClock.observe(&nextLimit, clock: h.clock)
            XCTAssertTrue(FlintDesiredRules.save([nextLimit], key: .limits, to: h.defaults))
            FlintPendingRuleCleanup.record([limit.activityName], in: h.defaults)
            h.center.held.removeAll()
            h.center.held[.init(nextLimit.activityName)] = nextLimit.registration()

            var clearedThresholds: [String] = []
            h.cleared.removeAll()
            var reloadEnv = h.environment
            reloadEnv.clearLimitThreshold = { clearedThresholds.append($0) }
            FlintLimitsController(environment: reloadEnv).reload()
            XCTAssertEqual(h.cleared, [nextLimit.storeName],
                           "reload must clear orphaned Time Limit store after resetTimeBudget crash")
            XCTAssertEqual(clearedThresholds, [nextLimit.id])
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.limit.", from: h.defaults).isEmpty)
        }
    }

    func testPrunedActivityMonitorRecoveryViaPendingCleanupAndRetainedStorePreservesGuards() throws {
        // 1. Pruned activity (isRegistered == false) recovers via hasPendingCleanup across end/start/threshold.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            var limit = h.install(FlintLimitRule(id: "pruned-pending-limit", name: "Limit", thresholdMinutes: 15,
                breakLevel: .easy, protection: .init(timeZoneID: "UTC")))
            let oldActivity = limit.activityName
            limit.enabled = false
            limit.protection?.revision += 1
            limit.protection?.activityRevision += 1
            limit.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))
            h.center.held.removeAll() // OS pruned the activity (isRegistered == false)
            FlintPendingRuleCleanup.record([oldActivity], in: h.defaults)

            var clearedThresholds: [String] = []
            var env = h.environment
            env.storeHasAppliedSettings = { _ in false }
            env.clearLimitThreshold = { clearedThresholds.append($0) }

            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.threshold(limit.eventName), activity: oldActivity))
            XCTAssertEqual(h.cleared, [limit.storeName],
                           "pruned activity with pending cleanup receipt must clear orphaned limit store")
            XCTAssertEqual(clearedThresholds, [limit.id])
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.limit.", from: h.defaults).isEmpty)
        }

        // 2. Pruned activity (isRegistered == false) recovers via hasRetainedStore without a receipt,
        //    while never clearing an active replacement owner's shared store.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            var schedule = h.install(h.schedule(tier: .easy))
            let oldActivity = schedule.activityName
            schedule.enabled = false
            schedule.protection?.revision += 1
            schedule.protection?.activityRevision += 1
            schedule.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([schedule], key: .schedules, to: h.defaults))
            h.center.held.removeAll() // isRegistered == false

            var retainedStores: Set<String> = [schedule.storeName]
            var env = h.environment
            env.storeHasAppliedSettings = { retainedStores.contains($0) }
            env.clearStore = { store in
                h.cleared.append(store)
                retainedStores.remove(store)
            }

            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.start, activity: oldActivity))
            XCTAssertEqual(h.cleared, [schedule.storeName],
                           "pruned disabled schedule with retained store must clear orphaned store")

            // Active replacement owner with retained store must NEVER be cleared by a pruned stale callback.
            var activeReplacement = h.schedule(tier: .hardcore)
            activeReplacement.id = schedule.id
            activeReplacement.protection?.revision = schedule.revision + 1
            activeReplacement.protection?.activityRevision = schedule.revision + 1
            let activeOccurrence = activeReplacement.templateOccurrence(at: h.now)
            activeReplacement.protection?.occurrence = activeOccurrence
            FlintRuleOccurrenceClock.observe(&activeReplacement, clock: h.clock)
            XCTAssertTrue(FlintDesiredRules.save([activeReplacement], key: .schedules, to: h.defaults))
            retainedStores.insert(activeReplacement.storeName)
            h.cleared.removeAll()

            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: oldActivity))
            XCTAssertTrue(h.cleared.isEmpty,
                          "pruned callback with hasRetainedStore must never clear active replacement owner")
            XCTAssertTrue(retainedStores.contains(activeReplacement.storeName))
        }

        // 3. Unheld foreign probe (isRegistered == false, no pending cleanup, no retained store)
        //    must still be ignored (preserving cfb1cd60 guard).
        do {
            let h = try RuleHarness(); defer { h.clean() }
            XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
            XCTAssertTrue(FlintDesiredRules.save([] as [FlintLimitRule], key: .limits, to: h.defaults))
            var env = h.environment
            env.storeHasAppliedSettings = { _ in false }

            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.start, activity: "flint.limit.foreign.r1"))
            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.threshold("flint.limit.foreign.r1.threshold"), activity: "flint.limit.foreign.r1"))
            XCTAssertTrue(h.cleared.isEmpty,
                          "unheld foreign start/threshold probes without pending cleanup or retained store must not clear")
        }
    }

    func testMonitorBeforeReloadRolloverCrashClearsOrphanedLimitWithoutLockingDay2Budget() throws {
        // Test both still-registered (.end) and pruned (.threshold) stale oldActivity callbacks before reload().
        for prunedOldActivity in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-27T23:00:00Z"))
            var day1Limit = FlintLimitRule(id: "rollover-day2", name: "Social", thresholdMinutes: 15,
                breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
            day1Limit = h.install(day1Limit)
            let oldActivity = day1Limit.activityName
            FlintLimitThresholds.markReached(day1Limit, at: h.now, in: h.defaults, clock: h.clock)
            XCTAssertTrue(FlintLimitThresholds.hasReached(day1Limit, at: h.now, in: h.defaults, clock: h.clock))

            // Advance into Day 2 and simulate crash after applyQueued save(all) before finish():
            // r2 is saved with Day-2 occurrence, r1 is in FlintPendingRuleCleanup, and Day-1's
            // shield is still present in the shared store.
            h.advance(3600) // 2026-10-28T00:00:00Z (Day 2)
            var day2Limit = day1Limit
            day2Limit.thresholdMinutes = 30
            day2Limit.protection?.revision = day1Limit.revision + 1
            day2Limit.protection?.activityRevision = day1Limit.revision + 1
            day2Limit.protection?.queuedChange = nil
            let day2Occurrence = day2Limit.templateOccurrence(at: h.now)
            day2Limit.protection?.occurrence = day2Occurrence
            FlintRuleOccurrenceClock.observe(&day2Limit, clock: h.clock)
            XCTAssertTrue(FlintDesiredRules.save([day2Limit], key: .limits, to: h.defaults))
            FlintPendingRuleCleanup.record([oldActivity], in: h.defaults)

            h.center.held.removeAll()
            if !prunedOldActivity {
                h.center.held[.init(oldActivity)] = day1Limit.registration(clock: h.clock)
            }
            h.center.held[.init(day2Limit.activityName)] = day2Limit.registration(clock: h.clock)

            // Confirm the exact pre-condition that previously locked Day 2 all day:
            // r2 has occurrence == Day 2 while the old mark belongs to r1 != r2, so
            // canInferCurrentDayShield is true if the Day-1 shield remains present on reload().
            XCTAssertTrue(
                FlintLimitThresholds.canInferCurrentDayShield(for: day2Limit, at: h.now, in: h.defaults, clock: h.clock),
                "precondition: stale Day-1 shield would be inferred as Day-2 exhaustion if left un-cleared"
            )

            var nativeShielded = true
            var clearedThresholds: [String] = []
            var markedThresholds: [String] = []
            var env = h.environment
            env.clearStore = { store in
                h.cleared.append(store)
                if store == day2Limit.storeName { nativeShielded = false }
            }
            env.clearLimitThreshold = { id in
                clearedThresholds.append(id)
                FlintLimitThresholds.clear(id, in: h.defaults)
            }
            env.markLimitThreshold = { limit, date in
                markedThresholds.append(limit.activityName)
                FlintLimitThresholds.markReached(limit, at: date, in: h.defaults, clock: h.clock)
            }
            env.timeLimitIsShielded = { limit, now in
                FlintLimitThresholds.hasReached(limit, at: now, in: h.defaults, clock: h.clock)
                    || FlintEmergencyPassRuleEffects.timeLimitReached(limit, at: now, ledger: h.ledger, clock: h.clock)
                    || (nativeShielded && FlintLimitThresholds.canInferCurrentDayShield(
                        for: limit, at: now, in: h.defaults, clock: h.clock))
            }

            // Stale oldActivity callback arrives BEFORE host reload():
            // must clear the orphaned Day-1 store & threshold via shared hasActiveOwner rather than
            // erasing the pending-cleanup receipt while leaving nativeShielded == true.
            let callback: FlintRuleMonitor.Callback = prunedOldActivity ? .threshold(day1Limit.eventName) : .end
            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(callback, activity: oldActivity))
            XCTAssertFalse(nativeShielded,
                           "monitor-before-reload rollover callback must not drop receipt while leaving Day-1 shield orphaned")
            XCTAssertEqual(h.cleared, [day2Limit.storeName])
            XCTAssertEqual(clearedThresholds, [day2Limit.id])
            XCTAssertNil(h.center.held[.init(oldActivity)])
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.limit.", from: h.defaults).isEmpty)

            // Subsequent host reload() must NOT re-apply shield or mark Day-2 threshold exhausted.
            FlintLimitsController(environment: env).reload()
            XCTAssertTrue(h.appliedLimits.isEmpty,
                          "reload() must not lock the user's fresh Day-2 budget after rollover crash")
            XCTAssertTrue(markedThresholds.isEmpty,
                          "reload() must not mark Day-2 threshold reached from a stale Day-1 shield")
            XCTAssertFalse(nativeShielded)
        }

        // Inverse safety check: if r2 HAS already reached its Day-2 threshold before stale r1 arrives,
        // hasActiveOwner == true must protect r2's live Day-2 shield from being cleared.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T10:00:00Z"))
            var day2Limit = FlintLimitRule(id: "rollover-day2-reached", name: "Social", thresholdMinutes: 30,
                breakLevel: .hardcore, protection: .init(revision: 2, timeZoneID: "UTC"))
            day2Limit.protection?.activityRevision = 2
            day2Limit = h.install(day2Limit)
            var day1Protection = day2Limit.protection
            day1Protection?.revision = 1
            day1Protection?.activityRevision = 1
            let oldActivity = FlintRuleActivity.name(prefix: FlintRuleStoreKey.limits.prefix,
                id: day2Limit.id, protection: day1Protection)
            FlintLimitThresholds.markReached(day2Limit, at: h.now, in: h.defaults, clock: h.clock)
            FlintPendingRuleCleanup.record([oldActivity], in: h.defaults)

            var nativeShielded = true
            var env = h.environment
            env.clearStore = { store in
                h.cleared.append(store)
                if store == day2Limit.storeName { nativeShielded = false }
            }
            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: oldActivity))
            XCTAssertTrue(nativeShielded,
                          "stale r1 callback must never clear r2's store once r2 has reached its Day-2 threshold")
            XCTAssertTrue(h.cleared.isEmpty)
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.limit.", from: h.defaults).isEmpty)
        }
    }

    func testMonitorBeforeReloadInactiveWindowEditCrashClearsStandaloneWebMediaSettings() throws {
        // Test both direct monitor handle(.end) and deferred drainSchedules when only standalone
        // webContent/media settings (not shield.*) are present so scheduleStoreMismatch returns false.
        for viaDrain in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T11:00:00Z"))
            var oldRule = h.schedule(tier: .easy)
            oldRule.id = "moved-webmedia"
            oldRule.schedule = .init(startHour: 9, endHour: 12)
            oldRule = h.install(oldRule)
            let oldActivity = oldRule.activityName

            // Simulate crash after save(all) before finish() for an enabled-to-inactive-window edit (19:00-21:00).
            var moved = oldRule
            moved.schedule = .init(startHour: 19, endHour: 21)
            moved.protection?.revision = oldRule.revision + 1
            moved.protection?.activityRevision = oldRule.revision + 1
            moved.protection?.occurrence = nil
            XCTAssertTrue(FlintDesiredRules.save([moved], key: .schedules, to: h.defaults))
            FlintPendingRuleCleanup.record([oldActivity], in: h.defaults)
            h.center.held[.init(moved.activityName)] = moved.registration(clock: h.clock)

            var hasStandaloneWebOrMedia = true
            var env = h.environment
            // Mirror .live scheduleStoreMismatch: checks shield.* only, returning false for standalone webContent/media.
            env.scheduleStoreMismatch = { _, _ in false }
            env.storeHasAppliedSettings = { $0 == moved.storeName && hasStandaloneWebOrMedia }
            env.clearStore = { store in
                h.cleared.append(store)
                if store == moved.storeName { hasStandaloneWebOrMedia = false }
            }

            if viaDrain {
                let directory = try XCTUnwrap(FlintSleepPair.directory(h.defaults))
                XCTAssertTrue(FlintRuleMonitor(environment: env).drainSchedules(in: directory, fallback: oldActivity))
            } else {
                XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: oldActivity))
            }
            XCTAssertFalse(hasStandaloneWebOrMedia,
                           "stale oldActivity callback before reload() must clear orphaned standalone webContent/media settings")
            XCTAssertEqual(h.cleared, [moved.storeName])
            XCTAssertNil(h.center.held[.init(oldActivity)])
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults).isEmpty)

            // Subsequent host reload() sees clean store and does not double-clear.
            h.cleared.removeAll()
            _ = FlintSchedulesController(environment: env).reload()
            XCTAssertTrue(h.cleared.isEmpty)
            XCTAssertFalse(hasStandaloneWebOrMedia)
        }

        // Inverse safety check: once time enters moved's new active window (19:05), stale oldActivity
        // must NOT clear moved's active shared store even when oldActivity has a pending cleanup receipt.
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T19:05:00Z"))
            var moved = h.schedule(tier: .easy)
            moved.id = "moved-now-active"
            moved.schedule = .init(startHour: 19, endHour: 21)
            moved.protection?.revision = 2
            moved.protection?.activityRevision = 2
            moved = h.install(moved)
            var r1Protection = moved.protection
            r1Protection?.revision = 1
            r1Protection?.activityRevision = 1
            let oldActivity = FlintRuleActivity.name(prefix: FlintRuleStoreKey.schedules.prefix,
                id: moved.id, protection: r1Protection)
            FlintPendingRuleCleanup.record([oldActivity], in: h.defaults)

            var hasStandaloneWebOrMedia = true
            var env = h.environment
            env.storeHasAppliedSettings = { $0 == moved.storeName && hasStandaloneWebOrMedia }
            env.clearStore = { store in
                h.cleared.append(store)
                if store == moved.storeName { hasStandaloneWebOrMedia = false }
            }

            XCTAssertTrue(FlintRuleMonitor(environment: env).handle(.end, activity: oldActivity))
            XCTAssertTrue(hasStandaloneWebOrMedia,
                          "stale oldActivity callback must never clear store once moved schedule window is active")
            XCTAssertTrue(h.cleared.isEmpty)
            XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.rule.", from: h.defaults).isEmpty)
        }
    }

    func testPendingRuleCleanupSaveFlushesDurablyWithFlintSynchronize() throws {
        final class SyncSpyDefaults: UserDefaults {
            var syncCalls = 0
            override func synchronize() -> Bool {
                syncCalls += 1
                return super.synchronize()
            }
        }
        let suite = "flint.tests.pendingCleanupSync.\(UUID().uuidString)"
        let spy = try XCTUnwrap(SyncSpyDefaults(suiteName: suite))
        defer { spy.removePersistentDomain(forName: suite) }
        spy.removePersistentDomain(forName: suite)
        spy.syncCalls = 0

        FlintPendingRuleCleanup.record(["flint.limit.durability.r1"], in: spy)
        XCTAssertEqual(spy.syncCalls, 1, "record must flush pending-cleanup receipt via flintSynchronize()")

        // Duplicate record is a no-op and should not trigger redundant flushes.
        FlintPendingRuleCleanup.record(["flint.limit.durability.r1"], in: spy)
        XCTAssertEqual(spy.syncCalls, 1)

        FlintPendingRuleCleanup.clear(["flint.limit.durability.r1"], in: spy)
        XCTAssertEqual(spy.syncCalls, 2, "clear must flush pending-cleanup receipt removal via flintSynchronize()")
        XCTAssertTrue(FlintPendingRuleCleanup.load(prefix: "flint.limit.", from: spy).isEmpty)
    }
}

// MARK: - Isolated Session Harness for Batch 5B

private final class Session5BHarness {
    let shield = Session5BShield()
    let web = Session5BWebRestrictions()
    let registrar = Session5BRegistrar()
    let store = Session5BStore()
    let suiteName: String
    let defaults: UserDefaults
    let ledgerDirectory: URL
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var monotonic: TimeInterval = 50_000
    var boot: String? = "boot-5b"
    var ledgerMarker: Date?
    var afterStartCommit: () throws -> Void = {}

    init() throws {
        suiteName = "flint.tests.batch5b.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-batch5b-\(UUID().uuidString)", isDirectory: true)
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: ledgerDirectory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func advance(_ seconds: TimeInterval) {
        now.addTimeInterval(seconds)
        monotonic += seconds
    }

    func appSelection(_ names: String...) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = try Set(names.map { try fictionalRuleToken($0) as ApplicationToken })
        return selection
    }

    var flintClock: FlintClock {
        FlintClock(
            now: { [unowned self] in self.now },
            monotonic: { [unowned self] in self.monotonic },
            bootSessionID: { [unowned self] in self.boot },
            calendar: {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: 0)!
                return cal
            }
        )
    }

    func ledger() -> FlintProtectionLedger {
        FlintProtectionLedger(directory: ledgerDirectory, clock: flintClock,
                              initializedMarker: { [unowned self] in self.ledgerMarker },
                              setInitializedMarker: { [unowned self] in self.ledgerMarker = $0 },
                              migrate: { state, now in state.importLegacyPass(.absent, at: now) })
    }

    var controller: FlintSessionController {
        let store = self.store
        let defaults = self.defaults
        let directory = self.ledgerDirectory
        let clock = self.flintClock
        return FlintSessionController(environment: FlintSessionEnvironment(
            store: { store },
            shield: shield,
            webRestrictions: web,
            registrar: registrar,
            isAuthorized: { true },
            clock: clock,
            healthDefaults: { defaults },
            ledger: { [unowned self] in self.ledger() },
            publishStatus: {},
            transitionLock: { FlintSessionTransitionLock(directory: directory, timeout: 0.2) },
            monitorLockTimeout: 1,
            wait: { _ in },
            reconcileEmergencyPass: { true },
            prepareNewSession: { _ in .success(()) },
            recoveryGate: { .enforcing },
            afterStartCommit: { [unowned self] in try self.afterStartCommit() },
            captureRemovalGuard: { false },
            reconcileRemovalGuard: {}
        ))
    }
}

private final class Session5BWebRestrictions: FlintSessionWebRestricting {
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class Session5BShield: FlintSessionShielding {
    var applyCount = 0
    var clearCount = 0
    var failApply: Error?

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
        let encoder = JSONEncoder()
        let parts = selection.applicationTokens.map { (try? encoder.encode($0))?.base64EncodedString() ?? "?" }.sorted()
        return parts.joined(separator: ",")
    }
    func applyBlockList(_ selection: FamilyActivitySelection) throws {
        if let failApply { throw failApply }
        applyCount += 1
    }
    func clear() { clearCount += 1 }
    func retainsAppliedSettings() -> Bool { false }
}

private final class Session5BRegistrar: FlintSessionActivityRegistering {
    var started: [String] = []
    var stopped: [String] = []
    var registered: Set<String> = []
    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        started.append(name); registered.insert(name)
    }
    func stopMonitoring(_ names: [String]) {
        stopped += names; registered.subtract(names)
    }
    func registeredActivityNames() -> Set<String> { registered }
}

private final class Session5BStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var selection: FamilyActivitySelection?
    var sessionSelections: [String: FamilyActivitySelection] = [:]
    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) { active = session }
    func clearActiveSession() { active = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        sessionSelections[sessionID] = selection
    }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { sessionSelections[sessionID] }
    func clearSessionSelection() { sessionSelections.removeAll() }
    func isProtectionStateReadable() -> Bool { true }
}
#endif
