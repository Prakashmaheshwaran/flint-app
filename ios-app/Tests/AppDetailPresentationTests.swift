import XCTest
import FlintCore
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
        XCTAssertEqual(row.kind, "Usage cooldown")
        XCTAssertEqual(row.tier, "Pro")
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
        XCTAssertEqual(detail.headline, .uncertain)
        XCTAssertFalse(try XCTUnwrap(detail.rows.first).detail.contains("until"))
    }

    func testDegradedAndUncertaintyNotes() {
        XCTAssertTrue(make(.degraded).showsDegradedNote)
        XCTAssertTrue(make(.protected, [cause("a", .easy, end: 60)], uncertain: true).showsUncertaintyNote)
        XCTAssertFalse(make(.protected, [], uncertain: true).showsUncertaintyNote)
    }
}
