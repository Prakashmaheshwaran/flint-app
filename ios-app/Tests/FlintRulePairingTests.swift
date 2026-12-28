import FamilyControls
import ManagedSettings
import XCTest
@testable import FlintCore
@testable import Flint

/// Pure synthetic unit tests for `RulePairing` — no live storage, permissions, simulator, or device claims.
final class FlintRulePairingTests: XCTestCase {
    private let empty = FamilyActivitySelection()
    // Monday, 28 Dec 2026 at 10:00:00 UTC (weekday = 2).
    private let mondayTenUTC = Date(timeIntervalSince1970: 1_798_452_000)

    private func makeSelection(
        apps: [String] = [],
        categories: [String] = [],
        sites: [String] = [],
        includeEntireCategory: Bool = false
    ) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection(includeEntireCategory: includeEntireCategory)
        selection.applicationTokens = try Set(apps.map { try fictionalRuleToken("app-\($0)") as ApplicationToken })
        selection.categoryTokens = try Set(categories.map { try fictionalRuleToken("cat-\($0)") as ActivityCategoryToken })
        selection.webDomainTokens = try Set(sites.map { try fictionalRuleToken("site-\($0)") as WebDomainToken })
        return selection
    }

    private func makeSchedule(
        id: String = "sched-1",
        name: String = "Workday",
        days: Set<Int> = [2],
        startHour: Int = 9,
        endHour: Int = 17,
        selection: FamilyActivitySelection,
        allowListMode: Bool = false,
        enabled: Bool = true,
        protection: FlintRuleProtection? = FlintRuleProtection(revision: 1, timeZoneID: "UTC"),
        oneShot: FlintRuleWindow? = nil
    ) -> FlintScheduleRule {
        FlintScheduleRule(
            id: id,
            name: name,
            schedule: FlintSchedule(daysOfWeek: days, startHour: startHour, endHour: endHour),
            breakLevel: .harder,
            selection: selection,
            allowListMode: allowListMode,
            enabled: enabled,
            protection: protection,
            oneShot: oneShot
        )
    }

    private func makeLimit(
        id: String = "limit-1",
        name: String = "Social",
        thresholdMinutes: Int = 30,
        selection: FamilyActivitySelection,
        enabled: Bool = true,
        protection: FlintRuleProtection? = FlintRuleProtection(revision: 1, timeZoneID: "UTC")
    ) -> FlintLimitRule {
        FlintLimitRule(
            id: id,
            name: name,
            thresholdMinutes: thresholdMinutes,
            selection: selection,
            breakLevel: .easy,
            enabled: enabled,
            protection: protection
        )
    }

    private func makeQueuedChange(
        action: FlintQueuedRuleChange.Action = .edit,
        baseRevision: Int = 1
    ) -> FlintQueuedRuleChange {
        let window = FlintRuleWindow(
            start: mondayTenUTC.addingTimeInterval(-1_800),
            end: mondayTenUTC.addingTimeInterval(3_600)
        )
        return FlintQueuedRuleChange(
            action: action,
            baseRevision: baseRevision,
            window: window,
            snapshot: nil,
            fingerprint: "queued-fixture"
        )
    }

    func testDirectTokenOverlapMatchesAppsCategoriesAndWebDomainsWithoutInferringCategoryMembers() throws {
        let appOnly = try makeSelection(apps: ["ig"])
        let catOnly = try makeSelection(categories: ["social"], includeEntireCategory: true)
        let siteOnly = try makeSelection(sites: ["reddit"])
        let otherApp = try makeSelection(apps: ["news"])

        // Direct app match in both directions.
        let schedApp = makeSchedule(id: "s-app", name: "Workday", selection: appOnly)
        let limApp = makeLimit(id: "l-app", name: "Social cap", selection: appOnly)
        let fromSchedApp = RulePairing(
            source: .schedule(schedApp),
            schedules: [schedApp],
            limits: [limApp],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromSchedApp.matches, ["Social cap"])
        XCTAssertFalse(fromSchedApp.hasCategories)
        XCTAssertFalse(fromSchedApp.canCreate)
        XCTAssertNil(fromSchedApp.copyIfSafe())

        let fromLimApp = RulePairing(
            source: .dailyLimit(limApp),
            schedules: [schedApp],
            limits: [limApp],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromLimApp.matches, ["Workday"])
        XCTAssertFalse(fromLimApp.hasCategories)
        XCTAssertFalse(fromLimApp.canCreate)
        XCTAssertNil(fromLimApp.copyIfSafe())

        // Direct category match.
        let schedCat = makeSchedule(id: "s-cat", name: "Focus category", selection: catOnly)
        let limCat = makeLimit(id: "l-cat", name: "Category cap", selection: catOnly)
        let catMatch = RulePairing(
            source: .schedule(schedCat),
            schedules: [schedCat],
            limits: [limCat],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(catMatch.matches, ["Category cap"])
        XCTAssertTrue(catMatch.hasCategories)
        XCTAssertFalse(catMatch.canCreate)
        XCTAssertNil(catMatch.copyIfSafe())

        // Direct website match.
        let schedSite = makeSchedule(id: "s-site", name: "Web focus", selection: siteOnly)
        let limSite = makeLimit(id: "l-site", name: "Web cap", selection: siteOnly)
        let siteMatch = RulePairing(
            source: .dailyLimit(limSite),
            schedules: [schedSite],
            limits: [limSite],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(siteMatch.matches, ["Web focus"])
        XCTAssertFalse(siteMatch.hasCategories)
        XCTAssertFalse(siteMatch.canCreate)
        XCTAssertNil(siteMatch.copyIfSafe())

        // Category vs individual app: NEVER infer category membership, but always expose `hasCategories`.
        let catVsAppFromSched = RulePairing(
            source: .schedule(schedCat),
            schedules: [schedCat],
            limits: [limApp],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(catVsAppFromSched.matches, [])
        XCTAssertTrue(catVsAppFromSched.hasCategories)
        XCTAssertTrue(catVsAppFromSched.canCreate)
        let copiedCategory = try XCTUnwrap(catVsAppFromSched.copyIfSafe())
        XCTAssertEqual(copiedCategory, catOnly)
        XCTAssertTrue(copiedCategory.includeEntireCategory)

        let catVsAppFromLimit = RulePairing(
            source: .dailyLimit(limApp),
            schedules: [schedCat],
            limits: [limApp],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(catVsAppFromLimit.matches, [])
        XCTAssertTrue(catVsAppFromLimit.hasCategories)
        XCTAssertTrue(catVsAppFromLimit.canCreate)
        XCTAssertEqual(catVsAppFromLimit.copyIfSafe(), appOnly)

        // Disjoint apps with no categories allow a clean independent value copy.
        var mutableSched = makeSchedule(id: "s-clean", name: "Morning", selection: otherApp)
        let cleanPairing = RulePairing(
            source: .schedule(mutableSched),
            schedules: [mutableSched],
            limits: [limApp],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(cleanPairing.matches, [])
        XCTAssertFalse(cleanPairing.hasCategories)
        XCTAssertTrue(cleanPairing.canCreate)
        var detachedCopy = try XCTUnwrap(cleanPairing.copyIfSafe())
        XCTAssertEqual(detachedCopy, otherApp)
        mutableSched.selection = empty
        detachedCopy.applicationTokens = []
        XCTAssertEqual(cleanPairing.copyIfSafe(), otherApp)
    }

    func testEnabledDirectMatchSuppressesDuplicateCreationAndPrioritizesWithoutExposingIDs() throws {
        let threeTargets = try makeSelection(apps: ["a", "b"], sites: ["s"])
        let twoTargets = try makeSelection(apps: ["a", "b"])
        let oneTarget = try makeSelection(apps: ["a"])

        // Priority for schedules: active now first, then higher direct overlap, then original order.
        let inactiveStrong = makeSchedule(
            id: "sched-secret-1",
            name: "Evening",
            days: [2],
            startHour: 19,
            endHour: 22,
            selection: twoTargets
        )
        let activeWeak = makeSchedule(
            id: "sched-secret-2",
            name: "  Workday  ",
            days: [2],
            startHour: 9,
            endHour: 17,
            selection: oneTarget
        )
        let activeStrong = makeSchedule(
            id: "sched-secret-3",
            name: "   ",
            days: [2],
            startHour: 8,
            endHour: 12,
            selection: twoTargets
        )
        let inactiveDupA = makeSchedule(
            id: "sched-secret-4",
            name: "Weekend",
            days: [1],
            startHour: 9,
            endHour: 17,
            selection: oneTarget
        )
        let inactiveDupB = makeSchedule(
            id: "sched-secret-5",
            name: "Weekend",
            days: [7],
            startHour: 9,
            endHour: 17,
            selection: oneTarget
        )
        let limit = makeLimit(id: "limit-root", name: "Feeds", selection: threeTargets)

        let fromLimit = RulePairing(
            source: .dailyLimit(limit),
            schedules: [inactiveStrong, activeWeak, activeStrong, inactiveDupA, inactiveDupB],
            limits: [limit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromLimit.matches, ["Schedule", "Workday", "Evening", "Weekend", "Weekend"])
        XCTAssertFalse(fromLimit.canCreate)
        XCTAssertNil(fromLimit.copyIfSafe())
        for rendered in fromLimit.matches ?? [] {
            XCTAssertFalse(rendered.contains("sched-secret"))
            XCTAssertFalse(rendered.contains("flint."))
        }

        // Priority for daily limits: higher overlap first, then stricter threshold, then original order.
        let weakLoose = makeLimit(id: "lim-id-1", name: "Loose", thresholdMinutes: 60, selection: oneTarget)
        let strongLoose = makeLimit(id: "lim-id-2", name: "Social", thresholdMinutes: 45, selection: twoTargets)
        let strongTight = makeLimit(id: "lim-id-3", name: "", thresholdMinutes: 15, selection: twoTargets)
        let weakTie = makeLimit(id: "lim-id-4", name: "Social", thresholdMinutes: 60, selection: oneTarget)
        let sched = makeSchedule(id: "sched-root", name: "Focus", selection: threeTargets)

        let fromSchedule = RulePairing(
            source: .schedule(sched),
            schedules: [sched],
            limits: [weakLoose, strongLoose, strongTight, weakTie],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromSchedule.matches, ["Daily limit", "Social", "Loose", "Social"])
        XCTAssertFalse(fromSchedule.canCreate)
        XCTAssertNil(fromSchedule.copyIfSafe())
        for rendered in fromSchedule.matches ?? [] {
            XCTAssertFalse(rendered.contains("lim-id-"))
            XCTAssertFalse(rendered.contains("flintL."))
        }
    }

    func testAllowListSchedulesNeverTransferOrMatchAsBlockLists() throws {
        let keptWithStrayCategory = try makeSelection(apps: ["phone"], categories: ["social"])
        let blockPhone = try makeSelection(apps: ["phone"])

        let allowSchedule = makeSchedule(
            id: "allow-1",
            name: "Deep focus",
            selection: keptWithStrayCategory,
            allowListMode: true
        )
        let phoneLimit = makeLimit(id: "lim-phone", name: "Phone cap", selection: blockPhone)

        // Allow-list schedule as source: never transfer exceptions into a block list and never match as block-list.
        let fromAllow = RulePairing(
            source: .schedule(allowSchedule),
            schedules: [allowSchedule],
            limits: [phoneLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromAllow.matches, [])
        XCTAssertFalse(fromAllow.hasCategories)
        XCTAssertFalse(fromAllow.canCreate)
        XCTAssertNil(fromAllow.copyIfSafe())

        // Allow-list schedule as destination: excluded from matches and ignored for category opacity.
        let fromLimit = RulePairing(
            source: .dailyLimit(phoneLimit),
            schedules: [allowSchedule],
            limits: [phoneLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromLimit.matches, [])
        XCTAssertFalse(fromLimit.hasCategories)
        XCTAssertTrue(fromLimit.canCreate)
        XCTAssertEqual(fromLimit.copyIfSafe(), blockPhone)

        // Allow-list schedule with unavailable or stale storage still fails closed with nil matches.
        let unavailableAllow = RulePairing(
            source: .schedule(allowSchedule),
            schedules: [allowSchedule],
            limits: nil,
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertNil(unavailableAllow.matches)
        XCTAssertFalse(unavailableAllow.canCreate)
        XCTAssertNil(unavailableAllow.copyIfSafe())
    }

    func testExpiredAndInvalidOneShotsAreExcludedAsMatchesAndBlockedFromTransfer() throws {
        let social = try makeSelection(apps: ["ig"])
        let other = try makeSelection(apps: ["yt"])
        let socialCategory = try makeSelection(apps: ["ig"], categories: ["social"])

        let expiredWindow = FlintRuleWindow(
            start: mondayTenUTC.addingTimeInterval(-7_200),
            end: mondayTenUTC.addingTimeInterval(-3_600)
        )
        let boundaryExpiredWindow = FlintRuleWindow(
            start: mondayTenUTC.addingTimeInterval(-3_600),
            end: mondayTenUTC
        )
        let activeWindow = FlintRuleWindow(
            start: mondayTenUTC.addingTimeInterval(-1_800),
            end: mondayTenUTC.addingTimeInterval(1_800)
        )
        let upcomingWindow = FlintRuleWindow(
            start: mondayTenUTC.addingTimeInterval(3_600),
            end: mondayTenUTC.addingTimeInterval(7_200)
        )
        let malformedWindow = FlintRuleWindow(
            start: mondayTenUTC.addingTimeInterval(3_600),
            end: mondayTenUTC.addingTimeInterval(3_600)
        )

        let expired = makeSchedule(id: "os-exp", name: "Old sprint", selection: socialCategory, oneShot: expiredWindow)
        let boundary = makeSchedule(id: "os-end", name: "Just ended", selection: social, oneShot: boundaryExpiredWindow)
        let malformed = makeSchedule(id: "os-bad", name: "Broken", selection: social, oneShot: malformedWindow)
        let active = makeSchedule(id: "os-act", name: "Live sprint", selection: social, oneShot: activeWindow)
        let upcoming = makeSchedule(id: "os-fut", name: "Later sprint", selection: other, oneShot: upcomingWindow)
        let limit = makeLimit(id: "lim-1", name: "Social", selection: social)

        // Expired, boundary-finished, and malformed one-shots are excluded as matches and category sources.
        let fromLimitOnlyExpired = RulePairing(
            source: .dailyLimit(limit),
            schedules: [expired, boundary, malformed],
            limits: [limit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromLimitOnlyExpired.matches, [])
        XCTAssertFalse(fromLimitOnlyExpired.hasCategories)
        XCTAssertTrue(fromLimitOnlyExpired.canCreate)
        XCTAssertEqual(fromLimitOnlyExpired.copyIfSafe(), social)

        // Active one-shot DOES match and suppress duplicate creation.
        let fromLimitWithActive = RulePairing(
            source: .dailyLimit(limit),
            schedules: [expired, active],
            limits: [limit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromLimitWithActive.matches, ["Live sprint"])
        XCTAssertFalse(fromLimitWithActive.canCreate)
        XCTAssertNil(fromLimitWithActive.copyIfSafe())

        // Expired, boundary-finished, and malformed one-shots cannot transfer as sources.
        for dead in [expired, boundary, malformed] {
            let pairing = RulePairing(
                source: .schedule(dead),
                schedules: [dead],
                limits: [],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertEqual(pairing.matches, [])
            XCTAssertFalse(pairing.canCreate)
            XCTAssertNil(pairing.copyIfSafe())
        }

        // Active and upcoming one-shots with no matching limit CAN transfer cleanly.
        for live in [active, upcoming] {
            let pairing = RulePairing(
                source: .schedule(live),
                schedules: [live],
                limits: [],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertEqual(pairing.matches, [])
            XCTAssertTrue(pairing.canCreate)
            XCTAssertEqual(pairing.copyIfSafe(), live.selection)
        }
    }

    func testDisabledAndPendingSourcesNeverTransferWhilePendingDestinationsStillMatch() throws {
        let social = try makeSelection(apps: ["ig"])
        let other = try makeSelection(apps: ["yt"])
        let catOnly = try makeSelection(categories: ["games"])

        // Disabled sources never transfer, even when there are no matching companion rules.
        let disabledSched = makeSchedule(id: "s-off", name: "Off schedule", selection: social, enabled: false)
        let fromDisabledSched = RulePairing(
            source: .schedule(disabledSched),
            schedules: [disabledSched],
            limits: [],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromDisabledSched.matches, [])
        XCTAssertFalse(fromDisabledSched.canCreate)
        XCTAssertNil(fromDisabledSched.copyIfSafe())

        let disabledLimit = makeLimit(id: "l-off", name: "Off limit", selection: social, enabled: false)
        let fromDisabledLimit = RulePairing(
            source: .dailyLimit(disabledLimit),
            schedules: [],
            limits: [disabledLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(fromDisabledLimit.matches, [])
        XCTAssertFalse(fromDisabledLimit.canCreate)
        XCTAssertNil(fromDisabledLimit.copyIfSafe())

        // Disabled destinations are ignored for matches and categories.
        let disabledCatLimit = makeLimit(id: "l-cat-off", name: "Disabled cat", selection: catOnly, enabled: false)
        let enabledSched = makeSchedule(id: "s-on", name: "Workday", selection: social)
        let ignoresDisabledDest = RulePairing(
            source: .schedule(enabledSched),
            schedules: [enabledSched],
            limits: [disabledLimit, disabledCatLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(ignoresDisabledDest.matches, [])
        XCTAssertFalse(ignoresDisabledDest.hasCategories)
        XCTAssertTrue(ignoresDisabledDest.canCreate)

        // Pending sources (queued edit, turnOff, or delete) never transfer.
        for action in [FlintQueuedRuleChange.Action.edit, .turnOff, .delete] {
            var pendingSched = makeSchedule(id: "s-pend", name: "Pending sched", selection: other)
            pendingSched.protection?.queuedChange = makeQueuedChange(action: action)
            let fromPendingSched = RulePairing(
                source: .schedule(pendingSched),
                schedules: [pendingSched],
                limits: [],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertEqual(fromPendingSched.matches, [])
            XCTAssertFalse(fromPendingSched.canCreate)
            XCTAssertNil(fromPendingSched.copyIfSafe())

            var pendingLimit = makeLimit(id: "l-pend", name: "Pending limit", selection: other)
            pendingLimit.protection?.queuedChange = makeQueuedChange(action: action)
            let fromPendingLimit = RulePairing(
                source: .dailyLimit(pendingLimit),
                schedules: [],
                limits: [pendingLimit],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertEqual(fromPendingLimit.matches, [])
            XCTAssertFalse(fromPendingLimit.canCreate)
            XCTAssertNil(fromPendingLimit.copyIfSafe())
        }

        // Enabled pending destination rules still count as matches and suppress duplicate creation.
        var pendingDestLimit = makeLimit(id: "l-dest-pend", name: "Queued limit", selection: social)
        pendingDestLimit.protection?.queuedChange = makeQueuedChange(action: .turnOff)
        let schedSeesPendingLimit = RulePairing(
            source: .schedule(enabledSched),
            schedules: [enabledSched],
            limits: [pendingDestLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(schedSeesPendingLimit.matches, ["Queued limit (change pending)"])
        XCTAssertFalse(schedSeesPendingLimit.canCreate)
        XCTAssertNil(schedSeesPendingLimit.copyIfSafe())

        var pendingDestSched = makeSchedule(id: "s-dest-pend", name: "Queued schedule", selection: social)
        pendingDestSched.protection?.queuedChange = makeQueuedChange(action: .delete)
        let enabledLimit = makeLimit(id: "l-on", name: "Daily cap", selection: social)
        let limitSeesPendingSched = RulePairing(
            source: .dailyLimit(enabledLimit),
            schedules: [pendingDestSched],
            limits: [enabledLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(limitSeesPendingSched.matches, ["Queued schedule (change pending)"])
        XCTAssertFalse(limitSeesPendingSched.canCreate)
        XCTAssertNil(limitSeesPendingSched.copyIfSafe())
    }

    func testInvalidSelectionsAndInvalidRuleParametersNeverTransfer() throws {
        let cap = FlintShieldLimits.tokenCap
        let atCap = try makeSelection(
            apps: (0..<cap).map { "a-\($0)" },
            categories: ["social"],
            sites: (0..<cap).map { "w-\($0)" }
        )
        let overCapApps = try makeSelection(apps: (0...cap).map { "a-\($0)" })
        let overCapSites = try makeSelection(sites: (0...cap).map { "w-\($0)" })
        let validApp = try makeSelection(apps: ["ig"])

        // Exact token cap is allowed.
        let atCapSched = makeSchedule(id: "s-cap", name: "At cap", selection: atCap)
        let atCapPairing = RulePairing(
            source: .schedule(atCapSched),
            schedules: [atCapSched],
            limits: [],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertTrue(atCapPairing.canCreate)
        let atCapCopy = try XCTUnwrap(atCapPairing.copyIfSafe())
        XCTAssertEqual(atCapCopy.applicationTokens.count, cap)
        XCTAssertEqual(atCapCopy.categoryTokens.count, 1)
        XCTAssertEqual(atCapCopy.webDomainTokens.count, cap)

        // Empty and over-cap selections never transfer.
        for badSelection in [empty, overCapApps, overCapSites] {
            let badSched = makeSchedule(id: "s-bad", name: "Bad", selection: badSelection)
            let schedPairing = RulePairing(
                source: .schedule(badSched),
                schedules: [badSched],
                limits: [],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertFalse(schedPairing.canCreate)
            XCTAssertNil(schedPairing.copyIfSafe())

            let badLimit = makeLimit(id: "l-bad", name: "Bad", selection: badSelection)
            let limitPairing = RulePairing(
                source: .dailyLimit(badLimit),
                schedules: [],
                limits: [badLimit],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertFalse(limitPairing.canCreate)
            XCTAssertNil(limitPairing.copyIfSafe())
        }

        // Invalid recurring schedule windows never transfer.
        let invalidWindows = [
            FlintSchedule(daysOfWeek: [2], startHour: 9, endHour: 9),
            FlintSchedule(daysOfWeek: [2], startHour: 25, endHour: 17),
            FlintSchedule(daysOfWeek: [9], startHour: 9, endHour: 17),
        ]
        for window in invalidWindows {
            let badWindowSched = FlintScheduleRule(
                id: "s-win",
                name: "Bad window",
                schedule: window,
                selection: validApp,
                protection: FlintRuleProtection(revision: 1, timeZoneID: "UTC")
            )
            let pairing = RulePairing(
                source: .schedule(badWindowSched),
                schedules: [badWindowSched],
                limits: [],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertFalse(pairing.canCreate)
            XCTAssertNil(pairing.copyIfSafe())
        }

        // Negative or overflowing limit budgets never transfer; 0 min/day remains valid.
        for badBudget in [-1, Int.max] {
            let badBudgetLimit = makeLimit(id: "l-budget", name: "Bad budget", thresholdMinutes: badBudget, selection: validApp)
            let pairing = RulePairing(
                source: .dailyLimit(badBudgetLimit),
                schedules: [],
                limits: [badBudgetLimit],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertFalse(pairing.canCreate)
            XCTAssertNil(pairing.copyIfSafe())
        }

        let zeroLimit = makeLimit(id: "l-zero", name: "All day", thresholdMinutes: 0, selection: validApp)
        let zeroPairing = RulePairing(
            source: .dailyLimit(zeroLimit),
            schedules: [],
            limits: [zeroLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertTrue(zeroPairing.canCreate)
        XCTAssertEqual(zeroPairing.copyIfSafe(), validApp)
    }

    func testUnreadableStaleReplacedDuplicateAndCorruptStorageFailsClosed() throws {
        let social = try makeSelection(apps: ["ig"])
        let other = try makeSelection(apps: ["yt"])
        let sched = makeSchedule(id: "s-1", name: "Workday", selection: social)
        let limit = makeLimit(id: "l-1", name: "Social", selection: other)

        // Unreadable storage (either list nil) fails closed with nil matches.
        for (sList, lList) in [([sched] as [FlintScheduleRule]?, nil as [FlintLimitRule]?),
                               (nil, [limit]),
                               (nil, nil)] {
            let fromSched = RulePairing(source: .schedule(sched), schedules: sList, limits: lList, now: mondayTenUTC, authorized: true)
            XCTAssertNil(fromSched.matches)
            XCTAssertFalse(fromSched.hasCategories)
            XCTAssertFalse(fromSched.canCreate)
            XCTAssertNil(fromSched.copyIfSafe())

            let fromLim = RulePairing(source: .dailyLimit(limit), schedules: sList, limits: lList, now: mondayTenUTC, authorized: true)
            XCTAssertNil(fromLim.matches)
            XCTAssertFalse(fromLim.hasCategories)
            XCTAssertFalse(fromLim.canCreate)
            XCTAssertNil(fromLim.copyIfSafe())
        }

        // Deleted, stale revision, replaced incarnation, edited selection, or duplicate source IDs fail closed.
        var bumpedRevision = sched
        bumpedRevision.protection?.revision = 2
        bumpedRevision.protection?.activityRevision = 2
        var replacedIncarnation = sched
        replacedIncarnation.protection = FlintRuleProtection(revision: 1, timeZoneID: "UTC")
        XCTAssertNotEqual(sched.protection?.incarnation, replacedIncarnation.protection?.incarnation)
        var editedSelection = sched
        editedSelection.selection = other

        for staleSchedules in [[], [bumpedRevision], [replacedIncarnation], [editedSelection], [sched, sched]] {
            let pairing = RulePairing(
                source: .schedule(sched),
                schedules: staleSchedules,
                limits: [limit],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertNil(pairing.matches)
            XCTAssertFalse(pairing.canCreate)
            XCTAssertNil(pairing.copyIfSafe())
        }

        // Duplicate destination IDs fail closed.
        let dupLimit = makeLimit(id: "l-1", name: "Other", selection: other)
        let dupDestPairing = RulePairing(
            source: .schedule(sched),
            schedules: [sched],
            limits: [limit, dupLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertNil(dupDestPairing.matches)
        XCTAssertFalse(dupDestPairing.canCreate)
        XCTAssertNil(dupDestPairing.copyIfSafe())

        // Empty or whitespace-only IDs fail closed.
        let blankIDSched = makeSchedule(id: "   ", name: "Blank ID", selection: social)
        let blankIDPairing = RulePairing(
            source: .schedule(blankIDSched),
            schedules: [blankIDSched],
            limits: [],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertNil(blankIDPairing.matches)
        XCTAssertFalse(blankIDPairing.canCreate)
        XCTAssertNil(blankIDPairing.copyIfSafe())

        // Corrupt protection metadata fails closed (on source or enabled destination).
        var mismatchedQueue = FlintRuleProtection(revision: 2, timeZoneID: "UTC")
        mismatchedQueue.queuedChange = makeQueuedChange(action: .edit, baseRevision: 1)
        let badProtections = [
            FlintRuleProtection(revision: 0, timeZoneID: "UTC"),
            FlintRuleProtection(revision: 1, timeZoneID: "Invalid/Zone"),
            FlintRuleProtection(revision: 1, timeZoneID: "UTC", incarnation: "not-a-uuid"),
            mismatchedQueue,
        ]

        // Stale, replaced, edited, or duplicate daily-limit source also fails closed.
        var bumpedLimit = limit
        bumpedLimit.protection?.revision = 2
        bumpedLimit.protection?.activityRevision = 2
        var replacedLimit = limit
        replacedLimit.protection = FlintRuleProtection(revision: 1, timeZoneID: "UTC")
        var editedLimit = limit
        editedLimit.thresholdMinutes = 15
        for staleLimits in [[], [bumpedLimit], [replacedLimit], [editedLimit], [limit, limit]] {
            let pairing = RulePairing(
                source: .dailyLimit(limit),
                schedules: [sched],
                limits: staleLimits,
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertNil(pairing.matches)
            XCTAssertFalse(pairing.canCreate)
            XCTAssertNil(pairing.copyIfSafe())
        }
        for bad in badProtections {
            let corruptSource = makeSchedule(id: "s-corrupt", name: "Corrupt", selection: social, protection: bad)
            let fromCorrupt = RulePairing(
                source: .schedule(corruptSource),
                schedules: [corruptSource],
                limits: [],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertNil(fromCorrupt.matches)
            XCTAssertFalse(fromCorrupt.canCreate)
            XCTAssertNil(fromCorrupt.copyIfSafe())

            let corruptDest = makeLimit(id: "l-corrupt", name: "Corrupt limit", selection: other, protection: bad)
            let againstCorruptDest = RulePairing(
                source: .schedule(sched),
                schedules: [sched],
                limits: [corruptDest],
                now: mondayTenUTC,
                authorized: true
            )
            XCTAssertNil(againstCorruptDest.matches)
            XCTAssertFalse(againstCorruptDest.canCreate)
            XCTAssertNil(againstCorruptDest.copyIfSafe())
        }

        // Legacy rule without protection metadata works when current and fails closed if upgraded in storage.
        let legacyLimit = makeLimit(id: "l-legacy", name: "Legacy", selection: social, protection: nil)
        let legacyCurrent = RulePairing(
            source: .dailyLimit(legacyLimit),
            schedules: [],
            limits: [legacyLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertEqual(legacyCurrent.matches, [])
        XCTAssertTrue(legacyCurrent.canCreate)
        XCTAssertEqual(legacyCurrent.copyIfSafe(), social)

        let upgradedLimit = makeLimit(id: "l-legacy", name: "Legacy", selection: social)
        let legacyStale = RulePairing(
            source: .dailyLimit(legacyLimit),
            schedules: [],
            limits: [upgradedLimit],
            now: mondayTenUTC,
            authorized: true
        )
        XCTAssertNil(legacyStale.matches)
        XCTAssertFalse(legacyStale.canCreate)
        XCTAssertNil(legacyStale.copyIfSafe())
    }

    func testMissingAuthorizationBlocksTransferWithoutFalselyReportingStorageUnavailable() throws {
        let social = try makeSelection(apps: ["ig"])
        let sched = makeSchedule(id: "s-1", name: "Workday", selection: social)
        let limit = makeLimit(id: "l-1", name: "Social", selection: social)

        // No match + unauthorized: readable storage (`matches == []`), transfer blocked.
        let noMatchUnauthorized = RulePairing(
            source: .schedule(sched),
            schedules: [sched],
            limits: [],
            now: mondayTenUTC,
            authorized: false
        )
        XCTAssertEqual(noMatchUnauthorized.matches, [])
        XCTAssertFalse(noMatchUnauthorized.canCreate)
        XCTAssertNil(noMatchUnauthorized.copyIfSafe())

        // Direct match + unauthorized: still surfaces saved match, transfer blocked.
        let matchedUnauthorized = RulePairing(
            source: .dailyLimit(limit),
            schedules: [sched],
            limits: [limit],
            now: mondayTenUTC,
            authorized: false
        )
        XCTAssertEqual(matchedUnauthorized.matches, ["Workday"])
        XCTAssertFalse(matchedUnauthorized.canCreate)
        XCTAssertNil(matchedUnauthorized.copyIfSafe())

        // Unreadable storage + unauthorized: still nil matches.
        let unreadableUnauthorized = RulePairing(
            source: .dailyLimit(limit),
            schedules: nil,
            limits: [limit],
            now: mondayTenUTC,
            authorized: false
        )
        XCTAssertNil(unreadableUnauthorized.matches)
        XCTAssertFalse(unreadableUnauthorized.canCreate)
        XCTAssertNil(unreadableUnauthorized.copyIfSafe())
    }
}
