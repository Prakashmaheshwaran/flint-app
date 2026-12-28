import XCTest
import FlintCore
@testable import Flint

final class FlintRuleNumberTests: XCTestCase {
    func testDirectMinuteEntryAtBothEndsAndWithLocalDigits() {
        let draft = RuleNumberDraft(original: 25, range: CooldownCycle.blockRange, step: 1)
        for (input, number) in [("1", 1), ("1440", 1_440), ("٢٥", 25), ("１５", 15), (" 05\n", 5), ("१२", 12)] {
            XCTAssertEqual(draft.parse(input), number)
        }
        let large = RuleNumberDraft(original: 1, range: 0...Int.max, step: 1)
        XCTAssertEqual(large.parse(String(Int.max)), Int.max)
        XCTAssertNil(large.parse(String(Int.max) + "0"))
    }

    func testInvalidPasteCannotBeCoercedIntoAValidValue() {
        let draft = RuleNumberDraft(original: 15, range: CooldownCycle.blockRange, step: 1)
        for invalid in ["", " ", "0", "1441", "-1", "+1", "1.0", "1,2", "3 4", "10 min", "2:30",
                        "Ⅳ", "②", "3️⃣", "1\n4", "1e1", String(repeating: "1", count: 1_000_000)] {
            XCTAssertNil(draft.applying(invalid, current: 15, enabled: true))
        }
        XCTAssertEqual(draft.original, 15)
    }

    func testChangedOrLockedDraftCannotApplyItsOldValue() {
        let draft = RuleNumberDraft(original: 10, range: CooldownCycle.usageRange, step: 1)
        XCTAssertEqual(draft.applying("720", current: 10, enabled: true), 720)
        XCTAssertNil(draft.applying("721", current: 10, enabled: true))
        XCTAssertNil(draft.applying("5", current: 15, enabled: true))
        XCTAssertNil(draft.applying("5", current: 10, enabled: false))
    }

    func testDailyControlsKeepTheirExistingRangesAndDoNotRewriteOlderValues() {
        let daily = RuleNumberDraft(original: 0, range: 5...480, step: 5)
        for rejected in [0, 1, 4, 6, 479, 485, Int.min, Int.max] { XCTAssertFalse(daily.accepts(rejected)) }
        for value in stride(from: 5, through: 480, by: 5) {
            XCTAssertEqual(daily.applying(String(value), current: 0, enabled: true), value)
        }
        XCTAssertEqual(daily.original, 0)
        let opens = RuleNumberDraft(original: 3, range: 1...20, step: 1)
        XCTAssertEqual(opens.parse("20"), 20)
        XCTAssertNil(opens.parse("21"))
        XCTAssertNil(RuleNumberDraft(original: 2, range: 0...5, step: 0).parse("3"))
    }

    func testQuickChoicesAreExactPairsWithNoPresetForACustomCombination() {
        let options = CooldownCycle.quickChoices
        XCTAssertEqual(options, [.init(usage: 5, block: 25), .init(usage: 10, block: 15)])
        XCTAssertTrue(options.allSatisfy(\.valid))
        XCTAssertEqual(options.map(\.spoken), ["Use for 5 minutes, then block for 25 minutes",
                                              "Use for 10 minutes, then block for 15 minutes"])
        var manual = CooldownCycle(usage: 5, block: 15)
        XCTAssertFalse(options.contains(manual))
        XCTAssertTrue(manual.valid)
        manual = .init(usage: 1, block: 1)
        XCTAssertEqual(manual.spoken, "Use for 1 minute, then block for 1 minute")
        XCTAssertTrue(CooldownCycle(usage: 720, block: 1_440).valid)
        XCTAssertFalse(CooldownCycle(usage: 0, block: 15).valid)
        XCTAssertFalse(CooldownCycle(usage: 721, block: 15).valid)
        XCTAssertFalse(CooldownCycle(usage: 10, block: 0).valid)
        XCTAssertFalse(CooldownCycle(usage: 10, block: 1_441).valid)
    }

    func testDailyResetUsesTheSavedCityWhileTraveling() throws {
        let local = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertTrue(RuleResetDescription.message(timeZoneID: "America/New_York", current: local).contains("New York"))
        XCTAssertTrue(RuleResetDescription.message(timeZoneID: nil, current: local).contains("Tokyo"))
        XCTAssertFalse(RuleResetDescription.message(timeZoneID: "Unknown/Zone", current: local).contains("midnight"))
    }
}
