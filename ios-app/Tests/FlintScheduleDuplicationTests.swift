import FamilyControls
import ManagedSettings
import SwiftUI
import UIKit
import XCTest
@testable import FlintCore
@testable import Flint

/// Unit and offscreen layout tests for `ScheduleDuplication` and `ScheduleEditor` duplication UI.
/// Uses synthetic fixtures only — no live storage, permissions, simulator launch, or device claims.
final class FlintScheduleDuplicationTests: XCTestCase {
    // Monday, 28 Dec 2026 at 10:00:00 UTC.
    private let mondayTenUTC = Date(timeIntervalSince1970: 1_798_452_000)

    private func makeSelection(
        apps: [String] = [],
        categories: [String] = [],
        sites: [String] = [],
        includeEntireCategory: Bool = false
    ) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection(includeEntireCategory: includeEntireCategory)
        selection.applicationTokens = try Set(apps.map { try fictionalRuleToken("dup-app-\($0)") as ApplicationToken })
        selection.categoryTokens = try Set(categories.map { try fictionalRuleToken("dup-cat-\($0)") as ActivityCategoryToken })
        selection.webDomainTokens = try Set(sites.map { try fictionalRuleToken("dup-site-\($0)") as WebDomainToken })
        return selection
    }

    private func makeSchedule(
        id: String = "sched-1",
        name: String = "Work",
        days: Set<Int> = [2, 3, 4, 5, 6],
        startHour: Int = 9,
        startMinute: Int = 0,
        endHour: Int = 17,
        endMinute: Int = 0,
        breakLevel: BreakLevel = .hardcore,
        selection: FamilyActivitySelection,
        allowListMode: Bool = false,
        enabled: Bool = true,
        protection: FlintRuleProtection? = FlintRuleProtection(revision: 1, timeZoneID: "America/New_York"),
        oneShot: FlintRuleWindow? = nil
    ) -> FlintScheduleRule {
        FlintScheduleRule(
            id: id,
            name: name,
            schedule: FlintSchedule(
                daysOfWeek: days,
                startHour: startHour,
                startMinute: startMinute,
                endHour: endHour,
                endMinute: endMinute
            ),
            breakLevel: breakLevel,
            selection: selection,
            allowListMode: allowListMode,
            enabled: enabled,
            protection: protection,
            oneShot: oneShot
        )
    }

    // MARK: DUP-U01 — Recurring schedule duplication + fresh protection

    func testDUPU01RecurringScheduleDuplicationProducesIndependentDraft() throws {
        let selection = try makeSelection(
            apps: ["ig", "tiktok"],
            categories: ["social"],
            sites: ["reddit"],
            includeEntireCategory: true
        )
        let source = makeSchedule(
            id: "work-001",
            name: "Work",
            days: [2, 3, 4, 5, 6],
            startHour: 9,
            endHour: 17,
            breakLevel: .hardcore,
            selection: selection,
            allowListMode: false,
            enabled: false,
            protection: FlintRuleProtection(revision: 4, timeZoneID: "America/New_York")
        )

        let result = ScheduleDuplication.makeDraft(
            from: source,
            reloading: { [source] },
            now: mondayTenUTC
        )
        let draft = try XCTUnwrap(try? result.get(), "Expected valid recurring schedule duplication to succeed")

        XCTAssertNotEqual(draft.id, source.id)
        XCTAssertFalse(draft.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertEqual(draft.name, "Work copy")
        XCTAssertEqual(draft.schedule, source.schedule)
        XCTAssertEqual(draft.breakLevel, .hardcore)
        XCTAssertEqual(draft.allowListMode, false)
        XCTAssertEqual(draft.selection, selection)
        XCTAssertTrue(draft.selection.includeEntireCategory)
        XCTAssertTrue(draft.enabled, "Duplicated draft defaults to enabled even when source is off")
        XCTAssertNil(draft.oneShot)

        let protection = try XCTUnwrap(draft.protection)
        XCTAssertEqual(protection.revision, 1)
        XCTAssertEqual(protection.activityRevision, 1)
        XCTAssertNotEqual(protection.incarnation, source.protection?.incarnation)
        XCTAssertEqual(protection.timeZoneID, "America/New_York")
        XCTAssertNil(protection.occurrence)
        XCTAssertNil(protection.queuedChange)
        XCTAssertNil(protection.pendingEditDelay)
        XCTAssertFalse(protection.requiresTierReview)

        // ID collision avoidance: if generator first returns source.id, makeDraft mints a fresh non-colliding ID.
        let nonColliding = try ScheduleDuplication.makeDraft(
            from: source,
            reloading: { [source] },
            now: mondayTenUTC,
            makeID: { source.id }
        ).get()
        XCTAssertNotEqual(nonColliding.id, source.id)
    }

    // MARK: DUP-U02 — Default copy naming normalization & collision avoidance

    func testDUPU02DefaultCopyNameNormalizesStripsSuffixesAndAvoidsCollisions() {
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "Evening quiet ", existingNames: ["Evening quiet "]),
            "Evening quiet copy"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "   ", existingNames: []),
            "Schedule copy"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "", existingNames: ["Schedule copy"]),
            "Schedule copy 2"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "Work copy", existingNames: ["Work", "Work copy"]),
            "Work copy 2"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "Evening quiet copy", existingNames: ["Evening quiet copy"]),
            "Evening quiet copy 2"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(
                for: "Work copy 2",
                existingNames: ["Work", "Work copy", "Work copy 2"]
            ),
            "Work copy 3"
        )
        // Case-insensitive suffix stripping and collision checks, never stacking "copy copy".
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(
                for: "Work COPY",
                existingNames: ["  work copy  ", "WORK COPY 2"]
            ),
            "Work copy 3"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(
                for: "Work CoPy 2",
                existingNames: ["Work", "Work copy", "Work copy 2"]
            ),
            "Work copy 3"
        )
        // Unicode names whose lowercased UTF-8 length differs (Turkish İ, Kelvin K) never crash, corrupt, or stack.
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(
                for: "İstanbul copy 2",
                existingNames: ["İstanbul", "İstanbul copy", "İstanbul copy 2"]
            ),
            "İstanbul copy 3"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(
                for: "İngilizce İçin copy 2",
                existingNames: ["İngilizce İçin", "İngilizce İçin copy", "İngilizce İçin copy 2"]
            ),
            "İngilizce İçin copy 3"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(
                for: "İİ copy 2",
                existingNames: ["İİ", "İİ copy", "İİ copy 2"]
            ),
            "İİ copy 3"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "İİ copy 222", existingNames: []),
            "İİ copy"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "İİ COPY", existingNames: []),
            "İİ copy"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "\u{212A} copy 2", existingNames: []),
            "\u{212A} copy"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(
                for: "\u{212A} copy 2",
                existingNames: ["\u{212A} copy", "\u{212A} copy 2"]
            ),
            "\u{212A} copy 3"
        )
        // Non-numeric or `< 2` copy words are preserved as part of the stem.
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "My copy of work", existingNames: []),
            "My copy of work copy"
        )
        XCTAssertEqual(
            ScheduleDuplication.defaultCopyName(for: "Draft copy 1", existingNames: []),
            "Draft copy 1 copy"
        )
    }

    // MARK: DUP-U03 — Active rule with queuedChange & pendingEditDelay stays untouched

    func testDUPU03ActiveScheduleWithQueuedChangeAndPendingEditDelayLeavesOriginalUntouched() throws {
        let selection = try makeSelection(apps: ["ig"], sites: ["youtube"])
        let otherSelection = try makeSelection(apps: ["news"])
        let window = FlintRuleWindow(
            start: mondayTenUTC.addingTimeInterval(-1_800),
            end: mondayTenUTC.addingTimeInterval(3_600)
        )
        var protection = FlintRuleProtection(
            revision: 5,
            timeZoneID: "Europe/Warsaw",
            requiresTierReview: true
        )
        protection.occurrence = window
        protection.queuedChange = FlintQueuedRuleChange(
            action: .edit,
            baseRevision: 5,
            window: window,
            snapshot: Data("queued".utf8),
            fingerprint: "queued-fp"
        )
        protection.pendingEditDelay = FlintPendingEditDelay(
            action: .turnOff,
            baseRevision: 5,
            snapshot: Data("delay".utf8),
            fingerprint: "delay-fp",
            anchor: FlintEditDelayAnchor(
                duration: 600,
                remainingSeconds: 420,
                instant: FlintLedgerInstant(wall: mondayTenUTC, monotonic: 120, bootID: "boot-1")
            ),
            status: .countingDown
        )

        let original = makeSchedule(
            id: "active-1",
            name: "Deep focus",
            selection: selection,
            protection: protection
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let originalSnapshot = try encoder.encode(original)

        var draft = try ScheduleDuplication.makeDraft(
            from: original,
            reloading: { [original] },
            now: mondayTenUTC
        ).get()

        // Mutate the draft extensively to verify full value detachment.
        draft.name = "Weekend focus"
        draft.selection = otherSelection
        draft.enabled = false
        draft.breakLevel = .easy

        XCTAssertEqual(try encoder.encode(original), originalSnapshot)
        XCTAssertEqual(original.id, "active-1")
        XCTAssertEqual(original.selection, selection)
        XCTAssertEqual(original.protection?.revision, 5)
        XCTAssertEqual(original.protection?.queuedChange, protection.queuedChange)
        XCTAssertEqual(original.protection?.pendingEditDelay, protection.pendingEditDelay)
        XCTAssertEqual(original.protection?.occurrence, window)
        XCTAssertEqual(original.protection?.requiresTierReview, true)

        let draftProtection = try XCTUnwrap(draft.protection)
        XCTAssertEqual(draftProtection.revision, 1)
        XCTAssertNotEqual(draftProtection.incarnation, original.protection?.incarnation)
        XCTAssertEqual(draftProtection.timeZoneID, "Europe/Warsaw")
        XCTAssertNil(draftProtection.occurrence)
        XCTAssertNil(draftProtection.queuedChange)
        XCTAssertNil(draftProtection.pendingEditDelay)
        XCTAssertFalse(draftProtection.requiresTierReview)
    }

    // MARK: DUP-U04 — Allow-list detached selection strips categories & websites

    func testDUPU04AllowListDuplicationCopiesOnlyApplicationTokensAndFailsWhenEmpty() throws {
        let mixed = try makeSelection(
            apps: ["phone", "messages"],
            categories: ["social"],
            sites: ["example"],
            includeEntireCategory: true
        )
        let allowRule = makeSchedule(
            id: "allow-1",
            name: "Essentials",
            selection: mixed,
            allowListMode: true
        )

        let draft = try ScheduleDuplication.makeDraft(
            from: allowRule,
            reloading: { [allowRule] },
            now: mondayTenUTC
        ).get()

        XCTAssertTrue(draft.allowListMode)
        XCTAssertEqual(draft.selection.applicationTokens, mixed.applicationTokens)
        XCTAssertTrue(draft.selection.categoryTokens.isEmpty)
        XCTAssertTrue(draft.selection.webDomainTokens.isEmpty)
        XCTAssertFalse(draft.selection.includeEntireCategory)

        // Allow-list schedule with only stray category/site tokens and zero apps fails closed.
        let strayOnly = try makeSelection(categories: ["social"], sites: ["example"])
        let brokenAllow = makeSchedule(
            id: "allow-empty",
            name: "Broken allow",
            selection: strayOnly,
            allowListMode: true
        )
        let failed = ScheduleDuplication.makeDraft(
            from: brokenAllow,
            reloading: { [brokenAllow] },
            now: mondayTenUTC
        )
        XCTAssertEqual(failed, .failure(.invalidSelection(.emptyAllowList, .allowList)))
    }

    // MARK: DUP-U05 — Storage unavailable fails closed

    func testDUPU05UnavailableStorageFailsClosedWithExactMessage() throws {
        let selection = try makeSelection(apps: ["ig"])
        let source = makeSchedule(selection: selection)

        let result = ScheduleDuplication.makeDraft(
            from: source,
            reloading: { nil },
            now: mondayTenUTC
        )
        XCTAssertEqual(result, .failure(.unavailable))
        XCTAssertEqual(ScheduleDuplication.Problem.unavailable.title, "Couldn’t duplicate schedule")
        XCTAssertEqual(
            ScheduleDuplication.Problem.unavailable.message,
            "Saved schedules are unavailable right now. Your existing schedules were not changed."
        )
    }

    // MARK: DUP-U06 — Deleted, modified, blank-ID, or duplicate-ID source fails closed

    func testDUPU06ChangedOrRemovedSourceFailsClosed() throws {
        let selection = try makeSelection(apps: ["ig"])
        let source = makeSchedule(id: "sched-1", name: "Work", selection: selection)

        var renamed = source
        renamed.name = "Work edited"

        var bumped = source
        bumped.protection?.revision = 2

        let deletedResult = ScheduleDuplication.makeDraft(from: source, reloading: { [] }, now: mondayTenUTC)
        let renamedResult = ScheduleDuplication.makeDraft(from: source, reloading: { [renamed] }, now: mondayTenUTC)
        let bumpedResult = ScheduleDuplication.makeDraft(from: source, reloading: { [bumped] }, now: mondayTenUTC)
        let duplicateIDResult = ScheduleDuplication.makeDraft(from: source, reloading: { [source, source] }, now: mondayTenUTC)

        let blankIDSource = makeSchedule(id: "   ", name: "Blank", selection: selection)
        let blankIDResult = ScheduleDuplication.makeDraft(from: blankIDSource, reloading: { [blankIDSource] }, now: mondayTenUTC)

        for result in [deletedResult, renamedResult, bumpedResult, duplicateIDResult, blankIDResult] {
            XCTAssertEqual(result, .failure(.changed))
        }
        XCTAssertEqual(
            ScheduleDuplication.Problem.changed.message,
            "That schedule changed or was removed. Check the refreshed list before trying again."
        )
    }

    // MARK: DUP-U07 — Invalid selections fail closed

    func testDUPU07InvalidSelectionFailsClosed() throws {
        let emptyRule = makeSchedule(id: "empty-1", selection: FamilyActivitySelection())
        let emptyResult = ScheduleDuplication.makeDraft(
            from: emptyRule,
            reloading: { [emptyRule] },
            now: mondayTenUTC
        )
        XCTAssertEqual(emptyResult, .failure(.invalidSelection(.emptySelection, .blockList)))
        XCTAssertEqual(
            ScheduleDuplication.Problem.invalidSelection(.emptySelection, .blockList).message,
            FlintSelectionIssue.emptySelection.message(for: .blockList)
        )

        let cap = FlintShieldLimits.tokenCap
        let overCapApps = try makeSelection(apps: (0...cap).map { "a\($0)" })
        let overCapRule = makeSchedule(id: "over-1", selection: overCapApps)
        let overCapResult = ScheduleDuplication.makeDraft(
            from: overCapRule,
            reloading: { [overCapRule] },
            now: mondayTenUTC
        )
        XCTAssertEqual(
            overCapResult,
            .failure(.invalidSelection(.tooManyTokens(count: cap + 1, cap: cap), .blockList))
        )
    }

    // MARK: DUP-U08 — One-time (oneShot) schedule projection in source time zone

    func testDUPU08FinishedOneShotRollsForwardInSourceTimeZoneWithValidWindow() throws {
        let selection = try makeSelection(apps: ["ig"])
        let nyZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = nyZone

        // Yesterday: Sun 27 Dec 2026, 14:00–16:30 EST.
        let yesterdayWindow = try XCTUnwrap(
            FlintOneShotSchedule.window(
                year: 2026, month: 12, day: 27,
                startMinute: 14 * 60, endMinute: 16 * 60 + 30,
                zone: nyZone
            )
        )
        let source = makeSchedule(
            id: "os-1",
            name: "Exam sprint",
            selection: selection,
            protection: FlintRuleProtection(revision: 2, timeZoneID: nyZone.identifier),
            oneShot: yesterdayWindow
        )

        // Case 1: Now is Mon 28 Dec 2026 09:00 EST (before 14:00 today) -> projects to today 14:00–16:30 EST.
        let morningNow = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 9, minute: 0))
        )
        let todayDraft = try ScheduleDuplication.makeDraft(
            from: source,
            reloading: { [source] },
            now: morningNow
        ).get()
        let todayWindow = try XCTUnwrap(todayDraft.oneShot)
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: todayWindow.start),
                       DateComponents(year: 2026, month: 12, day: 28, hour: 14, minute: 0))
        XCTAssertEqual(todayWindow.end.timeIntervalSince(todayWindow.start),
                       yesterdayWindow.end.timeIntervalSince(yesterdayWindow.start),
                       accuracy: 0.5)
        XCTAssertNil(FlintOneShotSchedule.issue(for: todayWindow, now: morningNow, startChanged: true))
        XCTAssertEqual(todayDraft.schedule, FlintOneShotSchedule.mirrorSchedule(for: todayWindow, zone: nyZone))

        // Case 2: Now is Mon 28 Dec 2026 15:00 EST (after 14:00 today) -> projects to tomorrow Tue 29 Dec 14:00–16:30 EST.
        let afternoonNow = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 15, minute: 0))
        )
        let tomorrowDraft = try ScheduleDuplication.makeDraft(
            from: source,
            reloading: { [source] },
            now: afternoonNow
        ).get()
        let tomorrowWindow = try XCTUnwrap(tomorrowDraft.oneShot)
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrowWindow.start),
                       DateComponents(year: 2026, month: 12, day: 29, hour: 14, minute: 0))
        XCTAssertEqual(tomorrowWindow.end.timeIntervalSince(tomorrowWindow.start),
                       yesterdayWindow.end.timeIntervalSince(yesterdayWindow.start),
                       accuracy: 0.5)
        XCTAssertNil(FlintOneShotSchedule.issue(for: tomorrowWindow, now: afternoonNow, startChanged: true))
        XCTAssertEqual(tomorrowDraft.schedule, FlintOneShotSchedule.mirrorSchedule(for: tomorrowWindow, zone: nyZone))

        // Case 3: Future one-shot stays untouched.
        let futureWindow = try XCTUnwrap(
            FlintOneShotSchedule.window(
                year: 2027, month: 1, day: 15,
                startMinute: 10 * 60, endMinute: 12 * 60,
                zone: nyZone
            )
        )
        let futureSource = makeSchedule(
            id: "os-future",
            name: "Future sprint",
            selection: selection,
            protection: FlintRuleProtection(revision: 1, timeZoneID: nyZone.identifier),
            oneShot: futureWindow
        )
        let futureDraft = try ScheduleDuplication.makeDraft(
            from: futureSource,
            reloading: { [futureSource] },
            now: morningNow
        ).get()
        XCTAssertEqual(futureDraft.oneShot, futureWindow)
        XCTAssertEqual(futureDraft.schedule, futureSource.schedule)

        // Case 4: DST spring-forward gap on today (Sun 8 Mar 2026 02:30–03:00 shifts 02:30 -> 03:30 > 03:00, unresolvable) falls back cleanly to tomorrow.
        let preGapWindow = try XCTUnwrap(
            FlintOneShotSchedule.window(
                year: 2026, month: 3, day: 7,
                startMinute: 2 * 60 + 30, endMinute: 3 * 60,
                zone: nyZone
            )
        )
        let dstSource = makeSchedule(
            id: "os-dst",
            name: "Early sprint",
            selection: selection,
            protection: FlintRuleProtection(revision: 1, timeZoneID: nyZone.identifier),
            oneShot: preGapWindow
        )
        let dstMorningNow = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 0))
        )
        let dstDraft = try ScheduleDuplication.makeDraft(
            from: dstSource,
            reloading: { [dstSource] },
            now: dstMorningNow
        ).get()
        let dstWindow = try XCTUnwrap(dstDraft.oneShot)
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: dstWindow.start),
                       DateComponents(year: 2026, month: 3, day: 9, hour: 2, minute: 30))
        XCTAssertNil(FlintOneShotSchedule.issue(for: dstWindow, now: dstMorningNow, startChanged: true))

        // Case 5: Tomorrow-DST spring-forward gap (Sat 7 Mar 2026 10:00 EST, 02:30–03:00) skips Sun 8 Mar to Mon 9 Mar.
        let friGapWindow = try XCTUnwrap(
            FlintOneShotSchedule.window(
                year: 2026, month: 3, day: 6,
                startMinute: 2 * 60 + 30, endMinute: 3 * 60,
                zone: nyZone
            )
        )
        let tomorrowGapSource = makeSchedule(
            id: "os-dst-tomorrow-gap",
            name: "Early gap sprint",
            selection: selection,
            protection: FlintRuleProtection(revision: 1, timeZoneID: nyZone.identifier),
            oneShot: friGapWindow
        )
        let satTenEST = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 10, minute: 0))
        )
        let tomorrowGapDraft = try ScheduleDuplication.makeDraft(
            from: tomorrowGapSource,
            reloading: { [tomorrowGapSource] },
            now: satTenEST
        ).get()
        let tomorrowGapWindow = try XCTUnwrap(tomorrowGapDraft.oneShot)
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrowGapWindow.start),
                       DateComponents(year: 2026, month: 3, day: 9, hour: 2, minute: 30))
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrowGapWindow.end),
                       DateComponents(year: 2026, month: 3, day: 9, hour: 3, minute: 0))
        XCTAssertNil(FlintOneShotSchedule.issue(for: tomorrowGapWindow, now: satTenEST, startChanged: true))
        XCTAssertEqual(
            tomorrowGapDraft.schedule,
            FlintOneShotSchedule.mirrorSchedule(for: tomorrowGapWindow, zone: nyZone)
        )

        // Case 6: Tomorrow-DST spring-forward < 15m compression (Sat 7 Mar 2026 10:00 EST, 01:50–03:00 -> 10m on Sun) skips to Mon 9 Mar.
        let friCompressedWindow = try XCTUnwrap(
            FlintOneShotSchedule.window(
                year: 2026, month: 3, day: 6,
                startMinute: 1 * 60 + 50, endMinute: 3 * 60,
                zone: nyZone
            )
        )
        let tomorrowCompressedSource = makeSchedule(
            id: "os-dst-tomorrow-compress",
            name: "Compressed sprint",
            selection: selection,
            protection: FlintRuleProtection(revision: 1, timeZoneID: nyZone.identifier),
            oneShot: friCompressedWindow
        )
        let tomorrowCompressedDraft = try ScheduleDuplication.makeDraft(
            from: tomorrowCompressedSource,
            reloading: { [tomorrowCompressedSource] },
            now: satTenEST
        ).get()
        let tomorrowCompressedWindow = try XCTUnwrap(tomorrowCompressedDraft.oneShot)
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrowCompressedWindow.start),
                       DateComponents(year: 2026, month: 3, day: 9, hour: 1, minute: 50))
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrowCompressedWindow.end),
                       DateComponents(year: 2026, month: 3, day: 9, hour: 3, minute: 0))
        XCTAssertEqual(tomorrowCompressedWindow.end.timeIntervalSince(tomorrowCompressedWindow.start), 70 * 60, accuracy: 0.5)
        XCTAssertNil(FlintOneShotSchedule.issue(for: tomorrowCompressedWindow, now: satTenEST, startChanged: true))
        XCTAssertEqual(
            tomorrowCompressedDraft.schedule,
            FlintOneShotSchedule.mirrorSchedule(for: tomorrowCompressedWindow, zone: nyZone)
        )

        // Case 7: Tomorrow-DST fall-back 25h overnight overflow (Fri 30 Oct 2026 23:45 EDT, 23:30–23:00 -> 24h 30m on Sat) skips to Sun 1 Nov.
        let thuFallBackWindow = try XCTUnwrap(
            FlintOneShotSchedule.window(
                year: 2026, month: 10, day: 29,
                startMinute: 23 * 60 + 30, endMinute: 23 * 60,
                zone: nyZone
            )
        )
        let tomorrowFallBackSource = makeSchedule(
            id: "os-dst-tomorrow-fallback",
            name: "Overnight sprint",
            selection: selection,
            protection: FlintRuleProtection(revision: 1, timeZoneID: nyZone.identifier),
            oneShot: thuFallBackWindow
        )
        let friLateEDT = try XCTUnwrap(
            nyCal.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 23, minute: 45))
        )
        let tomorrowFallBackDraft = try ScheduleDuplication.makeDraft(
            from: tomorrowFallBackSource,
            reloading: { [tomorrowFallBackSource] },
            now: friLateEDT
        ).get()
        let tomorrowFallBackWindow = try XCTUnwrap(tomorrowFallBackDraft.oneShot)
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrowFallBackWindow.start),
                       DateComponents(year: 2026, month: 11, day: 1, hour: 23, minute: 30))
        XCTAssertEqual(nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: tomorrowFallBackWindow.end),
                       DateComponents(year: 2026, month: 11, day: 2, hour: 23, minute: 0))
        XCTAssertEqual(tomorrowFallBackWindow.end.timeIntervalSince(tomorrowFallBackWindow.start), 23.5 * 3_600, accuracy: 0.5)
        XCTAssertNil(FlintOneShotSchedule.issue(for: tomorrowFallBackWindow, now: friLateEDT, startChanged: true))
        XCTAssertEqual(
            tomorrowFallBackDraft.schedule,
            FlintOneShotSchedule.mirrorSchedule(for: tomorrowFallBackWindow, zone: nyZone)
        )
    }

    // MARK: DUP-S04 — Accessibility labels, hints & honest draft copy

    func testDUPS04DuplicateCopyAndAccessibilityContractMatchSpec() {
        XCTAssertEqual(ScheduleDuplicateButton.title, "Duplicate schedule")
        XCTAssertEqual(ScheduleDuplicateButton.symbolName, "plus.square.on.square")
        XCTAssertEqual(
            ScheduleDuplicateButton.accessibilityHintCopy,
            "Opens a new unsaved copy of this saved schedule."
        )
        XCTAssertEqual(
            ScheduleDuplicateDraftNote.copy,
            "Starts as an independent copy. Saving leaves the original schedule unchanged."
        )
    }

    // MARK: DUP-S05 — 375pt AX5 Light/Dark layout & contrast checks

    @MainActor
    func testDUPS05DuplicateButtonDraftNoteAndDeleteRowReflowCleanlyAt375ptAX5() throws {
        let allowedDeletion = RuleDeletionGuardPresentation(
            itemName: "Weekday deep focus schedule",
            itemType: "schedule",
            stableID: "sched-1",
            status: .allowed
        )
        let blockedDeletion = RuleDeletionGuardPresentation(
            itemName: "Weekday deep focus schedule",
            itemType: "schedule",
            stableID: "sched-2",
            status: .blocked(blockers: [], nextOpportunity: mondayTenUTC.addingTimeInterval(3_600), hasOpenEnded: false)
        )

        let editorFooterAllowed = VStack(alignment: .leading, spacing: 0) {
            ScheduleDuplicateDraftNote()
                .padding(.bottom, 12)
            ScheduleDuplicateButton(action: {})
            RuleDeletionActionRow(presentation: allowedDeletion, onTap: {})
                .padding(.top, 24)
        }
        let editorFooterBlocked = VStack(alignment: .leading, spacing: 0) {
            ScheduleDuplicateButton(action: {})
            RuleDeletionActionRow(presentation: blockedDeletion, onTap: {})
                .padding(.top, 24)
        }

        for (width, scheme) in [(375.0, ColorScheme.light), (375.0, .dark), (402.0, .dark)] {
            let standard = try render(editorFooterAllowed, width: width, scheme: scheme, size: .large)
            let expanded = try render(editorFooterAllowed, width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(expanded.height, standard.height)
            _ = try render(editorFooterBlocked, width: width, scheme: scheme, size: .accessibility5)
        }

        // Verify minimum 44pt hit targets and zero horizontal overflow across widths and Dynamic Type sizes.
        for width: CGFloat in [280, 335, 375] {
            for size: DynamicTypeSize in [.large, .xxxLarge, .accessibility5] {
                let buttonSize = measure(ScheduleDuplicateButton(action: {}), width: width, size: size)
                let noteSize = measure(ScheduleDuplicateDraftNote(), width: width, size: size)
                let deleteSize = measure(RuleDeletionActionRow(presentation: allowedDeletion, onTap: {}), width: width, size: size)

                XCTAssertGreaterThanOrEqual(buttonSize.height, 44)
                XCTAssertLessThanOrEqual(buttonSize.width, width + 0.5)
                XCTAssertGreaterThan(noteSize.height, 14)
                XCTAssertLessThanOrEqual(noteSize.width, width + 0.5)
                XCTAssertGreaterThanOrEqual(deleteSize.height, 44)
                XCTAssertLessThanOrEqual(deleteSize.width, width + 0.5)
            }
        }

        // Verify ScheduleEditor renders cleanly in both saved-schedule editing and duplicated-draft modes.
        let selection = try makeSelection(apps: ["ig"])
        let savedRule = makeSchedule(id: "saved-1", name: "Workday", selection: selection)
        let draftRule = try ScheduleDuplication.makeDraft(
            from: savedRule,
            reloading: { [savedRule] },
            now: mondayTenUTC
        ).get()

        let editingView = ScheduleEditor(
            rule: savedRule,
            onSave: { _, _ in .applied },
            onDelete: { _ in .applied },
            onDuplicate: { _ in }
        )
        let duplicatedView = ScheduleEditor(
            rule: draftRule,
            asNew: true,
            copiedFromSchedule: true,
            onSave: { _, _ in .applied }
        )

        for scheme in [ColorScheme.light, .dark] {
            let editHost = UIHostingController(
                rootView: editingView
                    .environment(\.dynamicTypeSize, .accessibility5)
                    .environment(\.colorScheme, scheme)
            )
            let editBounds = editHost.sizeThatFits(in: CGSize(width: 375, height: 1_200))
            XCTAssertLessThanOrEqual(editBounds.width, 375.5)
            XCTAssertGreaterThan(editBounds.height, 200)

            let draftHost = UIHostingController(
                rootView: duplicatedView
                    .environment(\.dynamicTypeSize, .accessibility5)
                    .environment(\.colorScheme, scheme)
            )
            let draftBounds = draftHost.sizeThatFits(in: CGSize(width: 375, height: 1_200))
            XCTAssertLessThanOrEqual(draftBounds.width, 375.5)
            XCTAssertGreaterThan(draftBounds.height, 200)
        }
    }

    @MainActor
    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    @MainActor
    @discardableResult
    private func render<V: View>(
        _ content: V,
        width: CGFloat,
        scheme: ColorScheme,
        size: DynamicTypeSize
    ) throws -> CGSize {
        let view = content
            .padding(width <= 380 ? 16 : 20)
            .frame(width: width, alignment: .topLeading)
            .background(FlintBrand.ground)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size.width, width, accuracy: 0.5)
        let bytes = try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
        XCTAssertGreaterThan(Set(bytes.prefix(1_000_000)).count, 16)
        return image.size
    }
}
