import Combine
import FamilyControls
import FlintCore
import ManagedSettings
import SwiftUI
import UIKit
import XCTest
@testable import Flint

/// ViewModel, Glance privacy, saved-group exclusion, and 375pt AX5 layout hosting tests for
/// Add-Only Mid-Session Tightening (Batch 1). Runs without booting a simulator in host/unit builds.
@MainActor
final class FlintSessionTighteningUITests: XCTestCase {

    private func selection(
        apps: [String] = [],
        categories: [String] = [],
        webs: [String] = [],
        includeEntireCategory: Bool = false
    ) throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection(includeEntireCategory: includeEntireCategory)
        sel.applicationTokens = try Set(apps.map { try fictionalRuleToken($0) as ApplicationToken })
        sel.categoryTokens = try Set(categories.map { try fictionalRuleToken($0) as ActivityCategoryToken })
        sel.webDomainTokens = try Set(webs.map { try fictionalRuleToken($0) as WebDomainToken })
        return sel
    }

    private func activeSession(
        id: String = "session-1",
        level: BreakLevel = .hardcore,
        allowList: Bool = false,
        pomodoro: FlintPomodoroPlan? = nil
    ) -> FlintActiveSession {
        let now = Date()
        return FlintActiveSession(
            id: id,
            name: pomodoro == nil ? "Deep work" : "Pomodoro",
            startedAt: now.addingTimeInterval(-600),
            endsAt: now.addingTimeInterval(1800),
            breakLevel: level,
            monitorName: "flint.session.test",
            plannedDuration: 2400,
            pomodoro: pomodoro,
            allowListMode: allowList ? true : nil
        )
    }

    func testTightenUpdatesPublishedActiveSelectionPostsNotificationAndUsesCoreReturnCopy() throws {
        let session = activeSession()
        let frozen = try selection(apps: ["AppA"])
        let added = try selection(apps: ["AppB", "AppC"])
        let merged = try selection(apps: ["AppA", "AppB", "AppC"])

        var breakRefreshes = 0
        var configChangeNotifications = 0
        let token = NotificationCenter.default.addObserver(
            forName: .flintProtectionConfigurationChanged,
            object: nil,
            queue: .main
        ) { _ in configChangeNotifications += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        var nextOutcome: FlintSessionTightenOutcome = .applied(
            merged: merged,
            added: added,
            addedCounts: FlintSessionTightenAddedCounts(applications: 2)
        )

        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: {
                breakRefreshes += 1
                return .init()
            },
            breakPreview: { .unavailable },
            loadGroups: { [] },
            loadActiveSelection: { _ in frozen },
            tightenBlockList: { _, _ in nextOutcome }
        )

        var publishedSelections: [FamilyActivitySelection?] = []
        let cancellable = vm.$activeSelection.dropFirst().sink { publishedSelections.append($0) }
        defer { cancellable.cancel() }

        XCTAssertEqual(vm.activeSelection, frozen)
        let outcome = vm.tightenActiveBlockList(expectedSessionID: session.id, additions: added)
        XCTAssertEqual(outcome, nextOutcome)
        XCTAssertEqual(vm.activeSelection, merged)
        XCTAssertEqual(publishedSelections.last ?? nil, merged)
        XCTAssertEqual(vm.tightenConfirmationMessage, "Added 2 apps to this session.")
        XCTAssertEqual(configChangeNotifications, 1)
        XCTAssertGreaterThanOrEqual(breakRefreshes, 1)

        // Core's returned outcome (.appliedDeferredToFocus) drives confirmation copy strictly,
        // even if vm.pomodoroPhase is nil or out of date (phase-boundary crossing, INV-8 / AT-U15).
        let extra = try selection(webs: ["Site1"])
        let merged2 = try selection(apps: ["AppA", "AppB", "AppC"], webs: ["Site1"])
        nextOutcome = .appliedDeferredToFocus(
            merged: merged2,
            added: extra,
            addedCounts: FlintSessionTightenAddedCounts(webDomains: 1)
        )
        _ = vm.tightenActiveBlockList(expectedSessionID: session.id, additions: extra)
        XCTAssertEqual(vm.activeSelection, merged2)
        XCTAssertEqual(vm.tightenConfirmationMessage, "Added 1 site. They'll block when focus resumes.")
        XCTAssertEqual(configChangeNotifications, 2)
    }

    func testSleepAllowGroupExcludedFromSavedGroupsAndRejectedOnValidationATS09() throws {
        let sleepGroup = FlintAppGroup(id: "sleep-essentials", name: "Essentials", selection: try selection(apps: ["Phone", "Messages"]))
        let socialGroup = FlintAppGroup(id: "social-group", name: "Social", selection: try selection(apps: ["SocialApp"]))
        let session = activeSession()

        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [sleepGroup, socialGroup] },
            loadActiveSelection: { _ in try? self.selection(apps: ["AppA"]) },
            loadSleepAllowGroupID: { "sleep-essentials" }
        )
        vm.refreshGroups()

        XCTAssertEqual(vm.tightenEligibleSavedGroups.map(\.id), ["social-group"])
        XCTAssertEqual(vm.validateTightenGroupAddition(sleepGroup), .failure(.changed))
        XCTAssertEqual(vm.validateTightenGroupAddition(socialGroup), .success(socialGroup.selection))
    }

    func testValidateTightenGroupAdditionHandlesUnavailableAndStaleGroupsATS04() throws {
        let socialGroup = FlintAppGroup(id: "social-group", name: "Social", selection: try selection(apps: ["SocialApp"]))
        var currentGroups: [FlintAppGroup]? = [socialGroup]
        let vm = SessionViewModel(
            initialSession: activeSession(),
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { currentGroups },
            loadActiveSelection: { _ in try? self.selection(apps: ["AppA"]) },
            loadSleepAllowGroupID: { nil }
        )
        vm.refreshGroups()
        XCTAssertFalse(vm.groupsUnavailable)

        // Group removed before tap -> fails with .changed and refreshes savedGroups.
        currentGroups = []
        XCTAssertEqual(vm.validateTightenGroupAddition(socialGroup), .failure(.changed))
        XCTAssertTrue(vm.savedGroups.isEmpty)

        // Storage unavailable -> fails with .unavailable and marks groupsUnavailable.
        currentGroups = nil
        XCTAssertEqual(vm.validateTightenGroupAddition(socialGroup), .failure(.unavailable))
        XCTAssertTrue(vm.groupsUnavailable)
    }

    func testGlanceActivityPlanAndContentStateContainZeroTargetNamesATU14() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let session = FlintActiveSession(
            id: "glance-tighten-session",
            name: "Focus",
            startedAt: now.addingTimeInterval(-300),
            endsAt: now.addingTimeInterval(1500),
            breakLevel: .hardcore,
            monitorName: "flint.session.glance"
        )
        let input = FlintGlanceInput(
            protection: .enforcing,
            checkedAt: now,
            validUntil: now.addingTimeInterval(1500),
            session: .init(
                id: session.id,
                cause: .manual,
                tier: "Hardcore",
                isArmed: true,
                startedAt: session.startedAt,
                endsAt: try XCTUnwrap(session.endsAt),
                name: session.name
            ),
            protectionEndsAt: session.endsAt,
            next: nil,
            history: .init(availability: .empty, seconds: 0, inProgress: true, readAt: now),
            headline: .init(name: session.name, kind: "session", tier: "Hardcore", endsAt: session.endsAt),
            activeFocusSessionID: session.id
        )
        let plan = try XCTUnwrap(FlintGlanceActivityPlan.make(input, optedIn: true, systemEnabled: true, at: now))
        XCTAssertEqual(plan.cause, "Focus")
        if #available(iOS 16.1, *) {
            let state = FlintFocusActivityAttributes.ContentState(
                cause: plan.cause,
                tier: plan.tier,
                startedAt: plan.startedAt,
                endsAt: plan.endsAt,
                staleAt: plan.staleAt,
                needsCheck: false,
                phase: plan.phase,
                phaseEndsAt: plan.phaseEndsAt
            )
            let encoded = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
            XCTAssertFalse(encoded.contains("SecretApp"))
            XCTAssertFalse(encoded.contains("secret-site"))
            XCTAssertEqual(state.cause, "Focus")
        }
    }

    func testAddToSessionBlockSheetAndSessionViewFit375ptDefaultAndAX5LightAndDark() throws {
        let frozen = try selection(apps: ["AppA", "AppB"])
        let group = FlintAppGroup(id: "g1", name: "Social & distracting news feeds", selection: try selection(apps: ["AppC"]))
        let session = activeSession(level: .hardcore)
        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [group] },
            loadActiveSelection: { _ in frozen },
            loadSleepAllowGroupID: { nil }
        )
        vm.refreshGroups()

        let sheet = AddToSessionBlockSheet(vm: vm, expectedSessionID: session.id, onClose: {})
        for scheme in [ColorScheme.light, .dark] {
            for typeSize in [DynamicTypeSize.large, .accessibility5] {
                let host = UIHostingController(
                    rootView: sheet
                        .environment(\.colorScheme, scheme)
                        .environment(\.dynamicTypeSize, typeSize)
                )
                let size = host.sizeThatFits(in: CGSize(width: 375, height: 812))
                XCTAssertLessThanOrEqual(size.width, 375.5, "Sheet must not overflow 375pt (\(scheme), \(typeSize))")
                XCTAssertGreaterThan(size.height, 200)
            }
        }
    }

    #if DEBUG
    func testDebugPreviewFixturesCoverAllSimulatorScenarios() {
        let hardcore = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "hardcore"])
        XCTAssertNotNil(hardcore?.activeSelection)
        XCTAssertEqual(hardcore?.session.isAllowList, false)

        let allow = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionAllowList"])
        XCTAssertEqual(allow?.session.isAllowList, true)

        let nilSel = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionNilSelection"])
        XCTAssertNil(nilSel?.activeSelection)

        let rest = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionPomodoro", "rest"])
        XCTAssertEqual(rest?.pomodoroPhase?.kind, .rest)

        let longRest = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionPomodoro", "longRest"])
        XCTAssertEqual(longRest?.pomodoroPhase?.kind, .longRest)

        let onBreak = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewSessionOrdinaryBreak"])
        XCTAssertNotNil(onBreak?.ordinaryBreak)

        let withSleep = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionGroups", "withSleepAllow"])
        XCTAssertEqual(withSleep?.sleepAllowGroupID, "preview-sleep-essentials")
        XCTAssertEqual(withSleep?.groups?.count, 2)

        let overBoth = SessionTightenPreviewFixture.loadConfiguration(arguments: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewTightenDraft", "overBoth"])
        let draftBoth = SessionTightenPreviewFixture.initialDraftAdditions(arguments: ["-FlintUIPreviewTightenDraft", "overBoth"])
        let eval = FlintSessionTightenDraftEvaluation.evaluate(frozen: overBoth!.activeSelection!, additions: draftBoth)
        XCTAssertTrue(eval.capOverflow.exceedsApplications)
        XCTAssertTrue(eval.capOverflow.exceedsWebDomains)
    }
    #endif

    // MARK: - 3B-4: .recoverySuspended sheet sync, updateActive(nil) hygiene, and Luma Part 1A contract

    func test3B4_01_RecoverySuspendedSyncsLifecycleViewModelAndDismissesTightenSheetWithSingleAnnouncement() throws {
        let session = activeSession(id: "tighten-recovery-1", level: .hardcore)
        let frozen = try selection(apps: ["AppA"])
        let added = try selection(apps: ["AppB"])
        var storedActive: FlintActiveSession? = session

        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: true,
            observeConfigurationChanges: false,
            breakStatus: { .init() },
            breakPreview: {
                .init(
                    kind: .easyCooldown(remaining: 300, remainingBreaks: 2),
                    message: "Next break in 05:00 · 2 breaks left",
                    statusLine: "Next break in 05:00 · 2 breaks left",
                    remainingBreaks: 2
                )
            },
            loadGroups: { [] },
            loadActiveSelection: { id in id == session.id ? frozen : nil },
            tightenBlockList: { _, _ in
                // Emergency Pass reconciliation terminates the session on disk before returning .recoverySuspended.
                storedActive = nil
                return .recoverySuspended
            },
            readRemovalGuardOffPending: { _ in (false, nil) },
            loadSleepAllowGroupID: { nil },
            readActiveSession: { storedActive }
        )
        vm.refreshBreakStatus()
        XCTAssertNotNil(vm.active)
        XCTAssertEqual(vm.activeSelection, frozen)
        XCTAssertTrue(vm.hasBreakCooldownAnchorForTesting)

        let outcome = vm.tightenActiveBlockList(expectedSessionID: session.id, additions: added)
        XCTAssertEqual(outcome, .recoverySuspended)
        XCTAssertNil(vm.active, "3B4-01: lifecycle SessionViewModel must sync active to nil on .recoverySuspended")
        XCTAssertNil(vm.activeSelection, "3B4-01: activeSelection must clear when session ends")
        XCTAssertFalse(vm.hasBreakCooldownAnchorForTesting, "3B4-01: local break cooldown anchor must clear")

        let resolution = AddToSessionBlockSheet.resolveCommit(outcome: outcome, activeAfterCommit: vm.active != nil)
        XCTAssertTrue(resolution.shouldDismiss)
        XCTAssertNil(resolution.inlineError)
        XCTAssertEqual(
            resolution.announcement,
            "Protection is paused for Emergency Pass recovery, and this session ended."
        )
    }

    func test3B4_03_UpdateActiveNilClearsActiveSelectionAndLocalBreakCooldownAnchor() throws {
        let session = activeSession(id: "tighten-nil-1", level: .easy)
        let frozen = try selection(apps: ["AppA"])
        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: {
                .init(
                    kind: .easyCooldown(remaining: 420, remainingBreaks: 2),
                    message: "Next break in 07:00 · 2 breaks left",
                    statusLine: "Next break in 07:00 · 2 breaks left",
                    remainingBreaks: 2
                )
            },
            loadGroups: { [] },
            loadActiveSelection: { _ in frozen }
        )
        vm.refreshBreakStatus()
        XCTAssertNotNil(vm.active)
        XCTAssertEqual(vm.activeSelection, frozen)
        XCTAssertGreaterThan(vm.breakCooldownRemaining, 0)
        XCTAssertTrue(vm.hasBreakCooldownAnchorForTesting)

        vm.updateActive(nil)
        XCTAssertNil(vm.active)
        XCTAssertEqual(vm.remaining, 0)
        XCTAssertNil(vm.activeSelection)
        XCTAssertEqual(vm.breakCooldownRemaining, 0)
        XCTAssertNil(vm.breakCooldownRemainingCount)
        XCTAssertFalse(vm.hasBreakCooldownAnchorForTesting)
    }

    func test3B4_04_NonLifecycleStubKeepsTightenSheetOpenWithDangerFallbackAndZeroRawEmber() throws {
        let session = activeSession(id: "tighten-stub-1", level: .hardcore)
        let frozen = try selection(apps: ["AppA"])
        let added = try selection(apps: ["AppB"])
        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [] },
            loadActiveSelection: { _ in frozen },
            tightenBlockList: { _, _ in .recoverySuspended }
        )

        let outcome = vm.tightenActiveBlockList(expectedSessionID: session.id, additions: added)
        XCTAssertEqual(outcome, .recoverySuspended)
        XCTAssertEqual(vm.active?.id, session.id, "3B4-04: non-lifecycle stub must keep vm.active intact")

        let resolution = AddToSessionBlockSheet.resolveCommit(outcome: outcome, activeAfterCommit: vm.active != nil)
        XCTAssertFalse(resolution.shouldDismiss)
        XCTAssertEqual(
            resolution.inlineError,
            "Protection is paused for Emergency Pass recovery. Resume protection in Flint first."
        )
        XCTAssertEqual(
            resolution.announcement,
            "Protection is paused for Emergency Pass recovery. Resume protection in Flint first."
        )

        // Static source guard: zero raw `FlintBrand.ember` foregrounds in AddToSessionBlockSheet.swift.
        let sheetURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Flint/Features/Today/AddToSessionBlockSheet.swift")
        let source = try String(contentsOf: sheetURL, encoding: .utf8)
        let codeLines = source
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        let rawEmberMatches = codeLines.components(separatedBy: "FlintBrand.ember")
            .dropFirst()
            .filter { !$0.hasPrefix("Text") }
        XCTAssertTrue(rawEmberMatches.isEmpty, "AddToSessionBlockSheet must have 0 raw FlintBrand.ember foregrounds")
    }
}
