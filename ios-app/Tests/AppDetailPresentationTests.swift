import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore
@testable import Flint

/// App/Site detail wording follows only what the contributors query returned (ADR-012 §3/§5/§8).
final class AppDetailPresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private typealias Cause = FlintProtectionStatusSnapshot.Cause

    private func cause(_ id: String, _ tier: BreakLevel, end: TimeInterval?, enforcing: Bool = true,
                       kind: FlintProtectionStatusSnapshot.Kind = .recurringSchedule) -> Cause {
        Cause(id: id, kind: kind, displayName: id, tier: tier,
              end: end.map { now.addingTimeInterval($0) }, enforcing: enforcing)
    }

    private func make(_ state: FlintProtectionStatusSnapshot.State = .protected, _ causes: [Cause] = [],
                      count: Int? = nil, cap: Int? = nil, uncertain: Bool = false) -> AppDetailPresentation {
        AppDetailPresentation(.init(state: state, causes: causes, openCount: count, openCap: cap,
                                    coverageUncertain: uncertain))
    }

    func testUnavailableNeverListsCausesOrCounts() {
        let p = make(.unavailable, [cause("a", .hardcore, end: 60)], count: 1, cap: 3)
        XCTAssertEqual(p.headline, .unavailable)
        XCTAssertTrue(p.rows.isEmpty)
        XCTAssertNil(p.opens)
    }

    func testStrongestEnforcingCauseHeadlinesWithLatestEnforcingEnd() {
        let p = make(.protected, [cause("easy", .easy, end: 900), cause("hard", .hardcore, end: 600),
                                  cause("idle", .hardcore, end: 9_000, enforcing: false)])
        XCTAssertEqual(p.headline, .blocked(name: "hard", others: 1, until: now.addingTimeInterval(900)))
        XCTAssertEqual(p.rows.map(\.id), ["hard", "easy", "idle"])
    }

    func testOngoingEnforcingCauseMeansUntilStopped() {
        let p = make(.protected, [cause("manual", .easy, end: nil, kind: .session), cause("s", .harder, end: 600)])
        XCTAssertEqual(p.headline, .blocked(name: "s", others: 1, until: nil))
    }

    func testEqualTierTieBreaksByLatestEndThenID() {
        let ordered = AppDetailPresentation.ordered([cause("b", .harder, end: 600), cause("a", .harder, end: 600),
                                                     cause("c", .harder, end: 1_200)])
        XCTAssertEqual(ordered.map(\.id), ["c", "a", "b"])
    }

    func testCoveredButNotBlockingAndUncertainAndNotCovered() {
        XCTAssertEqual(make(.protected, [cause("limit", .easy, end: nil, enforcing: false, kind: .timeLimit)]).headline,
                       .coveredByLimitUnconfirmed)
        XCTAssertEqual(make(.protected, [cause("sched", .easy, end: 600, enforcing: false)]).headline,
                       .coveredNotBlocking)
        XCTAssertEqual(make(.protected, [], uncertain: true).headline, .uncertain)
        XCTAssertEqual(make(.notProtected).headline, .notCovered)
        XCTAssertEqual(make(.suspended, [cause("a", .hardcore, end: 60)]).headline, .paused)
    }

    func testSingleEnforcingCauseHasNoOthers() {
        XCTAssertEqual(make(.protected, [cause("only", .harder, end: 600)]).headline,
                       .blocked(name: "only", others: 0, until: now.addingTimeInterval(600)))
    }

    func testLimitsNeverClaimNotBlocking() {
        let p = make(.protected, [cause("t", .easy, end: 3_600, enforcing: false, kind: .timeLimit),
                                  cause("o", .easy, end: 3_600, enforcing: false, kind: .openLimit)])
        XCTAssertFalse(p.rows.contains { $0.detail.contains("not blocking") })
    }

    func testOpensLineOnlyWithACapAndNeverInventsAZeroCount() {
        XCTAssertNil(make(.protected).opens)
        XCTAssertEqual(make(.protected, count: 2, cap: 3).opens, .used(2, of: 3))
        XCTAssertEqual(make(.protected, count: nil, cap: 3).opens, .unavailable(cap: 3))
    }

    func testTimerSourcesAreNotDailyAllowancesOrOneTimeSchedules() throws {
        let cooldown = cause("usageCooldown:reading", .hardcore, end: 1_500, kind: .timeLimit)
        let waiting = cause("usageCooldown:news", .hardcore, end: 86_000, enforcing: false, kind: .timeLimit)
        let delayed = cause(FlintDelayedBlock.commitmentID, .hardcore, end: 900, kind: .oneShotSchedule)
        let p = make(.protected, [cooldown, waiting, delayed])
        XCTAssertEqual(p.rows.map(\.kind), ["Usage cooldown", "Delayed block", "Usage cooldown"])
        XCTAssertEqual(p.rows.first?.tier, "Pro")
        XCTAssertFalse(try XCTUnwrap(p.rows.last).detail.contains("today"))
        XCTAssertEqual(p.headline, .blocked(name: cooldown.displayName, others: 1, until: cooldown.end))
        XCTAssertEqual(make(.protected, [cause("other", .easy, end: 42, kind: .timeLimit)]).rows.first?.kind, "Time limit")
    }

    func testUncertainEvidenceCannotSayTheTargetIsClearOrPromiseAnUnlock() throws {
        let weak = cause("Reading", .easy, end: 120, enforcing: false)
        for p in [make(.degraded, [weak]), make(.protected, [weak], uncertain: true)] {
            XCTAssertEqual(p.headline, .uncertain)
            XCTAssertFalse(try XCTUnwrap(p.rows.first).detail.lowercased().contains("not blocking"))
        }
        XCTAssertEqual(make(.degraded).headline, .uncertain)
    }

    func testOriginalPresetDoesNotInheritDailyLimitResetOrCopy() throws {
        let metering = cause("instagram:cycle", .hardcore, end: 3_600, enforcing: false, kind: .timeLimit)
        let detail = make(.notProtected, [metering])
        let row = try XCTUnwrap(detail.rows.first)
        XCTAssertEqual(row.kind, "Instagram preset")
        XCTAssertEqual(row.tier, "Hardcore")
        XCTAssertFalse(row.detail.contains("today"))
        XCTAssertFalse(row.detail.contains("until"))
    }

    func testRecoveryNeverShowsAContradictoryBlockingRow() throws {
        let p = make(.suspended, [cause("Sleep", .hardcore, end: 900)])
        XCTAssertEqual(p.headline, .paused)
        XCTAssertFalse(try XCTUnwrap(p.rows.first).detail.lowercased().contains("blocking now"))
    }

    func testDegradedActivityDoesNotPromiseAnUnlockOrShowAnActiveBreak() throws {
        let schedule = cause("Study", .easy, end: 600)
        var input = AppDetailPresentation.Input(state: .protected, causes: [schedule], coverageUncertain: false,
                                                ordinaryBreakEnd: now.addingTimeInterval(30))
        XCTAssertEqual(AppDetailPresentation(input).ordinaryBreakEnd, input.ordinaryBreakEnd)
        input.state = .degraded
        let detail = AppDetailPresentation(input)
        XCTAssertNil(detail.ordinaryBreakEnd)
        XCTAssertTrue(detail.showsDegradedNote)
        XCTAssertEqual(detail.headline, .blocked(name: "Study", others: 0, until: schedule.end))
        let row = try XCTUnwrap(detail.rows.first)
        XCTAssertEqual(row.detail, "Active in Flint until \(AppDetailPresentation.endText(try XCTUnwrap(schedule.end)))")
    }

    func testDegradedNonEnforcingCauseStaysUncertainWithoutPromisingNotBlockingOrUntil() throws {
        let unconfirmed = cause("Study", .easy, end: 600, enforcing: false)
        let detail = AppDetailPresentation(.init(
            state: .degraded,
            causes: [unconfirmed],
            coverageUncertain: false,
            ordinaryBreakEnd: now.addingTimeInterval(30)
        ))
        XCTAssertEqual(detail.headline, .uncertain)
        XCTAssertNil(detail.ordinaryBreakEnd)
        XCTAssertTrue(detail.showsDegradedNote)
        let row = try XCTUnwrap(detail.rows.first)
        XCTAssertEqual(row.detail, "Flint can’t confirm this block right now")
        XCTAssertFalse(row.detail.lowercased().contains("not blocking"))
        XCTAssertFalse(row.detail.lowercased().contains("until"))
    }

    func testDegradedAndUncertaintyNotes() {
        XCTAssertTrue(make(.degraded).showsDegradedNote)
        XCTAssertTrue(make(.protected, [cause("a", .easy, end: 60)], uncertain: true).showsUncertaintyNote)
        XCTAssertFalse(make(.protected, [], uncertain: true).showsUncertaintyNote)
    }

    func testMixedDegradedFixturesPreserveHealthySiblingAndKeepUnconfirmedPresetUncertain() throws {
        let daytime = ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")!
        let triggerTime = daytime.addingTimeInterval(300)
        let workEnd = ISO8601DateFormatter().date(from: "2026-10-28T23:00:00Z")!
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let siblingApp: ApplicationToken = try fictionalRuleToken("app-detail-healthy-sibling")
        let instagramApp: ApplicationToken = try fictionalRuleToken("app-detail-instagram-wake")
        let instagramBytes = try JSONEncoder().encode(instagramApp)
        let siblingKey = FlintProtectionStatus.targetKey(for: siblingApp)
        let instagramKey = FlintProtectionStatus.targetKey(for: instagramApp)

        func makeFixtureStore(at date: Date) throws -> (UserDefaults, FlintGroupStore, String) {
            let suite = "AppDetailPresentationTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
            XCTAssertTrue(store.saveLimits([]))
            XCTAssertTrue(FlintOpenLimitRule.saveAll([], to: defaults))
            var selection = FamilyActivitySelection()
            selection.applicationTokens = [siblingApp]
            let rule = FlintScheduleRule(
                id: "schedule",
                name: "Work",
                schedule: .init(startHour: 0, endHour: 23),
                selection: selection,
                protection: .init(timeZoneID: "UTC")
            )
            XCTAssertTrue(store.saveRules([rule]))
            var health = store.loadArmingHealth()
            health.domains["schedules"] = .init(
                enabled: 1,
                attempted: 1,
                armed: 1,
                failures: [],
                updatedAt: date,
                observedActivities: [rule.monitorName]
            )
            store.saveArmingHealth(health)
            addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
            return (defaults, store, rule.monitorName)
        }

        func makeLedger(at date: Date, instagram: InstagramCycle) -> FlintLedgerState {
            var state = FlintLedgerState(initializedAt: date)
            state.version = 2
            state.sessionAuthority = nil
            state.sessionAuthorityVersion = nil
            state.pass.usage = .neverUsed
            state.instagram = instagram
            return state
        }

        func makeEnv(at date: Date, monotonic: TimeInterval, store: FlintGroupStore,
                     activities: Set<String>, state: FlintLedgerState) -> FlintProtectionStatus.ObservationEnvironment {
            .init(
                authorized: { true },
                registeredActivities: { activities },
                clock: .init(
                    now: { date },
                    monotonic: { monotonic },
                    bootSessionID: { "fixture-boot" },
                    calendar: { utcCalendar }
                ),
                loadActiveSession: { store.loadActiveSession() },
                hasActiveSessionRecord: { store.loadActiveSession() != nil },
                loadArmingHealth: { store.loadArmingHealth() },
                loadLedgerState: { state }
            )
        }

        // 1. Mixed degraded fixture (malformed preset token -> `state_unavailable` + healthy enforcing Work sibling).
        do {
            let (defaults, store, monitorName) = try makeFixtureStore(at: daytime)
            var malformedCycle = InstagramCycle(
                token: Data([0x01]),
                now: .init(wall: daytime, monotonic: 1_000, bootID: "fixture-boot"),
                calendar: utcCalendar
            )
            malformedCycle.installing = false
            malformedCycle.pending = false
            malformedCycle.needsRepair = false
            malformedCycle.wakeUnavailable = false
            let activities = InstagramRegistration(malformedCycle, calendar: utcCalendar, now: daytime)
                .required.union([monitorName])
            let env = makeEnv(at: daytime, monotonic: 1_000, store: store, activities: activities,
                              state: makeLedger(at: daytime, instagram: malformedCycle))

            var coverage = FlintProtectionStatus.currentCoverage(now: daytime, defaults: defaults, environment: env) { _ in nil }
            coverage.ordinaryBreakEnd = daytime.addingTimeInterval(300)
            let detail = AppDetailLoader.presentation(for: siblingKey, coverage: coverage)
            XCTAssertEqual(detail.headline, .blocked(name: "Work", others: 0, until: workEnd))
            XCTAssertTrue(detail.showsDegradedNote)
            XCTAssertTrue(detail.showsUncertaintyNote)
            XCTAssertNil(detail.ordinaryBreakEnd)
            let row = try XCTUnwrap(detail.rows.first)
            XCTAssertEqual(row.detail, "Active in Flint until \(AppDetailPresentation.endText(workEnd))")
        }

        // 2. Mixed degraded fixture (`wakeUnavailable` preset cooldown + healthy enforcing Work sibling).
        do {
            let (defaults, store, monitorName) = try makeFixtureStore(at: triggerTime)
            var wakeCycle = InstagramCycle(
                token: instagramBytes,
                now: .init(wall: daytime, monotonic: 1_000, bootID: "fixture-boot"),
                calendar: utcCalendar
            )
            wakeCycle.installing = false
            wakeCycle.pending = false
            wakeCycle.needsRepair = false
            wakeCycle.wakeUnavailable = false
            let spentMeter = wakeCycle.meter
            let spentEvent = wakeCycle.event
            wakeCycle.advance(.init(wall: triggerTime, monotonic: 1_300, bootID: "fixture-boot"),
                              calendar: utcCalendar, activity: spentMeter, threshold: spentEvent)
            XCTAssertTrue(wakeCycle.cooling)
            wakeCycle.wakeUnavailable = true
            wakeCycle.needsRepair = false
            wakeCycle.pending = false
            let activities = InstagramRegistration(wakeCycle, calendar: utcCalendar, now: triggerTime)
                .required.union([monitorName])
            let env = makeEnv(at: triggerTime, monotonic: 1_300, store: store, activities: activities,
                              state: makeLedger(at: triggerTime, instagram: wakeCycle))

            var coverage = FlintProtectionStatus.currentCoverage(now: triggerTime, defaults: defaults, environment: env) { _ in nil }
            coverage.ordinaryBreakEnd = triggerTime.addingTimeInterval(300)

            let siblingDetail = AppDetailLoader.presentation(for: siblingKey, coverage: coverage)
            XCTAssertEqual(siblingDetail.headline, .blocked(name: "Work", others: 0, until: workEnd))
            XCTAssertTrue(siblingDetail.showsDegradedNote)
            XCTAssertFalse(siblingDetail.showsUncertaintyNote)
            XCTAssertNil(siblingDetail.ordinaryBreakEnd)
            let siblingRow = try XCTUnwrap(siblingDetail.rows.first)
            XCTAssertEqual(siblingRow.detail, "Active in Flint until \(AppDetailPresentation.endText(workEnd))")

            let instagramDetail = AppDetailLoader.presentation(for: instagramKey, coverage: coverage)
            XCTAssertEqual(instagramDetail.headline, .uncertain)
            XCTAssertTrue(instagramDetail.showsDegradedNote)
            XCTAssertFalse(instagramDetail.showsUncertaintyNote)
            XCTAssertNil(instagramDetail.ordinaryBreakEnd)
            let presetRow = try XCTUnwrap(instagramDetail.rows.first)
            XCTAssertEqual(presetRow.kind, "Instagram preset")
            XCTAssertEqual(presetRow.tier, "Hardcore")
            XCTAssertEqual(presetRow.detail, "Flint can’t confirm this block right now")
        }
    }
}
