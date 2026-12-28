import XCTest
import FamilyControls
import ManagedSettings
import FlintCore

final class FlintProtectionStatusCoverageTests: XCTestCase {
    typealias Builder = FlintProtectionStatusBuilder
    private let now = Date(timeIntervalSince1970: 1_793_188_800)

    private func token<T: Decodable>(_ value: String, as type: T.Type) throws -> T {
        let json = try JSONSerialization.data(withJSONObject: ["data": Data(value.utf8).base64EncodedString()])
        return try JSONDecoder().decode(type, from: json)
    }

    private func inputs(ids: [(String, FlintProtectionStatusSnapshot.Kind)]) -> Builder.Inputs {
        .init(now: now, rules: ids.map {
            .init(id: $0.0, kind: $0.1, displayName: "Rule", tier: .easy, armed: true, observed: true,
                  currentWindow: DateInterval(start: now.addingTimeInterval(-60), end: now.addingTimeInterval(600)),
                  active: true, thresholdReached: true, opensAllowed: 3)
        }, authorized: true, pass: .init(eligibility: .available), timeIntegrity: .consistent)
    }

    func testInactiveRuleCannotOverwriteAnActiveSelectionWithTheSameLegacyID() throws {
        let app = try token("fictional-study", as: ApplicationToken.self)
        var blocked = FamilyActivitySelection()
        blocked.applicationTokens = [app]
        var unrelated = FamilyActivitySelection()
        unrelated.applicationTokens = [try token("fictional-news", as: ApplicationToken.self)]
        let schedule = FlintScheduleRule(id: "shared", name: "Study",
                                        schedule: .init(startHour: 0, endHour: 23), selection: blocked)
        let limit = FlintLimitRule(id: "shared", name: "Budget", thresholdMinutes: 10, selection: unrelated)
        var protection = inputs(ids: [("shared", .recurringSchedule), ("shared", .timeLimit)])
        protection.rules[1].enabled = false
        let coverage = FlintProtectionStatus.CoverageInputs(protection: protection,
                                                            schedules: [schedule], timeLimits: [limit])
        let cause = try XCTUnwrap(Builder.make(protection).causes.first)
        XCTAssertEqual(coverage.selectionHint(for: cause), .chosen(items: 1, includesCategories: false))
        XCTAssertEqual(FlintProtectionStatus.coverageScopes(for: coverage)["shared"],
                       .only([FlintOpenLimit.key(for: app)]))
        protection.rules[1].enabled = true
        let ambiguous = FlintProtectionStatus.CoverageInputs(protection: protection,
                                                             schedules: [schedule], timeLimits: [limit])
        XCTAssertEqual(FlintProtectionStatus.coverageScopes(for: ambiguous)["shared"], .unknown)
    }

    func testDisabledBudgetCannotSilenceAnotherDomainsOpenLimitOrCastDoubt() throws {
        var protection = inputs(ids: [("shared", .openLimit), ("shared", .timeLimit)])
        protection.rules[1].enabled = false
        protection.rules[1].opensAllowed = nil
        protection.rules[1].thresholdReached = nil
        let result = FlintProtectionStatus.contributors(
            for: "sample", inputs: protection, coverageByCauseID: ["shared": .only(["sample"])])
        XCTAssertEqual(result.openCap, 3)
        XCTAssertFalse(result.coverageUncertain)
    }

    func testCountsPreserveCategoryAndAllowListSemanticsWithoutPublishingTargets() throws {
        var allowed = FamilyActivitySelection()
        allowed.applicationTokens = [try token("fictional-essential", as: ApplicationToken.self)]
        var opaque = allowed
        opaque.categoryTokens = [try token("fictional-category", as: ActivityCategoryToken.self)]
        let rule = FlintScheduleRule(id: "allow", name: "Essentials",
                                    schedule: .init(startHour: 0, endHour: 23), selection: allowed, allowListMode: true)
        let limit = FlintLimitRule(id: "budget", name: "Study", thresholdMinutes: 12, selection: opaque)
        let protection = inputs(ids: [("allow", .recurringSchedule), ("budget", .timeLimit)])
        let coverage = FlintProtectionStatus.CoverageInputs(protection: protection, schedules: [rule], timeLimits: [limit])
        let snapshot = Builder.make(protection)
        let first = try XCTUnwrap(snapshot.causes.first { $0.id == "allow" })
        let second = try XCTUnwrap(snapshot.causes.first { $0.id == "budget" })
        XCTAssertEqual(coverage.selectionHint(for: first), .allowList(exceptions: 1))
        XCTAssertEqual(coverage.selectionHint(for: second), .chosen(items: 2, includesCategories: true))
        let missing = FlintProtectionStatus.CoverageInputs(protection: protection)
        XCTAssertEqual(missing.selectionHint(for: first), .unknown)
        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for field in ["selection", "targetKey", "ordinaryBreakEnd", "exceptions", "includesCategories"] {
            XCTAssertFalse(encoded.contains(field))
        }
    }

    func testAdapterUsesExactExistingApplicationAndDomainKeyEncoding() throws {
        let app = try token("fictional-app", as: ApplicationToken.self)
        let domain = try token("fictional-site", as: WebDomainToken.self)
        XCTAssertEqual(FlintProtectionStatus.targetKey(for: app), FlintOpenLimit.key(for: app))
        XCTAssertEqual(FlintProtectionStatus.targetKey(for: domain), FlintOpenLimit.key(for: domain))
        var selection = FamilyActivitySelection()
        selection.applicationTokens = [app]
        selection.webDomainTokens = [domain]
        let schedule = FlintScheduleRule(id: "schedule", name: "Study",
            schedule: .init(startHour: 0, endHour: 23), selection: selection)
        let limit = FlintLimitRule(id: "time", name: "Budget", thresholdMinutes: 10, selection: selection)
        let open = FlintOpenLimitRule(id: "open", name: "Opens", opensAllowed: 3, selection: selection)
        let protection = inputs(ids: [("schedule", .recurringSchedule), ("time", .timeLimit), ("open", .openLimit)])
        let scopes = FlintProtectionStatus.coverageScopes(for: .init(protection: protection,
            schedules: [schedule], timeLimits: [limit], openLimits: [open]))
        let expected = FlintProtectionStatus.TargetScope.only([FlintOpenLimit.key(for: app), FlintOpenLimit.key(for: domain)])
        XCTAssertEqual(scopes, ["schedule": expected, "time": expected, "open": expected])
        let result = FlintProtectionStatus.contributors(for: FlintOpenLimit.key(for: app), inputs: protection,
                                                       coverageByCauseID: scopes)
        XCTAssertEqual(result.causes.count, 3)
        XCTAssertFalse(result.coverageUncertain)
    }

    func testAllowListUsesAllExceptAndOpaqueCategoryMembershipStaysUnknown() throws {
        let app = try token("fictional-allowed-app", as: ApplicationToken.self)
        let category = try token("fictional-category", as: ActivityCategoryToken.self)
        var selection = FamilyActivitySelection(); selection.applicationTokens = [app]
        let allow = FlintScheduleRule(id: "allow", name: "Allow", schedule: .init(startHour: 0, endHour: 23),
                                      selection: selection, allowListMode: true)
        selection.categoryTokens = [category]
        let opaque = FlintScheduleRule(id: "category", name: "Category", schedule: allow.schedule,
                                       selection: selection)
        let protection = inputs(ids: [("allow", .recurringSchedule), ("category", .recurringSchedule)])
        let scopes = FlintProtectionStatus.coverageScopes(for: .init(protection: protection, schedules: [allow, opaque]))
        XCTAssertEqual(scopes["allow"], .allExcept([FlintOpenLimit.key(for: app)]))
        XCTAssertEqual(scopes["category"], .unknown)
        let result = FlintProtectionStatus.contributors(for: FlintOpenLimit.key(for: app), inputs: protection,
                                                       coverageByCauseID: scopes)
        XCTAssertTrue(result.causes.isEmpty)
        XCTAssertTrue(result.coverageUncertain)
    }

    func testFrozenSessionSelectionOnlyAndInactiveRulesOmitted() throws {
        let app = try token("fictional-frozen-app", as: ApplicationToken.self)
        var selection = FamilyActivitySelection(); selection.applicationTokens = [app]
        var protection = inputs(ids: [])
        protection.activeSession = .init(.init(id: "session", name: "Study", startedAt: now,
            endsAt: now.addingTimeInterval(600), breakLevel: .harder, monitorName: "monitor"), armed: true)
        XCTAssertEqual(FlintProtectionStatus.coverageScopes(for: .init(protection: protection)), ["session": .unknown])
        let inactive = FlintScheduleRule(id: "inactive", name: "Inactive", schedule: .init(startHour: 0, endHour: 23),
                                         selection: selection)
        let scopes = FlintProtectionStatus.coverageScopes(for: .init(protection: protection,
            sessionSelection: selection, schedules: [inactive]))
        XCTAssertEqual(scopes, ["session": .only([FlintOpenLimit.key(for: app)])])
        protection.available = false
        XCTAssertTrue(FlintProtectionStatus.coverageScopes(for: .init(protection: protection,
            sessionSelection: selection)).isEmpty)
    }

    /// The active session's recorded mode decides its scope: an Allow List session covers
    /// everything except its kept apps, so they are never reported as blocked by it.
    func testTheActiveSessionModeDecidesItsCoverageScope() throws {
        let app = try token("fictional-allow-list-app", as: ApplicationToken.self)
        var selection = FamilyActivitySelection(); selection.applicationTokens = [app]
        var protection = inputs(ids: [])
        protection.activeSession = .init(.init(id: "session", name: "Study", startedAt: now,
            endsAt: now.addingTimeInterval(600), breakLevel: .harder, monitorName: "monitor",
            allowListMode: true), armed: true)
        XCTAssertEqual(FlintProtectionStatus.coverageScopes(for: .init(
            protection: protection, sessionSelection: selection, sessionAllowListMode: true)),
            ["session": .allExcept([FlintOpenLimit.key(for: app)])])
        XCTAssertEqual(FlintProtectionStatus.coverageScopes(for: .init(
            protection: protection, sessionSelection: selection, sessionAllowListMode: false)),
            ["session": .only([FlintOpenLimit.key(for: app)])],
            "the same selection read as a block list covers the seeded app")
    }
}
