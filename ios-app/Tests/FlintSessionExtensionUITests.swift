import Combine
import FamilyControls
import FlintCore
import ManagedSettings
import SwiftUI
import UIKit
import XCTest
@testable import Flint

/// SwiftUI hosting, ViewModel, RuleNumberEntry binding, Easy Break Budget suppression-lift,
/// and contrast/layout regression tests for Add-Only Tightening Batch 2 (`EXT-S01..EXT-S08`).
/// Runs without booting a simulator in unit-test builds.
@MainActor
final class FlintSessionExtensionUITests: XCTestCase {

    private func makeClock(now: Date, timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!) -> FlintClock {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return FlintClock(
            now: { now },
            monotonic: { 10_000 },
            bootSessionID: { "ui-test-boot" },
            calendar: { cal }
        )
    }

    private func selection(apps: [String] = ["AppA"]) throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection(includeEntireCategory: false)
        sel.applicationTokens = try Set(apps.map { try fictionalRuleToken($0) as ApplicationToken })
        return sel
    }

    private func makeSession(
        id: String = "ext-session-1",
        now: Date,
        remainingMinutes: Int? = 30,
        level: BreakLevel = .hardcore,
        allowList: Bool = false,
        pomodoro: FlintPomodoroPlan? = nil,
        removalGuard: Bool? = nil
    ) -> FlintActiveSession {
        let startedAt = now.addingTimeInterval(-15 * 60)
        let endsAt = remainingMinutes.map { now.addingTimeInterval(TimeInterval($0) * 60) }
        return FlintActiveSession(
            id: id,
            name: pomodoro == nil ? "Deep work" : "Pomodoro",
            startedAt: startedAt,
            endsAt: endsAt,
            breakLevel: level,
            monitorName: "flint.session.ui-test",
            plannedDuration: endsAt.map { $0.timeIntervalSince(startedAt) },
            removalGuard: removalGuard,
            pomodoro: pomodoro,
            allowListMode: allowList ? true : nil
        )
    }

    // MARK: - EXT-S01: Timed Block List SessionView fits 375pt Light & Dark, Default & AX5

    func testEXTS01_TimedBlockListSessionViewFits375ptLightDarkDefaultAX5() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let session = makeSession(now: now, remainingMinutes: 30, level: .hardcore)
        let frozen = try selection(apps: ["AppA", "AppB"])
        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [] },
            loadActiveSelection: { _ in frozen }
        )
        vm.sessionClock = makeClock(now: now)
        let auth = AuthorizationModel(readStatus: { .approved }, request: {})
        let view = SessionView(vm: vm, auth: auth, readRecoveryGate: { .enforcing })

        for scheme in [ColorScheme.light, .dark] {
            for typeSize in [DynamicTypeSize.large, .accessibility5] {
                let host = UIHostingController(
                    rootView: view
                        .environment(\.colorScheme, scheme)
                        .environment(\.dynamicTypeSize, typeSize)
                )
                let size = host.sizeThatFits(in: CGSize(width: 375, height: 812))
                XCTAssertLessThanOrEqual(size.width, 375.5, "SessionView must not overflow 375pt (\(scheme), \(typeSize))")
                XCTAssertGreaterThan(size.height, 200)
            }
        }
    }

    // MARK: - EXT-S02: Allow List vs Open-Ended vs Pomodoro visibility rules

    func testEXTS02_EligibilityForAllowListOpenEndedAndPomodoro() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let clock = makeClock(now: now)

        let allowList = makeSession(now: now, remainingMinutes: 30, level: .harder, allowList: true)
        XCTAssertTrue(allowList.endsAt != nil && allowList.pomodoro == nil)
        XCTAssertGreaterThan(FlintSessionExtensionMath.maxAddableMinutes(for: allowList, clock: clock), 0)

        let openEnded = makeSession(now: now, remainingMinutes: nil, level: .easy)
        XCTAssertNil(openEnded.endsAt)
        XCTAssertEqual(FlintSessionExtensionMath.maxAddableMinutes(for: openEnded, clock: clock), 0)

        let plan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 3))
        let pomo = makeSession(now: now, remainingMinutes: plan.totalMinutes, level: .hardcore, pomodoro: plan)
        XCTAssertNotNil(pomo.pomodoro)
        XCTAssertEqual(FlintSessionExtensionMath.maxAddableMinutes(for: pomo, clock: clock), 0)
    }

    // MARK: - EXT-S03: Disabled states expose exact calm accessibility hints

    func testEXTS03_DisabledStatesExposeExactCalmAccessibilityHints() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let clock = makeClock(now: now)
        let session = makeSession(now: now, remainingMinutes: 30, level: .hardcore, removalGuard: true)
        let frozen = try selection()

        func makeAuth(_ status: AuthorizationStatus) -> AuthorizationModel {
            let model = AuthorizationModel(readStatus: { status }, request: {})
            model.refresh()
            return model
        }

        // 1. Unauthorized
        let vm1 = SessionViewModel(
            initialSession: session, observeLifecycle: false,
            breakStatus: { .init() }, breakPreview: { .unavailable },
            loadGroups: { [] }, loadActiveSelection: { _ in frozen }
        )
        vm1.sessionClock = clock
        let viewUnauth = SessionView(vm: vm1, auth: makeAuth(.denied), readRecoveryGate: { .enforcing })
        XCTAssertEqual(viewUnauth.extendDisabledHint(for: session), "Restore Screen Time access before extending this session.")

        // 2. Emergency Pass recovery suspended
        let viewRecovery = SessionView(
            vm: vm1,
            auth: makeAuth(.approved),
            readRecoveryGate: { .suspended(until: now.addingTimeInterval(600)) }
        )
        XCTAssertEqual(viewRecovery.extendDisabledHint(for: session), "Resume protection before extending this session.")

        // 3. Unavailable recovery gate
        let viewUnavailable = SessionView(
            vm: vm1,
            auth: makeAuth(.approved),
            readRecoveryGate: { .unavailable }
        )
        XCTAssertEqual(viewUnavailable.extendDisabledHint(for: session), "Protection state unavailable right now.")

        // 4. Removal guard deferred-off pending (and B3 regression: zero I/O during 1 Hz tick/body reads)
        var removalGuardReads = 0
        let vmGuard = SessionViewModel(
            initialSession: session, observeLifecycle: false,
            breakStatus: { .init() }, breakPreview: { .unavailable },
            loadGroups: { [] }, loadActiveSelection: { _ in frozen },
            readRemovalGuardOffPending: { _ in
                removalGuardReads += 1
                return (true, session.endsAt)
            }
        )
        vmGuard.sessionClock = clock
        XCTAssertEqual(removalGuardReads, 1, "init should populate cached activeRemovalGuardOffPending once")
        let viewGuard = SessionView(vm: vmGuard, auth: makeAuth(.approved), readRecoveryGate: { .enforcing })
        for _ in 0..<5 {
            vmGuard.tick()
            let guardHint = try XCTUnwrap(viewGuard.extendDisabledHint(for: session))
            XCTAssertTrue(guardHint.contains("App deletion restriction turns off at"))
            XCTAssertTrue(guardHint.contains("Re-enable it in Settings before extending this session."))
        }
        XCTAssertEqual(removalGuardReads, 1, "1 Hz tick() and extendDisabledHint must perform zero disk/lock I/O")
        vmGuard.refreshRemovalGuardOffPending()
        XCTAssertEqual(removalGuardReads, 2, "Explicit refresh updates cached activeRemovalGuardOffPending")

        // 5. Already at 23h 59m cap
        let atCap = makeSession(now: now, remainingMinutes: 23 * 60 + 59, level: .hardcore)
        let vmCap = SessionViewModel(
            initialSession: atCap, observeLifecycle: false,
            breakStatus: { .init() }, breakPreview: { .unavailable },
            loadGroups: { [] }, loadActiveSelection: { _ in frozen }
        )
        vmCap.sessionClock = clock
        let viewCap = SessionView(vm: vmCap, auth: makeAuth(.approved), readRecoveryGate: { .enforcing })
        XCTAssertEqual(viewCap.extendDisabledHint(for: atCap), "This session is already at the 23h 59m maximum.")
    }

    // MARK: - EXT-S04: Midnight rollover preview, Hardcore warning, zero raw FlintBrand.ember

    func testEXTS04_MidnightRolloverPreviewCardAndZeroRawEmber() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(cal.date(from: DateComponents(
            timeZone: cal.timeZone, year: 2026, month: 6, day: 15, hour: 23, minute: 15, second: 0
        )))
        let clock = makeClock(now: now, timeZone: cal.timeZone)
        let session = makeSession(now: now, remainingMinutes: 30, level: .hardcore) // ends at 11:45 PM

        let preview = try XCTUnwrap(
            FlintSessionExtensionMath.previewEnd(for: session, additionalMinutes: 30, clock: clock)
        )
        XCTAssertTrue(preview.crossesMidnight)
        XCTAssertEqual(cal.component(.hour, from: preview.newEnd), 0)
        XCTAssertEqual(cal.component(.minute, from: preview.newEnd), 15)

        // Confirm confirmation banner copy includes "tomorrow" on rollover.
        let extendedSession = FlintActiveSession(
            id: session.id, name: session.name, startedAt: session.startedAt, endsAt: preview.newEnd,
            breakLevel: .hardcore, monitorName: "m2", plannedDuration: 75 * 60
        )
        let banner = SessionViewModel.extendConfirmationText(session: extendedSession, addedMinutes: 30, clock: clock)
        XCTAssertTrue(banner.hasPrefix("Extended by 30 min · ends tomorrow, "))

        // Static source guard: zero raw `FlintBrand.ember` (only `FlintBrand.emberText`) in ExtendSessionSheet.swift code.
        let sheetURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Flint/Features/Today/ExtendSessionSheet.swift")
        let source = try String(contentsOf: sheetURL, encoding: .utf8)
        let codeLines = source
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        let rawEmberMatches = codeLines.components(separatedBy: "FlintBrand.ember")
            .dropFirst()
            .filter { !$0.hasPrefix("Text") }
        XCTAssertTrue(rawEmberMatches.isEmpty, "ExtendSessionSheet must never use raw FlintBrand.ember on Light ground")
    }

    // MARK: - EXT-S05: Max-addable cap pills & RuleNumberEntry non-optional Int seed validation

    func testEXTS05_MaxAddable25And0PillsAndRuleNumberEntrySeedValidation() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let clock = makeClock(now: now)

        // maxAddable == 25 -> 1414 minutes remaining (1439 - 25 = 1414).
        let session25 = makeSession(now: now, remainingMinutes: 1414, level: .hardcore)
        let max25 = FlintSessionExtensionMath.maxAddableMinutes(for: session25, clock: clock)
        XCTAssertEqual(max25, 25)
        XCTAssertTrue(15 <= max25)
        XCTAssertFalse(30 <= max25)
        XCTAssertFalse(60 <= max25)

        // RuleNumberEntry non-optional Int seed matches draft.original (`canEdit == true`).
        let seed = min(max(15, 1), max25)
        let draft = RuleNumberDraft(original: seed, range: 1...max25, step: 1)
        XCTAssertEqual(seed, draft.original)
        XCTAssertNil(draft.applying("0", current: seed, enabled: true))
        XCTAssertNil(draft.applying("-5", current: seed, enabled: true))
        XCTAssertNil(draft.applying("26", current: seed, enabled: true))
        XCTAssertNil(draft.applying("abc", current: seed, enabled: true))
        XCTAssertEqual(draft.applying("20", current: seed, enabled: true), 20)

        // maxAddable == 0 -> Custom minutes button disabled (never opens RuleNumberEntry with empty range).
        let session0 = makeSession(now: now, remainingMinutes: 1439, level: .hardcore)
        XCTAssertEqual(FlintSessionExtensionMath.maxAddableMinutes(for: session0, clock: clock), 0)
    }

    // MARK: - EXT-S06: ExtendSessionSheet fits 375pt Light & Dark, Default & AX5

    func testEXTS06_ExtendSessionSheetFits375ptDefaultAndAX5LightAndDark() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let session = makeSession(now: now, remainingMinutes: 30, level: .hardcore)
        let vm = SessionViewModel(
            initialSession: session, observeLifecycle: false,
            breakStatus: { .init() }, breakPreview: { .unavailable },
            loadGroups: { [] }, loadActiveSelection: { _ in nil }
        )
        vm.sessionClock = makeClock(now: now)
        let sheet = ExtendSessionSheet(vm: vm, expectedSessionID: session.id, onClose: {})

        for scheme in [ColorScheme.light, .dark] {
            for typeSize in [DynamicTypeSize.large, .accessibility5] {
                let host = UIHostingController(
                    rootView: sheet
                        .environment(\.colorScheme, scheme)
                        .environment(\.dynamicTypeSize, typeSize)
                )
                let size = host.sizeThatFits(in: CGSize(width: 375, height: 812))
                XCTAssertLessThanOrEqual(size.width, 375.5, "ExtendSessionSheet must not overflow 375pt (\(scheme), \(typeSize))")
                XCTAssertGreaterThan(size.height, 200)
            }
        }
    }

    // MARK: - EXT-S07: Commit refreshes SessionViewModel, clears Harder waits, lifts Easy suppression

    func testEXTS07_CommitClearsHarderWaitsAndLiftsEasyBreakSuppressionSynchronously() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let clock = makeClock(now: now)

        // 1. Harder session with active harderStop and breakWait clears both synchronously on extend.
        let harder = makeSession(id: "harder-1", now: now, remainingMinutes: 20, level: .harder)
        let harderExtended = makeSession(id: "harder-1", now: now, remainingMinutes: 50, level: .harder)
        var configChanges = 0
        let obs = NotificationCenter.default.addObserver(
            forName: .flintProtectionConfigurationChanged, object: nil, queue: .main
        ) { _ in configChanges += 1 }
        defer { NotificationCenter.default.removeObserver(obs) }

        let vmHarder = SessionViewModel(
            initialSession: harder, observeLifecycle: false,
            breakStatus: { .init() }, breakPreview: { .unavailable },
            loadGroups: { [] }, loadActiveSelection: { _ in nil },
            extendSession: { _, minutes in
                .extended(session: harderExtended, previousEndsAt: harder.endsAt!, addedMinutes: minutes)
            }
        )
        vmHarder.sessionClock = clock
        vmHarder.setPendingWaitsForTesting(
            harderStop: .waiting(until: now.addingTimeInterval(60), total: 60),
            breakWait: .ready(total: 60)
        )
        XCTAssertNotNil(vmHarder.harderStop)
        XCTAssertNotNil(vmHarder.breakWait)

        let resHarder = vmHarder.extendActiveSession(expectedSessionID: harder.id, additionalMinutes: 30)
        XCTAssertEqual(resHarder, .extended(session: harderExtended, previousEndsAt: harder.endsAt!, addedMinutes: 30))
        XCTAssertNil(vmHarder.harderStop, "harderStop must clear synchronously (Adjustment 6)")
        XCTAssertNil(vmHarder.breakWait, "breakWait must clear synchronously (Adjustment 6)")
        XCTAssertEqual(vmHarder.active?.endsAt, harderExtended.endsAt)
        XCTAssertEqual(vmHarder.remaining, 50 * 60, accuracy: 1)
        XCTAssertTrue(vmHarder.extendConfirmationMessage?.hasPrefix("Extended by 30 min") == true)
        XCTAssertEqual(configChanges, 1)

        vmHarder.dismissExtendConfirmation()
        XCTAssertNil(vmHarder.extendConfirmationMessage)

        // 2. Easy Break Budget short-session suppression lifts synchronously once newRemaining > cooldownRemaining,
        //    while 3/3 exhausted stays locked (Adjustment 7 / EXT-U14 / EXT-S07).
        let easyShort = makeSession(id: "easy-1", now: now, remainingMinutes: 8, level: .easy)
        let easyExtended = makeSession(id: "easy-1", now: now, remainingMinutes: 23, level: .easy)
        var currentPreview = FlintOrdinaryBreakPreview(
            kind: .easyCooldown(remaining: 9 * 60 + 50, remainingBreaks: 2),
            message: "Next break in 09:50 · 2 breaks left",
            statusLine: "Next break in 09:50 · 2 breaks left",
            remainingBreaks: 2
        )
        let vmEasy = SessionViewModel(
            initialSession: easyShort, observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { currentPreview },
            loadGroups: { [] }, loadActiveSelection: { _ in nil },
            extendSession: { _, minutes in
                .extended(session: easyExtended, previousEndsAt: easyShort.endsAt!, addedMinutes: minutes)
            }
        )
        vmEasy.sessionClock = clock
        vmEasy.refreshBreakStatus()
        XCTAssertTrue(vmEasy.isBreakCooldownSuppressedBySessionEnd)
        XCTAssertEqual(vmEasy.breakCooldownStatusLine, "No more breaks before this session ends")

        _ = vmEasy.extendActiveSession(expectedSessionID: easyShort.id, additionalMinutes: 15)
        XCTAssertFalse(vmEasy.isBreakCooldownSuppressedBySessionEnd, "Suppression must lift synchronously once remaining > cooldown")
        XCTAssertEqual(vmEasy.breakCooldownStatusLine, "Next break in 09:50 · 2 breaks left")

        // 3/3 exhausted remains locked after extend.
        currentPreview = FlintOrdinaryBreakPreview(
            kind: .easyBudgetExhausted,
            message: "No breaks left this session",
            statusLine: "No breaks left this session",
            remainingBreaks: 0
        )
        _ = vmEasy.extendActiveSession(expectedSessionID: easyShort.id, additionalMinutes: 15)
        XCTAssertEqual(vmEasy.breakPreview.kind, .easyBudgetExhausted)
        XCTAssertEqual(vmEasy.breakPreview.statusLine, "No breaks left this session")
    }

    // MARK: - EXT-S08: Refusal error copy and DEBUG preview fixture coverage

    func testEXTS08_RefusalErrorCopyAndPreviewFixtureCoverage() {
        XCTAssertEqual(
            SessionViewModel.extendErrorText(for: .armingFailed),
            "iOS couldn't schedule the new end time, so your current end time stayed unchanged. Try again."
        )
        XCTAssertEqual(
            SessionViewModel.extendErrorText(for: .sessionEnded),
            "This session ended."
        )
        XCTAssertEqual(
            SessionViewModel.extendErrorText(for: .sessionChanged),
            "Session updated."
        )
        XCTAssertTrue(
            SessionViewModel.extendErrorText(for: .removalGuardOffPending(until: Date()))
                .contains("Re-enable it in Settings before extending this session.")
        )

        #if DEBUG
        let openEnded = SessionTightenPreviewFixture.loadConfiguration(
            arguments: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewSessionOpenEnded"]
        )
        XCTAssertNil(openEnded?.session.endsAt)

        let nearMidnight = SessionTightenPreviewFixture.loadConfiguration(
            arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionEndNearMidnight"]
        )
        XCTAssertNotNil(nearMidnight?.clockOverride)

        let cap25 = SessionTightenPreviewFixture.loadConfiguration(
            arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionRemainingMinutes", "1414"]
        )
        XCTAssertNotNil(cap25?.session.endsAt)
        XCTAssertNotNil(cap25?.clockOverride)
        if let cap25Session = cap25?.session, let cap25Clock = cap25?.clockOverride {
            XCTAssertEqual(
                FlintSessionExtensionMath.maxAddableMinutes(for: cap25Session, clock: cap25Clock),
                25
            )
        }

        let guardPending = SessionTightenPreviewFixture.loadConfiguration(
            arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewRemovalGuardOffPending"]
        )
        XCTAssertEqual(guardPending?.removalGuardOffPending, true)

        if let session = nearMidnight?.session {
            XCTAssertEqual(
                SessionTightenPreviewFixture.extendOutcomeOverride(
                    session: session,
                    arguments: ["-FlintUIPreviewExtendOutcome", "armingFailed"]
                ),
                .armingFailed
            )
            XCTAssertEqual(
                SessionTightenPreviewFixture.extendOutcomeOverride(
                    session: session,
                    arguments: ["-FlintUIPreviewExtendOutcome", "sessionEnded"]
                ),
                .sessionEnded
            )
        }
        #endif
    }

    // MARK: - 3B-4: ExtendSessionSheet .recoverySuspended lifecycle sync & stub fallback

    func test3B4_02_RecoverySuspendedSyncsLifecycleViewModelAndDismissesExtendSheetWithSingleAnnouncement() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let clock = makeClock(now: now)
        let session = makeSession(id: "ext-recovery-1", now: now, remainingMinutes: 30, level: .hardcore)
        let frozen = try selection(apps: ["AppA"])
        var storedActive: FlintActiveSession? = session

        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: true,
            observeConfigurationChanges: false,
            breakStatus: { .init() },
            breakPreview: {
                .init(
                    kind: .easyCooldown(remaining: 240, remainingBreaks: 1),
                    message: "Next break in 04:00 · 1 break left",
                    statusLine: "Next break in 04:00 · 1 break left",
                    remainingBreaks: 1
                )
            },
            loadGroups: { [] },
            loadActiveSelection: { id in id == session.id ? frozen : nil },
            extendSession: { _, _ in
                storedActive = nil
                return .recoverySuspended
            },
            readRemovalGuardOffPending: { _ in (false, nil) },
            loadSleepAllowGroupID: { nil },
            readActiveSession: { storedActive }
        )
        vm.sessionClock = clock
        vm.refreshBreakStatus()
        XCTAssertNotNil(vm.active)
        XCTAssertEqual(vm.activeSelection, frozen)
        XCTAssertTrue(vm.hasBreakCooldownAnchorForTesting)

        let outcome = vm.extendActiveSession(expectedSessionID: session.id, additionalMinutes: 15)
        XCTAssertEqual(outcome, .recoverySuspended)
        XCTAssertNil(vm.active, "3B4-02: lifecycle SessionViewModel must clear vm.active on .recoverySuspended")
        XCTAssertNil(vm.activeSelection)
        XCTAssertFalse(vm.hasBreakCooldownAnchorForTesting)

        let resolution = ExtendSessionSheet.resolveCommit(
            outcome: outcome,
            activeAfterCommit: vm.active != nil,
            clock: clock
        )
        XCTAssertTrue(resolution.shouldDismiss)
        XCTAssertNil(resolution.inlineError)
        XCTAssertEqual(
            resolution.announcement,
            "Protection is paused for Emergency Pass recovery, and this session ended."
        )
    }

    func test3B4_04_NonLifecycleStubKeepsExtendSheetOpenWithDangerFallback() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let clock = makeClock(now: now)
        let session = makeSession(id: "ext-stub-1", now: now, remainingMinutes: 30, level: .hardcore)
        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [] },
            loadActiveSelection: { _ in nil },
            extendSession: { _, _ in .recoverySuspended }
        )
        vm.sessionClock = clock

        let outcome = vm.extendActiveSession(expectedSessionID: session.id, additionalMinutes: 15)
        XCTAssertEqual(outcome, .recoverySuspended)
        XCTAssertEqual(vm.active?.id, session.id, "3B4-04: non-lifecycle stub must keep vm.active intact")

        let resolution = ExtendSessionSheet.resolveCommit(
            outcome: outcome,
            activeAfterCommit: vm.active != nil,
            clock: clock
        )
        XCTAssertFalse(resolution.shouldDismiss)
        XCTAssertEqual(
            resolution.inlineError,
            "Protection is paused for Emergency Pass recovery. Resume protection in Flint first."
        )
        XCTAssertEqual(
            resolution.announcement,
            "Protection is paused for Emergency Pass recovery. Resume protection in Flint first."
        )
    }
}
