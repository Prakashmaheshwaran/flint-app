import FamilyControls
import FlintCore
import ManagedSettings
import XCTest
@testable import Flint

final class FlintRuleGroupTests: XCTestCase {
    private let empty = FamilyActivitySelection()

    private func group(apps: Int = 1, categories: Int = 0, sites: Int = 0) throws -> FlintAppGroup {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = try Set((0..<apps).map { try fictionalRuleToken("app-\($0)") as ApplicationToken })
        selection.categoryTokens = try Set((0..<categories).map { try fictionalRuleToken("category-\($0)") as ActivityCategoryToken })
        selection.webDomainTokens = try Set((0..<sites).map { try fictionalRuleToken("site-\($0)") as WebDomainToken })
        return .init(id: "group", name: "Reading", selection: selection)
    }

    func testBlockListCopiesAllThreeKindsWithoutALiveLink() throws {
        var source = try group(apps: 2, categories: 1, sites: 3)
        let draft = RuleGroupDraft(original: empty, context: .blockList)
        XCTAssertFalse(draft.replacing)
        let copy = try draft.copy(source, current: empty, mode: .blockList, editable: true) { [source] }.get()
        XCTAssertEqual(copy, source.selection)
        source.selection = empty
        XCTAssertEqual(copy.applicationTokens.count, 2)
        XCTAssertEqual(copy.categoryTokens.count, 1)
        XCTAssertEqual(copy.webDomainTokens.count, 3)
        XCTAssertEqual(draft.original, empty)
    }

    func testReplacementIsExplicitEvenWhenExistingSelectionOnlyContainsACategoryOrWebsite() throws {
        let saved = try group()
        for previous in try [group(apps: 0, categories: 1), group(apps: 0, sites: 1), group(apps: 3)] {
            let draft = RuleGroupDraft(original: previous.selection, context: .blockList)
            XCTAssertTrue(draft.replacing)
            let copy = try draft.copy(saved, current: previous.selection, mode: .blockList, editable: true) { [saved] }.get()
            XCTAssertEqual(copy, saved.selection)
            XCTAssertNotEqual(copy, previous.selection)
            XCTAssertEqual(draft.original, previous.selection)
        }
    }

    func testNoSilentFilteringWhenChoosingAnAllowListOrOpenLimit() throws {
        let apps = try group()
        let mixed = try group(sites: 1)
        let category = try group(categories: 1)
        let allow = RuleGroupDraft(original: empty, context: .allowList)
        XCTAssertNil(allow.problem(for: apps))
        XCTAssertEqual(allow.problem(for: mixed), .allowAppsOnly)
        XCTAssertEqual(allow.problem(for: category), .allowAppsOnly)
        let opens = RuleGroupDraft(original: empty, context: .openLimit)
        XCTAssertNil(opens.problem(for: mixed))
        XCTAssertEqual(opens.problem(for: category), .singleTargetsOnly)
        XCTAssertEqual(opens.copy(category, current: empty, mode: .openLimit, editable: true) { [category] },
                       .failure(.singleTargetsOnly))
        XCTAssertEqual(allow.copy(mixed, current: empty, mode: .allowList, editable: true) { [mixed] },
                       .failure(.allowAppsOnly))
    }

    func testEmptyAndOverCapacityGroupsCannotBeCopied() throws {
        let cap = FlintShieldLimits.tokenCap
        let draft = RuleGroupDraft(original: empty, context: .blockList)
        XCTAssertEqual(draft.problem(for: try group(apps: 0)), .invalid(.emptySelection, .blockList))
        XCTAssertNil(draft.problem(for: try group(apps: cap, categories: 1, sites: cap)))
        let over = RuleGroupDraft.Problem.invalid(.tooManyTokens(count: cap + 1, cap: cap), .blockList)
        XCTAssertEqual(draft.problem(for: try group(apps: cap + 1)), over)
        XCTAssertEqual(draft.problem(for: try group(sites: cap + 1)), over)
    }

    func testUnreadableMissingAmbiguousChangedAndRecreatedGroupAreAllRejected() throws {
        let a = try group()
        var changed = a
        changed.name = "Edited"
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        json["revision"] = UUID().uuidString
        let recreated = try JSONDecoder().decode(FlintAppGroup.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNotEqual(a, recreated)
        let draft = RuleGroupDraft(original: empty, context: .blockList)
        XCTAssertEqual(draft.copy(a, current: empty, mode: .blockList, editable: true) { nil }, .failure(.unavailable))
        for list in [[], [a, a], [changed], [recreated], [try group(apps: 2)]] {
            XCTAssertEqual(draft.copy(a, current: empty, mode: .blockList, editable: true) { list }, .failure(.changed))
        }
    }

    func testNewLockSelectionOrModeTakesPrecedenceBeforeAStorageRead() throws {
        let a = try group()
        let draft = RuleGroupDraft(original: empty, context: .blockList)
        func unexpected() -> [FlintAppGroup]? {
            XCTFail("A changed destination should stop the copy before a read")
            return [a]
        }
        XCTAssertEqual(draft.copy(a, current: empty, mode: .blockList, editable: false, reloading: unexpected),
                       .failure(.notEditable))
        XCTAssertEqual(draft.copy(a, current: a.selection, mode: .blockList, editable: true, reloading: unexpected),
                       .failure(.draftChanged))
        XCTAssertEqual(draft.copy(a, current: empty, mode: .allowList, editable: true, reloading: unexpected),
                       .failure(.draftChanged))
    }
}
