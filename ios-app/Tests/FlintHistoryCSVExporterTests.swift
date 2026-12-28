import SwiftUI
import UIKit
import XCTest
import FlintCore
@testable import Flint

final class FlintHistoryCSVExporterTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let ny = TimeZone(identifier: "America/New_York")!

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func lines(of csv: String) -> [String] {
        csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
    }

    // MARK: - EXP-U08: 13-column unified session + break CSV & excluded event types

    func testUnifiedSessionAndBreakExportAndExcludedEventTypesEXPU08() {
        let now = date("2026-10-28T16:00:00Z")
        let s1Start = date("2026-10-28T09:00:00Z")
        let s1End = date("2026-10-28T10:00:00Z")
        let b1Start = date("2026-10-28T09:15:00Z")
        let b1End = date("2026-10-28T09:20:00Z")
        let p1Start = date("2026-10-28T09:30:00Z")
        let p1End = date("2026-10-28T09:35:00Z")
        let s2Start = date("2026-10-28T11:00:00Z")
        let s2End = date("2026-10-28T11:30:00Z")

        let events: [FlintHistoryEvent] = [
            .init(type: .started, session: "s1", at: s1Start, plannedEnd: s1End,
                  tier: "harder", source: "pomodoro", name: "Deep work", rounds: 2),
            .init(type: .breakStarted, session: "s1", at: b1Start, breakEnd: b1End,
                  kind: "ordinary", grant: "g-ord"),
            .init(type: .breakEnded, session: "s1", at: b1End, reason: "resumed",
                  kind: "ordinary", grant: "g-ord"),
            .init(type: .breakStarted, session: "s1", at: p1Start, breakEnd: p1End,
                  kind: "planned", grant: "s1.rest1"),
            .init(type: .breakEnded, session: "s1", at: p1End,
                  kind: "planned", grant: "s1.rest1"),
            .init(type: .completed, session: "s1", at: s1End),

            .init(type: .started, session: "s2", at: s2Start, plannedEnd: s2End,
                  tier: "easy", source: "manual", name: "Reading"),
            .init(type: .endedEarly, session: "s2", at: date("2026-10-28T11:20:00Z"), route: "manual_stop"),

            // Excluded non-focus events:
            .init(type: .accessStarted, session: "credit-1", at: date("2026-10-28T12:00:00Z")),
            .init(type: .accessEnded, session: "credit-1", at: date("2026-10-28T12:05:00Z")),
            .init(type: .failedToArm, session: "failed-1", at: date("2026-10-28T12:10:00Z"), reason: "denied"),
            .init(type: .unknown("future_event"), session: "future-1", at: date("2026-10-28T12:15:00Z")),
        ]

        let snapshot = FlintHistorySnapshot(events: events, historyStart: s1Start, availability: .value)
        let result = FlintHistoryCSVExporter.export(snapshot, activeSessionID: nil, now: now, timeZone: ny)

        guard case let .ready(csv, isDegraded) = result else {
            return XCTFail("Expected .ready CSV result, got \(result)")
        }
        XCTAssertFalse(isDegraded)
        XCTAssertTrue(csv.hasSuffix("\r\n"))

        let rows = lines(of: csv)
        XCTAssertEqual(rows.count, 5) // 1 header + 4 data rows
        XCTAssertEqual(
            rows[0],
            "record_type,session_index,start_utc,end_utc,start_local,end_local,timezone,duration_seconds,strictness_tier,session_category,outcome,break_count,time_confidence"
        )
        // Session 1: 60m - 5m ordinary - 5m planned = 50m = 3000s, break_count = 2.
        XCTAssertEqual(
            rows[1],
            "session,1,2026-10-28T09:00:00Z,2026-10-28T10:00:00Z,2026-10-28 05:00:00,2026-10-28 06:00:00,America/New_York,3000,harder,pomodoro,completed,2,certain"
        )
        XCTAssertEqual(
            rows[2],
            "break_ordinary,1,2026-10-28T09:15:00Z,2026-10-28T09:20:00Z,2026-10-28 05:15:00,2026-10-28 05:20:00,America/New_York,300,harder,pomodoro,resumed,,certain"
        )
        XCTAssertEqual(
            rows[3],
            "break_planned,1,2026-10-28T09:30:00Z,2026-10-28T09:35:00Z,2026-10-28 05:30:00,2026-10-28 05:35:00,America/New_York,300,harder,pomodoro,planned,,certain"
        )
        // Session 2: 20m = 1200s, break_count = 0.
        XCTAssertEqual(
            rows[4],
            "session,2,2026-10-28T11:00:00Z,2026-10-28T11:20:00Z,2026-10-28 07:00:00,2026-10-28 07:20:00,America/New_York,1200,easy,manual,ended_early,0,certain"
        )

        XCTAssertEqual(
            FlintHistoryCSVExporter.defaultFilename(for: now, timeZone: ny),
            "flint-focus-history-2026-10-28.csv"
        )
    }

    // MARK: - EXP-U09: Privacy stripping of custom names and raw UUIDs

    func testPrivacyStripsCustomNamesAndRawUUIDsEXPU09() {
        let now = date("2026-10-28T16:00:00Z")
        let sessionUUID = "9B2B3D74-1F4A-4C7A-9C3B-9E8A7C6D5E4F"
        let grantUUID = "11223344-5566-7788-99AA-BBCCDDEEFF00"

        let events: [FlintHistoryEvent] = [
            .init(type: .started, session: sessionUUID, at: date("2026-10-28T09:00:00Z"),
                  plannedEnd: date("2026-10-28T09:30:00Z"), tier: "easy", source: "manual",
                  name: "Therapy - Private"),
            .init(type: .breakStarted, session: sessionUUID, at: date("2026-10-28T09:10:00Z"),
                  breakEnd: date("2026-10-28T09:15:00Z"), kind: "ordinary", grant: grantUUID),
            .init(type: .breakEnded, session: sessionUUID, at: date("2026-10-28T09:15:00Z"),
                  reason: "expired", kind: "ordinary", grant: grantUUID),
            .init(type: .completed, session: sessionUUID, at: date("2026-10-28T09:30:00Z")),
        ]

        let result = FlintHistoryCSVExporter.export(
            .init(events: events, historyStart: date("2026-10-28T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: now, timeZone: utc
        )
        guard case let .ready(csv, _) = result else {
            return XCTFail("Expected .ready")
        }

        XCTAssertFalse(csv.contains("Therapy"))
        XCTAssertFalse(csv.contains("Private"))
        XCTAssertFalse(csv.contains(sessionUUID))
        XCTAssertFalse(csv.contains(grantUUID))
    }

    // MARK: - EXP-U10: CWE-1236 formula neutralization and RFC 4180 escaping

    func testFormulaInjectionNeutralizationAndRFC4180EscapingEXPU10() {
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("=SUM(A1)"), "'=SUM(A1)")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("+1+1"), "'+1+1")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("-cmd|' /C calc'"), "'-cmd|' /C calc'")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("@SUM(1,2)"), "\"'@SUM(1,2)\"")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\t=1"), "'\t=1")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\r=1"), "\"'\r=1\"")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\n=1"), "\"'\n=1\"")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField(" \n=1"), "\"' \n=1\"")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\r\n=1"), "\"'\r\n=1\"")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField(" =1"), "' =1")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("a,b\"c\nd"), "\"a,b\"\"c\nd\"")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("America/New_York"), "America/New_York")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField(""), "")
    }

    // MARK: - EXP-U11: Closed allow-lists for tampered tier, source, and break reason

    func testClosedAllowListsMapTamperedValuesToUnknownEXPU11() {
        let now = date("2026-10-28T12:00:00Z")
        let events: [FlintHistoryEvent] = [
            .init(type: .started, session: "tampered", at: date("2026-10-28T09:00:00Z"),
                  plannedEnd: date("2026-10-28T09:30:00Z"), tier: "=cmd", source: "+evil", name: "@bad"),
            .init(type: .breakStarted, session: "tampered", at: date("2026-10-28T09:10:00Z"),
                  breakEnd: date("2026-10-28T09:15:00Z"), kind: "ordinary", grant: "g"),
            .init(type: .breakEnded, session: "tampered", at: date("2026-10-28T09:15:00Z"),
                  reason: "@SUM(1,2)", kind: "ordinary", grant: "g"),
            .init(type: .completed, session: "tampered", at: date("2026-10-28T09:30:00Z")),
        ]

        let result = FlintHistoryCSVExporter.export(
            .init(events: events, historyStart: date("2026-10-28T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: now, timeZone: utc
        )
        guard case let .ready(csv, _) = result else {
            return XCTFail("Expected .ready")
        }

        let rows = lines(of: csv)
        XCTAssertEqual(rows.count, 3)
        let sessionCols = rows[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(sessionCols[8], "unknown")  // strictness_tier
        XCTAssertEqual(sessionCols[9], "unknown")  // session_category
        let breakCols = rows[2].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(breakCols[8], "unknown")
        XCTAssertEqual(breakCols[9], "unknown")
        XCTAssertEqual(breakCols[10], "unknown")   // outcome
        XCTAssertFalse(csv.contains("=cmd"))
        XCTAssertFalse(csv.contains("+evil"))
        XCTAssertFalse(csv.contains("@SUM"))
    }

    // MARK: - EXP-U12, U13, U14: Fail-closed unavailable, empty, and degraded export

    func testUnavailableEmptyAndDegradedStatesEXPU12ToU14() {
        let now = date("2026-10-28T12:00:00Z")
        let validSession: [FlintHistoryEvent] = [
            .init(type: .started, session: "s1", at: date("2026-10-28T09:00:00Z"),
                  plannedEnd: date("2026-10-28T09:30:00Z"), tier: "easy", source: "manual", name: "Work"),
            .init(type: .completed, session: "s1", at: date("2026-10-28T09:30:00Z")),
        ]

        // EXP-U12: .unavailable fails closed even if events array were somehow non-empty.
        XCTAssertEqual(
            FlintHistoryCSVExporter.export(
                .init(events: validSession, historyStart: nil, availability: .unavailable),
                now: now, timeZone: utc
            ),
            .unavailable
        )

        // EXP-U13: .empty and .value with zero focus sessions return .empty.
        XCTAssertEqual(
            FlintHistoryCSVExporter.export(
                .init(events: [], historyStart: date("2026-10-28T00:00:00Z"), availability: .empty),
                now: now, timeZone: utc
            ),
            .empty
        )
        XCTAssertEqual(
            FlintHistoryCSVExporter.export(
                .init(events: [.init(type: .failedToArm, session: "f1", at: now, reason: "denied")],
                      historyStart: date("2026-10-28T00:00:00Z"), availability: .value),
                now: now, timeZone: utc
            ),
            .empty
        )

        // EXP-U14: .degraded with 1 readable session returns .ready(..., isDegraded: true).
        let degraded = FlintHistoryCSVExporter.export(
            .init(events: validSession, historyStart: date("2026-10-28T00:00:00Z"), availability: .degraded),
            now: now, timeZone: utc
        )
        guard case let .ready(csv, isDegraded) = degraded else {
            return XCTFail("Expected .ready degraded export")
        }
        XCTAssertTrue(isDegraded)
        XCTAssertEqual(lines(of: csv).count, 2)
    }

    // MARK: - EXP-U15: Certain vs uncertain break export and honest lower-bound duration

    func testCertainAndUncertainBreakExportEXPU15() {
        let now = date("2026-10-28T15:00:00Z")
        let uncertain = FlintEventTimeConfidence.uncertain(reason: "same_boot_drift")

        let s1Start = date("2026-10-28T09:00:00Z")
        let s1End = date("2026-10-28T09:20:00Z")
        let s2Start = date("2026-10-28T10:00:00Z")
        let s2End = date("2026-10-28T10:20:00Z")

        let events: [FlintHistoryEvent] = [
            // Session 1: 20m with certain 5m break -> 15m (900s), certain.
            .init(type: .started, session: "s-certain", at: s1Start, plannedEnd: s1End,
                  tier: "easy", source: "manual", name: "Certain", timeConfidence: .certain),
            .init(type: .breakStarted, session: "s-certain", at: date("2026-10-28T09:05:00Z"),
                  breakEnd: date("2026-10-28T09:10:00Z"), kind: "ordinary", grant: "g-cert",
                  timeConfidence: .certain),
            .init(type: .breakEnded, session: "s-certain", at: date("2026-10-28T09:10:00Z"),
                  reason: "expired", kind: "ordinary", grant: "g-cert", timeConfidence: .certain),
            .init(type: .completed, session: "s-certain", at: s1End, timeConfidence: .certain),

            // Session 2: 20m with uncertain ordinary break (max 5m) -> 15m (900s) lower bound, uncertain.
            .init(type: .started, session: "s-uncertain", at: s2Start, plannedEnd: s2End,
                  tier: "harder", source: "manual", name: "Uncertain", timeConfidence: .certain),
            .init(type: .openIntercepted, session: "s-uncertain", at: s2End, timeConfidence: .certain),
            .init(type: .breakStarted, session: "s-uncertain", at: date("2026-10-28T10:08:00Z"),
                  breakEnd: date("2026-10-28T10:13:00Z"), kind: "ordinary", grant: "g-unc",
                  timeConfidence: uncertain),
            .init(type: .completed, session: "s-uncertain", at: s2End, timeConfidence: .certain),
        ]

        let snapshot = FlintHistorySnapshot(events: events, historyStart: date("2026-10-28T00:00:00Z"), availability: .value)
        let summaries = FlintHistoryAggregator.sessionSummaries(events, activeSessionID: nil, now: now)
        let result = FlintHistoryCSVExporter.export(snapshot, activeSessionID: nil, now: now, timeZone: utc)
        guard case let .ready(csv, _) = result else {
            return XCTFail("Expected .ready")
        }

        let rows = lines(of: csv)
        XCTAssertEqual(rows.count, 5)

        let certBreak = rows[2].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(certBreak[0], "break_ordinary")
        XCTAssertEqual(certBreak[7], "300")
        XCTAssertEqual(certBreak[12], "certain")

        let uncSession = rows[3].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(uncSession[0], "session")
        XCTAssertEqual(uncSession[7], "\(Int(summaries[1].focusedSeconds.rounded(.towardZero)))")
        XCTAssertEqual(uncSession[7], "900")
        XCTAssertEqual(uncSession[10], "unconfirmed")
        XCTAssertEqual(uncSession[12], "uncertain")

        let uncBreak = rows[4].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(uncBreak[0], "break_ordinary")
        XCTAssertEqual(uncBreak[2], "") // start_utc omitted when uncertain
        XCTAssertEqual(uncBreak[3], "") // end_utc omitted when uncertain
        XCTAssertEqual(uncBreak[7], "") // duration_seconds never fabricated
        XCTAssertEqual(uncBreak[12], "uncertain")
    }

    // MARK: - QA Regressions: F1 (same-millisecond post-terminal break_ended) & F2 (corrupt .unconfirmed end/confidence)

    func testSameMillisecondOutboxBreakEndedRetainsRecoveryAndExpiredOutcomeF1() {
        let now = date("2026-10-28T16:00:00Z")

        // Case 1: Emergency Pass ends session during active break; outbox projects break_ended(reason: "recovery")
        // at the exact same millisecond after ended_early was already appended.
        let s1Start = date("2026-10-28T09:00:00Z")
        let s1PlannedEnd = date("2026-10-28T09:30:00Z")
        let b1Start = date("2026-10-28T09:20:00Z")
        let b1End = date("2026-10-28T09:22:00Z")

        // Case 2: Ordinary break expires at exact session deadline; outbox projects break_ended(reason: "expired")
        // at the exact same millisecond after completed was already appended.
        let s2Start = date("2026-10-28T10:00:00Z")
        let s2End = date("2026-10-28T10:30:00Z")
        let b2Start = date("2026-10-28T10:25:00Z")

        let events: [FlintHistoryEvent] = [
            .init(type: .started, session: "s-recovery", at: s1Start, plannedEnd: s1PlannedEnd,
                  tier: "easy", source: "manual", name: "Work"),
            .init(type: .breakStarted, session: "s-recovery", at: b1Start, breakEnd: date("2026-10-28T09:25:00Z"),
                  kind: "ordinary", grant: "g-recovery"),
            .init(type: .endedEarly, session: "s-recovery", at: b1End, route: "emergency_pass"),
            .init(type: .breakEnded, session: "s-recovery", at: b1End, reason: "recovery",
                  kind: "ordinary", grant: "g-recovery"),

            .init(type: .started, session: "s-expired", at: s2Start, plannedEnd: s2End,
                  tier: "easy", source: "manual", name: "Study"),
            .init(type: .breakStarted, session: "s-expired", at: b2Start, breakEnd: s2End,
                  kind: "ordinary", grant: "g-expired"),
            .init(type: .completed, session: "s-expired", at: s2End),
            .init(type: .breakEnded, session: "s-expired", at: s2End, reason: "expired",
                  kind: "ordinary", grant: "g-expired"),
        ]

        let result = FlintHistoryCSVExporter.export(
            .init(events: events, historyStart: date("2026-10-28T00:00:00Z"), availability: .value),
            activeSessionID: nil, now: now, timeZone: utc
        )
        guard case let .ready(csv, _) = result else {
            return XCTFail("Expected .ready")
        }

        let rows = lines(of: csv)
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(
            rows[2],
            "break_ordinary,1,2026-10-28T09:20:00Z,2026-10-28T09:22:00Z,2026-10-28 09:20:00,2026-10-28 09:22:00,GMT,120,easy,manual,recovery,,certain"
        )
        XCTAssertEqual(
            rows[4],
            "break_ordinary,2,2026-10-28T10:25:00Z,2026-10-28T10:30:00Z,2026-10-28 10:25:00,2026-10-28 10:30:00,GMT,300,easy,manual,expired,,certain"
        )
    }

    func testCorruptInvertedPlanAndZeroDurationUnconfirmedOmitUnevidencedEndAndMarkUncertainF2() {
        let now1 = date("2026-10-28T16:00:00Z")
        let now2 = date("2026-10-29T18:30:00Z")

        let events: [FlintHistoryEvent] = [
            // Case 1: Inverted plan (plannedEnd < started.at) from 8 days earlier — must never leak export-time now.
            .init(type: .started, session: "s-inverted", at: date("2026-10-20T09:00:00Z"),
                  plannedEnd: date("2026-10-20T08:00:00Z"), tier: "easy", source: "manual", name: "Inverted"),
            .init(type: .completed, session: "s-inverted", at: date("2026-10-20T09:30:00Z")),

            // Case 2: Zero-duration corrupt terminal (ended_early.at == started.at) — must never emit unevidenced plannedEnd.
            .init(type: .started, session: "s-zero", at: date("2026-10-28T09:00:00Z"),
                  plannedEnd: date("2026-10-28T09:30:00Z"), tier: "easy", source: "manual", name: "Zero"),
            .init(type: .endedEarly, session: "s-zero", at: date("2026-10-28T09:00:00Z"), route: "manual_stop"),
        ]

        let snapshot = FlintHistorySnapshot(events: events, historyStart: date("2026-10-20T00:00:00Z"), availability: .value)
        let result1 = FlintHistoryCSVExporter.export(snapshot, activeSessionID: nil, now: now1, timeZone: utc)
        let result2 = FlintHistoryCSVExporter.export(snapshot, activeSessionID: nil, now: now2, timeZone: utc)

        guard case let .ready(csv1, _) = result1, case let .ready(csv2, _) = result2 else {
            return XCTFail("Expected .ready")
        }
        // Export must be deterministic and never drift with export wall-clock now.
        XCTAssertEqual(csv1, csv2)

        let rows = lines(of: csv1)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(
            rows[1],
            "session,1,2026-10-20T09:00:00Z,,2026-10-20 09:00:00,,GMT,0,easy,manual,unconfirmed,0,uncertain"
        )
        XCTAssertEqual(
            rows[2],
            "session,2,2026-10-28T09:00:00Z,,2026-10-28 09:00:00,,GMT,0,easy,manual,unconfirmed,0,uncertain"
        )
    }

    // MARK: - EXP-U16: FocusHistoryModel.exportCSV is strictly read-only on disk

    @MainActor
    func testFocusHistoryModelExportCSVIsStrictlyReadOnlyOnDiskEXPU16() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintHistoryCSVReadOnly-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = date("2026-10-28T15:00:00Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc

        let store = FlintHistoryStore(directory: dir, clock: { now }, calendar: calendar)
        XCTAssertTrue(store.append(.init(
            type: .started, session: "ro-1", at: date("2026-10-28T09:00:00Z"),
            plannedEnd: date("2026-10-28T09:45:00Z"), tier: "easy", source: "manual", name: "Private Title"
        )))
        XCTAssertTrue(store.append(.init(
            type: .completed, session: "ro-1", at: date("2026-10-28T09:45:00Z")
        )))
        // Drain initial events once so events.jsonl and metadata.json are on disk before export.
        _ = store.read()

        let beforeFiles = try snapshotDirectoryContents(dir)
        XCTAssertFalse(beforeFiles.isEmpty)

        let sink = FlintHistorySink(store: store, isExtension: false, activity: { $0(false) })
        let model = FocusHistoryModel(
            sink: sink,
            clock: { now },
            sessionClock: .init(now: { now }, monotonic: { 0 }, bootSessionID: { nil }, calendar: { calendar }),
            calendar: calendar,
            activeSession: { nil },
            acknowledgementKey: "flint.tests.csv.\(UUID().uuidString)"
        )

        let result: FlintHistoryCSVExportResult = await withCheckedContinuation { continuation in
            model.exportCSV { continuation.resume(returning: $0) }
        }

        guard case let .ready(csv, isDegraded) = result else {
            return XCTFail("Expected .ready from live temp store, got \(result)")
        }
        XCTAssertFalse(isDegraded)
        XCTAssertEqual(lines(of: csv).count, 2)
        XCTAssertFalse(csv.contains("Private Title"))

        let afterFiles = try snapshotDirectoryContents(dir)
        XCTAssertEqual(beforeFiles, afterFiles, "Export must never mutate FlintHistoryStore files or metadata")
        XCTAssertFalse(afterFiles.keys.contains(where: { $0.lowercased().hasSuffix(".csv") }))
    }

    // MARK: - Document, text helpers, and 375pt Light/Dark .large/.accessibility5 layout checks

    @MainActor
    func testExportHelpersCancellationAnd375ptLightDarkAX5Layout() throws {
        let now = date("2026-10-28T15:00:00Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc

        // Export gating & accessibility hints
        XCTAssertFalse(FocusHistoryText.canExport(nil))
        XCTAssertEqual(
            FocusHistoryText.exportAccessibilityHint(summary: nil),
            "Available once focus history finishes loading."
        )

        let unavailableSummary = FlintHistoryAggregator.summarize(
            .init(events: [], historyStart: nil, availability: .unavailable),
            activeSessionID: nil, now: now, calendar: calendar
        )
        XCTAssertFalse(FocusHistoryText.canExport(unavailableSummary))

        let emptySummary = FlintHistoryAggregator.summarize(
            .init(events: [], historyStart: date("2026-10-28T00:00:00Z"), availability: .empty),
            activeSessionID: nil, now: now, calendar: calendar
        )
        XCTAssertFalse(FocusHistoryText.canExport(emptySummary))
        XCTAssertEqual(
            FocusHistoryText.exportAccessibilityHint(summary: emptySummary),
            "Start a focus session before exporting."
        )

        // Cancellation detection
        XCTAssertTrue(FocusHistorySection.isExportCancellation(CancellationError()))
        XCTAssertTrue(FocusHistorySection.isExportCancellation(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)))
        XCTAssertTrue(FocusHistorySection.isExportCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertFalse(FocusHistorySection.isExportCancellation(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)))

        // FileDocument UTF-8 payload check
        let doc = FocusHistoryCSVDocument(csv: FlintHistoryCSVExporter.headerLine + "\r\n")
        XCTAssertEqual(FocusHistoryCSVDocument.readableContentTypes, [.commaSeparatedText])
        XCTAssertEqual(doc.csv, FlintHistoryCSVExporter.headerLine + "\r\n")

        // 375pt Light/Dark .large and .accessibility5 layout check
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintHistoryLayout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FlintHistoryStore(directory: dir, clock: { now }, calendar: calendar)
        for (offset, minutes) in [(-4, 30), (-2, 50), (-1, 60), (0, 45)] {
            let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
            let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
            let end = start.addingTimeInterval(Double(minutes * 60))
            let id = "layout-\(offset)"
            store.append(.init(type: .started, session: id, at: start, plannedEnd: end,
                               tier: "easy", source: "manual", name: "Focus"))
            store.append(.init(type: .completed, session: id, at: end))
        }

        let history = FocusHistoryModel(
            sink: FlintHistorySink(store: store, isExtension: false, activity: { $0(false) }),
            clock: { now },
            sessionClock: .init(now: { now }, monotonic: { 0 }, bootSessionID: { nil }, calendar: { calendar }),
            calendar: calendar,
            activeSession: { nil },
            acknowledgementKey: "flint.tests.layout.\(UUID().uuidString)"
        )
        let loaded = expectation(description: "History refreshed")
        history.refresh { _ in loaded.fulfill() }
        wait(for: [loaded], timeout: 5)
        XCTAssertTrue(FocusHistoryText.canExport(history.summary))

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let largeSize = measure(
                FocusHistorySection(history: history, range: .week).preferredColorScheme(scheme),
                width: 375,
                size: .large
            )
            let ax5Size = measure(
                FocusHistorySection(history: history, range: .week).preferredColorScheme(scheme),
                width: 375,
                size: .accessibility5
            )
            XCTAssertLessThanOrEqual(largeSize.width, 375.5)
            XCTAssertLessThanOrEqual(ax5Size.width, 375.5)
            XCTAssertGreaterThan(ax5Size.height, largeSize.height)
        }
    }

    @MainActor
    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
    }

    private func snapshotDirectoryContents(_ root: URL) throws -> [String: Data] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return [:]
        }
        var files: [String: Data] = [:]
        while let url = enumerator.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let relPath = url.path.replacingOccurrences(of: root.path + "/", with: "")
            files[relPath] = try Data(contentsOf: url)
        }
        return files
    }
}
