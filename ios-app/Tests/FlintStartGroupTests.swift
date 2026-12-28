import FamilyControls
import FlintCore
import ManagedSettings
import SwiftUI
import UIKit
import XCTest
@testable import Flint

/// Pure Start Focus saved-group tests using synthetic fixtures only — no live stores or devices.
@MainActor
final class FlintStartGroupTests: XCTestCase {
    private let empty = FamilyActivitySelection()

    private func selection(prefix: String = "item", apps: Int = 0, categories: Int = 0, sites: Int = 0) throws -> FamilyActivitySelection {
        var value = FamilyActivitySelection()
        value.applicationTokens = try Set((0..<apps).map { try fictionalRuleToken("\(prefix)-app-\($0)") as ApplicationToken })
        value.categoryTokens = try Set((0..<categories).map { try fictionalRuleToken("\(prefix)-category-\($0)") as ActivityCategoryToken })
        value.webDomainTokens = try Set((0..<sites).map { try fictionalRuleToken("\(prefix)-site-\($0)") as WebDomainToken })
        return value
    }

    private func group(
        id: String = "group-1",
        name: String = "Essentials",
        prefix: String = "group",
        apps: Int = 1,
        categories: Int = 0,
        sites: Int = 0
    ) throws -> FlintAppGroup {
        FlintAppGroup(
            id: id,
            name: name,
            selection: try selection(prefix: prefix, apps: apps, categories: categories, sites: sites)
        )
    }

    private func recreated(_ source: FlintAppGroup) throws -> FlintAppGroup {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
        json["revision"] = UUID().uuidString
        return try JSONDecoder().decode(FlintAppGroup.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testAllowListSavedGroupCopyAcceptsAppsOnlyWithoutTouchingBlockListOrStartingSession() throws {
        let blockDraft = try selection(prefix: "block", apps: 2, categories: 1, sites: 1)
        let essentials = try group(id: "allow-1", name: "Essentials", prefix: "allow", apps: 2)
        var persistedCount = 0
        var saveCount = 0
        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [essentials] },
            saveGroup: { _ in saveCount += 1; return .success([essentials]) },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in persistedCount += 1 }
        )
        vm.selection = blockDraft
        vm.allowListMode = true

        // Previewing a group in RuleGroupDraft never mutates drafts, autosaves, or starts a session.
        let draft = RuleGroupDraft(original: vm.allowListAppsSelection, context: .allowList)
        XCTAssertFalse(draft.replacing)
        XCTAssertNil(draft.problem(for: essentials))
        XCTAssertEqual(vm.allowListSelection, empty)
        XCTAssertEqual(vm.selection, blockDraft)
        XCTAssertNil(vm.active)
        XCTAssertEqual(persistedCount, 0)
        XCTAssertEqual(saveCount, 0)

        // Explicit confirmation copies only into the Allow List draft without touching Block List.
        let copied = try draft.copy(essentials, current: vm.allowListAppsSelection, mode: .allowList, editable: true) {
            [essentials]
        }.get()
        XCTAssertNil(vm.applyAllowListGroupSelection(copied))
        XCTAssertEqual(vm.allowListSelection, essentials.selection)
        XCTAssertEqual(vm.startSelection, essentials.selection)
        XCTAssertEqual(vm.selection, blockDraft)
        XCTAssertNil(vm.groupFeedback)
        XCTAssertNil(vm.active)
        XCTAssertEqual(persistedCount, 0)
        XCTAssertEqual(saveCount, 0)
    }

    func testAllowListNeverSilentlyAllowsSitesCategoriesEmptyOrOverCapGroups() throws {
        let initialAllowed = try selection(prefix: "kept", apps: 1)
        let blockDraft = try selection(prefix: "block", apps: 1, sites: 1)
        let withSite = try group(id: "site", name: "With site", prefix: "s", apps: 1, sites: 1)
        let withCategory = try group(id: "cat", name: "With category", prefix: "c", apps: 1, categories: 1)
        let emptyGroup = try group(id: "empty", name: "Empty", prefix: "e", apps: 0)
        let cap = FlintShieldLimits.tokenCap
        let overCap = try group(id: "over", name: "Too many", prefix: "o", apps: cap + 1)

        var persistedCount = 0
        var saveCount = 0
        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [withSite, withCategory, emptyGroup, overCap] },
            saveGroup: { _ in saveCount += 1; return .success([]) },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in persistedCount += 1 }
        )
        vm.selection = blockDraft
        vm.allowListMode = true
        vm.allowListSelection = initialAllowed

        let draft = RuleGroupDraft(original: vm.allowListAppsSelection, context: .allowList)
        XCTAssertTrue(draft.replacing)
        XCTAssertEqual(draft.copy(withSite, current: vm.allowListAppsSelection, mode: .allowList, editable: true) { [withSite] },
                       .failure(.allowAppsOnly))
        XCTAssertEqual(draft.copy(withCategory, current: vm.allowListAppsSelection, mode: .allowList, editable: true) { [withCategory] },
                       .failure(.allowAppsOnly))
        XCTAssertEqual(draft.copy(emptyGroup, current: vm.allowListAppsSelection, mode: .allowList, editable: true) { [emptyGroup] },
                       .failure(.invalid(.emptyAllowList, .allowList)))
        XCTAssertEqual(draft.copy(overCap, current: vm.allowListAppsSelection, mode: .allowList, editable: true) { [overCap] },
                       .failure(.invalid(.tooManyTokens(count: cap + 1, cap: cap), .allowList)))

        // Defense in depth: SessionViewModel refuses incompatible selections too.
        XCTAssertEqual(vm.applyAllowListGroupSelection(withSite.selection), .allowAppsOnly)
        XCTAssertEqual(vm.applyAllowListGroupSelection(withCategory.selection), .allowAppsOnly)
        XCTAssertEqual(vm.applyAllowListGroupSelection(empty), .invalid(.emptyAllowList, .allowList))
        XCTAssertEqual(vm.applyAllowListGroupSelection(overCap.selection), .invalid(.tooManyTokens(count: cap + 1, cap: cap), .allowList))

        XCTAssertEqual(vm.allowListSelection, initialAllowed)
        XCTAssertEqual(vm.selection, blockDraft)
        XCTAssertEqual(persistedCount, 0)
        XCTAssertEqual(saveCount, 0)
        XCTAssertNil(vm.active)

        // Switching back to Block List rejects direct Allow List group writes.
        vm.allowListMode = false
        let validApps = try selection(prefix: "valid", apps: 2)
        XCTAssertEqual(vm.applyAllowListGroupSelection(validApps), .draftChanged)
        XCTAssertEqual(vm.allowListSelection, initialAllowed)
        XCTAssertEqual(vm.selection, blockDraft)
    }

    func testAllowListSaveStoresOnlyIndividuallyKeptAppsWithClearCopyAndNoBlockListEffect() throws {
        let blockDraft = try selection(prefix: "block", apps: 2, categories: 1, sites: 1)
        let mixedAllow = try selection(prefix: "allow", apps: 2, categories: 1, sites: 2)
        var savedGroups: [FlintAppGroup] = []
        var persistedCount = 0

        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { savedGroups },
            saveGroup: { group in
                savedGroups.append(group)
                return .success(savedGroups)
            },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in persistedCount += 1 }
        )
        vm.selection = blockDraft
        vm.allowListMode = true
        vm.allowListSelection = mixedAllow

        XCTAssertTrue(vm.allowListHasIgnoredSelections)
        XCTAssertEqual(vm.startSelectionCount, 2)
        XCTAssertTrue(vm.saveGroupPromptMessage.contains("2 apps"))
        XCTAssertTrue(vm.saveGroupPromptMessage.contains("Category and website picks"))
        XCTAssertTrue(vm.saveGroupPromptMessage.contains("Block List stays unchanged"))

        XCTAssertTrue(vm.saveSelectionAsGroup(name: "  Phone & Messages  "))
        let saved = try XCTUnwrap(savedGroups.first)
        XCTAssertEqual(saved.name, "Phone & Messages")
        XCTAssertEqual(saved.selection.applicationTokens, mixedAllow.applicationTokens)
        XCTAssertTrue(saved.selection.categoryTokens.isEmpty)
        XCTAssertTrue(saved.selection.webDomainTokens.isEmpty)
        XCTAssertEqual(vm.savedGroups, savedGroups)
        XCTAssertFalse(vm.groupsUnavailable)
        XCTAssertNil(vm.groupFeedback)
        XCTAssertEqual(vm.selection, blockDraft)
        XCTAssertEqual(persistedCount, 0)
        XCTAssertNil(vm.active)

        // The saved group is immediately valid for Allow List reuse.
        XCTAssertNil(RuleGroupDraft(original: empty, context: .allowList).problem(for: saved))

        // Without ignored picks, copy stays explicit and apps-only.
        vm.allowListSelection = saved.selection
        XCTAssertFalse(vm.allowListHasIgnoredSelections)
        XCTAssertTrue(vm.saveGroupPromptMessage.contains("2 apps"))
        XCTAssertTrue(vm.saveGroupPromptMessage.contains("Block List stays unchanged"))
    }

    func testAllowListSaveRefusesEmptyNonAppOnlyAndOverCapSelections() throws {
        var saveCount = 0
        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [] },
            saveGroup: { _ in saveCount += 1; return .success([]) },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in XCTFail("Allow List save must never persist Block List") }
        )
        vm.allowListMode = true

        XCTAssertFalse(vm.saveSelectionAsGroup(name: "Empty"))
        XCTAssertEqual(vm.groupFeedback, FlintSelectionIssue.emptyAllowList.message)

        vm.allowListSelection = try selection(prefix: "ignored", apps: 0, categories: 1, sites: 2)
        XCTAssertEqual(vm.startSelectionCount, 0)
        XCTAssertTrue(vm.allowListHasIgnoredSelections)
        XCTAssertFalse(vm.saveSelectionAsGroup(name: "No apps"))
        XCTAssertEqual(vm.groupFeedback, FlintSelectionIssue.emptyAllowList.message)

        let cap = FlintShieldLimits.tokenCap
        vm.allowListSelection = try selection(prefix: "over", apps: cap + 1)
        XCTAssertFalse(vm.saveSelectionAsGroup(name: "Too many"))
        XCTAssertEqual(vm.groupFeedback, FlintSelectionIssue.tooManyTokens(count: cap + 1, cap: cap).message(for: .allowList))
        XCTAssertEqual(saveCount, 0)
    }

    func testBlockListApplyRejectsStaleDeletedEditedRecreatedDuplicateAndEmptyIDGroups() throws {
        let pickerDraft = try selection(prefix: "draft", apps: 3)
        let original = try group(id: "g-1", name: "Social", prefix: "soc", apps: 2, sites: 1)
        var renamed = original
        renamed.name = "Social (edited)"
        var changedTokens = original
        changedTokens.selection = try selection(prefix: "soc-new", apps: 1)
        let recreatedGroup = try recreated(original)
        var stored: [FlintAppGroup]? = [original]
        var persistedCount = 0
        var saveCount = 0

        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { stored },
            saveGroup: { _ in saveCount += 1; return .success([]) },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in persistedCount += 1 }
        )
        vm.selection = pickerDraft
        vm.refreshGroups()
        XCTAssertEqual(vm.savedGroups, [original])

        for latest in [[], [renamed], [changedTokens], [recreatedGroup], [original, original]] {
            stored = latest
            let result = vm.applyGroup(original)
            XCTAssertEqual(result, .failure(.changed))
            XCTAssertEqual(vm.selection, pickerDraft)
            XCTAssertEqual(vm.savedGroups, latest)
            XCTAssertFalse(vm.groupsUnavailable)
            XCTAssertEqual(vm.groupFeedback, RuleGroupDraft.Problem.changed.message)
            XCTAssertEqual(persistedCount, 0)
            XCTAssertEqual(saveCount, 0)
            XCTAssertNil(vm.active)
        }

        let blankID = try group(id: "", name: "Blank", prefix: "blank", apps: 1)
        stored = [blankID]
        XCTAssertEqual(vm.applyGroup(blankID), .failure(.changed))
        XCTAssertEqual(vm.selection, pickerDraft)
        XCTAssertEqual(persistedCount, 0)
    }

    func testBlockListUnavailableStateClearsStaleChipsBlocksApplyAndRecoversOnRetry() throws {
        let pickerDraft = try selection(prefix: "draft", apps: 1)
        let social = try group(id: "g-1", name: "Social", prefix: "soc", apps: 2, categories: 1)
        var stored: [FlintAppGroup]? = [social]
        var persisted: [FamilyActivitySelection] = []
        var saveCount = 0

        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { stored },
            saveGroup: { _ in saveCount += 1; return .success([]) },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { persisted.append($0) }
        )
        vm.selection = pickerDraft
        vm.refreshGroups()
        XCTAssertEqual(vm.savedGroups, [social])
        XCTAssertFalse(vm.groupsUnavailable)

        // Storage fails after initial load: tapping a previously visible chip must fail closed.
        stored = nil
        XCTAssertEqual(vm.applyGroup(social), .failure(.unavailable))
        XCTAssertTrue(vm.groupsUnavailable)
        XCTAssertTrue(vm.savedGroups.isEmpty)
        XCTAssertEqual(vm.selection, pickerDraft)
        XCTAssertEqual(vm.groupFeedback, RuleGroupDraft.Problem.unavailable.message)
        XCTAssertTrue(persisted.isEmpty)

        // Retrying while still unavailable preserves unavailable state.
        vm.refreshGroups()
        XCTAssertTrue(vm.groupsUnavailable)
        XCTAssertTrue(vm.savedGroups.isEmpty)

        // Storage recovers: Retry restores groups and clears unavailable feedback.
        stored = [social]
        vm.refreshGroups()
        XCTAssertFalse(vm.groupsUnavailable)
        XCTAssertEqual(vm.savedGroups, [social])
        XCTAssertNil(vm.groupFeedback)

        // Applying the current group now replaces the Block List draft without starting or saving.
        XCTAssertEqual(vm.applyGroup(social), .success(social.selection))
        XCTAssertEqual(vm.selection, social.selection)
        XCTAssertEqual(persisted, [social.selection])
        XCTAssertEqual(saveCount, 0)
        XCTAssertNil(vm.active)

        // A later storage failure on refresh clears stale chips immediately.
        stored = nil
        vm.refreshGroups()
        XCTAssertTrue(vm.groupsUnavailable)
        XCTAssertTrue(vm.savedGroups.isEmpty)
    }

    func testBlockListApplyRejectsEmptyOverCapAndAllowListMode() throws {
        let pickerDraft = try selection(prefix: "draft", apps: 1)
        let emptyGroup = try group(id: "empty", name: "Empty", prefix: "e", apps: 0)
        let cap = FlintShieldLimits.tokenCap
        let overCap = try group(id: "over", name: "Over", prefix: "o", apps: cap + 1)
        var stored: [FlintAppGroup]? = [emptyGroup, overCap]
        var loadCount = 0
        var persistedCount = 0

        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { loadCount += 1; return stored },
            saveGroup: { _ in .success([]) },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in persistedCount += 1 }
        )
        vm.selection = pickerDraft

        XCTAssertEqual(vm.applyGroup(emptyGroup), .failure(.invalid(.emptySelection, .blockList)))
        XCTAssertEqual(vm.selection, pickerDraft)
        XCTAssertEqual(vm.applyGroup(overCap), .failure(.invalid(.tooManyTokens(count: cap + 1, cap: cap), .blockList)))
        XCTAssertEqual(vm.selection, pickerDraft)

        // In Allow List mode, Block List apply fails before touching storage or either draft.
        let loadsBefore = loadCount
        vm.allowListMode = true
        let validGroup = try group(id: "valid", name: "Valid", prefix: "v", apps: 1)
        stored = [validGroup]
        XCTAssertEqual(vm.applyGroup(validGroup), .failure(.draftChanged))
        XCTAssertEqual(loadCount, loadsBefore)
        XCTAssertEqual(vm.selection, pickerDraft)
        XCTAssertEqual(vm.allowListSelection, empty)
        XCTAssertEqual(persistedCount, 0)
    }

    func testBlockListDeletePreservesDeletionGuardProtectedGroupAndUnavailableFailure() throws {
        let pickerDraft = try selection(prefix: "draft", apps: 1)
        let social = try group(id: "g-1", name: "Social", prefix: "soc", apps: 2)
        var stored: [FlintAppGroup]? = [social]
        var nextDeleteResult: Result<[FlintAppGroup], FlintAppGroupMutationError> = .success([])

        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { stored },
            saveGroup: { _ in .success([]) },
            deleteGroup: { _ in nextDeleteResult },
            persistBlockSelection: { _ in }
        )
        vm.selection = pickerDraft
        vm.refreshGroups()

        // Active strict protection blocks deletion and opens the guard sheet.
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let blocker = FlintDeletionBlocker(id: "sched-1", name: "Work", phase: "Active now", endsAt: end)
        nextDeleteResult = .failure(.deletionBlocked(blockers: [blocker], nextOpportunity: end, hasOpenEnded: false))
        vm.deleteGroup(social)
        XCTAssertEqual(vm.savedGroups, [social])
        XCTAssertEqual(vm.blockedGroupDeletion?.itemName, "Social")
        XCTAssertEqual(vm.blockedGroupDeletion?.itemType, "group")
        if case let .blocked(items, opportunity, openEnded)? = vm.blockedGroupDeletion?.status {
            XCTAssertEqual(items.map(\.id), ["sched-1"])
            XCTAssertEqual(opportunity, end)
            XCTAssertFalse(openEnded)
        } else {
            XCTFail("Expected blocked deletion guard presentation")
        }

        // Group referenced by Sleep or Focus Filter reports protected reason.
        nextDeleteResult = .failure(.protectedGroup("Choose another group in Sleep first."))
        vm.deleteGroup(social)
        XCTAssertEqual(vm.groupFeedback, "Can’t delete Social: Choose another group in Sleep first.")
        XCTAssertEqual(vm.savedGroups, [social])

        // Unavailable deletion keeps deletion guard sheet AND clears stale chips when storage is unreadable.
        stored = nil
        nextDeleteResult = .failure(.unavailable)
        vm.deleteGroup(social)
        XCTAssertEqual(vm.blockedGroupDeletion?.status, .unavailable)
        XCTAssertTrue(vm.groupsUnavailable)
        XCTAssertTrue(vm.savedGroups.isEmpty)

        // Successful delete updates list while leaving user's picker draft intact.
        stored = [social]
        vm.refreshGroups()
        nextDeleteResult = .success([])
        vm.deleteGroup(social)
        XCTAssertTrue(vm.savedGroups.isEmpty)
        XCTAssertFalse(vm.groupsUnavailable)
        XCTAssertNil(vm.blockedGroupDeletion)
        XCTAssertNil(vm.groupFeedback)
        XCTAssertEqual(vm.selection, pickerDraft)
    }

    func testAllowListSaveFailureExposesUnavailableStateWithoutMutatingDrafts() throws {
        let blockDraft = try selection(prefix: "block", apps: 1)
        let keptApps = try selection(prefix: "kept", apps: 2)
        var stored: [FlintAppGroup]? = nil
        var saveOutcome: Result<[FlintAppGroup], FlintAppGroupMutationError> = .failure(.unavailable)

        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { stored },
            saveGroup: { _ in saveOutcome },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in XCTFail("Allow List save must not persist Block List") }
        )
        vm.selection = blockDraft
        vm.allowListMode = true
        vm.allowListSelection = keptApps

        XCTAssertFalse(vm.saveSelectionAsGroup(name: "Essentials"))
        XCTAssertTrue(vm.groupsUnavailable)
        XCTAssertTrue(vm.savedGroups.isEmpty)
        XCTAssertEqual(vm.groupFeedback, "Couldn’t save kept apps as a group right now. Try again.")
        XCTAssertEqual(vm.allowListSelection, keptApps)
        XCTAssertEqual(vm.selection, blockDraft)

        let refreshed = try group(id: "other", name: "Other", prefix: "other", apps: 1)
        stored = [refreshed]
        saveOutcome = .failure(.staleState)
        XCTAssertFalse(vm.saveSelectionAsGroup(name: "Essentials"))
        XCTAssertFalse(vm.groupsUnavailable)
        XCTAssertEqual(vm.savedGroups, [refreshed])
        XCTAssertEqual(vm.groupFeedback, "Saved groups changed. Try saving again.")
    }

    func testStartGroupControlsStayBoundedAcrossWidthsAndAccessibilitySizes() {
        let allowTrigger = SavedRuleGroup(selection: .constant(empty), context: .allowList)
        let unavailableCard = RuleReadFailureCard(list: .groups, retry: {})
        let chip = Button("Everyday essentials") {}
            .buttonStyle(GroupChipButtonStyle(selected: true))
        for width: CGFloat in [305, 343, 370] {
            for size: DynamicTypeSize in [.large, .xxxLarge, .accessibility5] {
                for frame in [
                    measure(allowTrigger, width: width, size: size),
                    measure(unavailableCard, width: width, size: size),
                    measure(chip, width: width, size: size),
                ] {
                    XCTAssertGreaterThanOrEqual(frame.height, 44)
                    XCTAssertLessThanOrEqual(frame.width, width + 0.5)
                }
            }
        }
    }

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }
}
