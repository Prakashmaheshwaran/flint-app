import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore
@testable import Flint

final class AppTargetInventoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let cooldown = "usageCooldown:focus"
    private let delayed = FlintDelayedBlock.commitmentID
    private typealias Coverage = FlintProtectionStatus.CoverageInputs

    private func coverage() -> Coverage {
        .init(protection: .init(now: now, authorized: true, pass: .init(eligibility: .available),
                               timeIntegrity: .consistent))
    }

    private func reading() throws -> FamilyActivitySelection {
        var picked = FamilyActivitySelection()
        picked.applicationTokens = [try fictionalRuleToken("reading")]
        return picked
    }

    func testTimersAndScheduleListEachAppAndSiteOnceAndDoNotGuessCategoryMembers() throws {
        var inputs = coverage()
        let app = try reading()
        let site: WebDomainToken = try fictionalRuleToken("site")
        let other: ApplicationToken = try fictionalRuleToken("book")
        var mixed = FamilyActivitySelection()
        mixed.webDomainTokens = [site]
        mixed.applicationTokens = [other]
        mixed.categoryTokens = [try fictionalRuleToken("private-category")]
        inputs.protection.usageCooldownSelections[cooldown] = try JSONEncoder().encode(app)
        inputs.protection.delayedBlockSelection = try JSONEncoder().encode(mixed)
        inputs.protection.rules = [
            .init(id: delayed, kind: .oneShotSchedule, displayName: "Evening", tier: .hardcore,
                  armed: true, observed: true, nextWindow: .init(start: now.addingTimeInterval(60),
                                                                duration: 900))
        ]
        inputs.schedules = [.init(id: "night", name: "Evening", schedule: .init(startHour: 22, endHour: 10),
                                  selection: app)]
        let index = try XCTUnwrap(AppTargetInventory(inputs))
        XCTAssertEqual(index.targets.count, 3)
        XCTAssertTrue(index.targets.contains(.site(site)))
        XCTAssertTrue(index.targets.contains(.app(other)))
        XCTAssertTrue(index.categoriesPicked)
        XCTAssertEqual(index.targets.map(\.key), index.targets.map(\.key).sorted())
        inputs.schedules = []
        inputs.protection.rules = []
        let after = try XCTUnwrap(AppTargetInventory(inputs))
        XCTAssertEqual(after.targets, app.flintPickedTargets)
        XCTAssertFalse(after.categoriesPicked)
    }

    func testDamagedDataCannotProduceAnEmptyListOrAClaimThatThereAreNoRules() throws {
        var inputs = coverage()
        XCTAssertTrue(try XCTUnwrap(AppTargetInventory(inputs)).targets.isEmpty)
        inputs.protection.recordUnreadable = true
        XCTAssertNil(AppTargetInventory(inputs))
        inputs.protection.recordUnreadable = false
        for data in [Data("damaged".utf8), try JSONEncoder().encode(FamilyActivitySelection())] {
            inputs.protection.usageCooldownSelections[cooldown] = data
            XCTAssertNil(AppTargetInventory(inputs))
        }
        XCTAssertEqual(AppDetailLoader.presentation(for: "app", coverage: nil).headline,
                       .unavailable)
    }

    func testOnlyTheActiveSessionsFrozenBlockListCanAddTargets() throws {
        var inputs = coverage()
        let picked = try reading()
        let session = FlintActiveSession(id: "focus", name: "Reading", startedAt: now,
                                         endsAt: now.addingTimeInterval(900), breakLevel: .easy, monitorName: "focus")
        inputs.protection.activeSession = .init(session, armed: true)
        XCTAssertNil(AppTargetInventory(inputs))
        inputs.sessionSelection = picked
        XCTAssertEqual(AppTargetInventory(inputs)?.targets, picked.flintPickedTargets)
        inputs.sessionAllowListMode = true
        XCTAssertEqual(AppTargetInventory(inputs)?.targets, [])
        inputs.sessionAllowListMode = false
        inputs.protection.now = now.addingTimeInterval(900)
        XCTAssertEqual(AppTargetInventory(inputs)?.targets, [])
    }

    func testKnownOpenCountStaysScopedToThePickedTargetAndPreservesOverCapUsage() throws {
        var inputs = coverage()
        let picked = try reading()
        let key = try XCTUnwrap(picked.flintPickedTargets.first).key
        inputs.openLimits = [.init(id: "open", name: "Reading", opensAllowed: 3, selection: picked)]
        inputs.protection.rules = [
            .init(id: "open", kind: .openLimit, displayName: "Reading", tier: .easy,
                  armed: true, observed: true, currentWindow: .init(start: now, duration: 600),
                  active: true, opensAllowed: 3)
        ]
        XCTAssertEqual(AppDetailLoader.presentation(for: key, coverage: inputs, used: 4).opens, .used(4, of: 3))
        XCTAssertEqual(AppDetailLoader.presentation(for: key, coverage: inputs).opens, .unavailable(cap: 3))
        XCTAssertNil(AppDetailLoader.presentation(for: "other", coverage: inputs, used: 4).opens)
    }

    func testOverlapRefreshesAtEarliestBoundaryAndKeepsTheLaterRule() throws {
        let picked = try reading()
        let key = try XCTUnwrap(picked.flintPickedTargets.first).key
        var source = coverage()
        let first = now.addingTimeInterval(60)
        let last = now.addingTimeInterval(600)
        let data = try JSONEncoder().encode(picked)
        source.protection.usageCooldownSelections[cooldown] = data
        source.protection.delayedBlockSelection = data
        source.protection.rules = [
            .init(id: cooldown, kind: .timeLimit, displayName: "Reading", tier: .hardcore,
                  armed: true, observed: true, currentWindow: .init(start: now, end: last),
                  active: true, thresholdReached: true),
            .init(id: delayed, kind: .oneShotSchedule, displayName: "Evening", tier: .hardcore,
                  armed: true, observed: true, currentWindow: .init(start: now, end: first))
        ]
        let before = AppDetailLoader.presentation(for: key, coverage: source)
        XCTAssertEqual(before.headline, .blocked(name: "Reading", others: 1, until: last))
        XCTAssertEqual(before.rows.map(\.kind), ["Usage cooldown", "Delayed block"])
        XCTAssertEqual(AppDetailLoader.refreshDate(source), first.addingTimeInterval(FlintExpiryRefreshSchedule.expiryLeeway))
        source.protection.now = first
        let after = AppDetailLoader.presentation(for: key, coverage: source)
        XCTAssertEqual(after.headline, .blocked(name: "Reading", others: 0, until: last))
        XCTAssertEqual(after.rows.count, 1)
        XCTAssertEqual(AppDetailLoader.refreshDate(source), last.addingTimeInterval(FlintExpiryRefreshSchedule.expiryLeeway))
        source.protection.recordUnreadable = true
        XCTAssertEqual(AppDetailLoader.presentation(for: key, coverage: source).headline, .unavailable)
    }
}
