import FamilyControls
import FlintCore
import ManagedSettings
import SwiftUI
import UIKit
import XCTest
@testable import Flint

/// Targeted unit & AX5 layout regressions for UX & Accessibility Repair Batch 4
/// (`SWP-P2-1..4`, `SWP-P3-1..2`; `SWP-U01..SWP-U05`).
@MainActor
final class FlintUXRepairBatch4Tests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
    }

    private func selection(apps: [String]) throws -> FamilyActivitySelection {
        var sel = FamilyActivitySelection(includeEntireCategory: false)
        sel.applicationTokens = try Set(apps.map { try fictionalRuleToken($0) as ApplicationToken })
        return sel
    }

    // MARK: - SWP-U01: FocusHistorySection Natural Spoken Durations

    func testFocusHistorySectionSpokenVoiceOverHelpersSWPU01() {
        let weekHeader = FocusHistorySection.periodHeaderAccessibilityLabel(range: .week, total: 4_800)
        XCTAssertEqual(weekHeader, "7-day focused total, 1 hour 20 minutes")
        XCTAssertFalse(weekHeader.contains("1h 20m"))

        let todayShortHeader = FocusHistorySection.periodHeaderAccessibilityLabel(range: .today, total: 30)
        XCTAssertEqual(todayShortHeader, "Focused today, under 1 minute")
        XCTAssertFalse(todayShortHeader.contains("<1m"))

        XCTAssertEqual(
            FocusHistorySection.periodHeaderAccessibilityLabel(range: .today, total: 60),
            "Focused today, 1 minute"
        )
        XCTAssertEqual(
            FocusHistorySection.periodHeaderAccessibilityLabel(range: .week, total: nil),
            "7-day focused total, No data"
        )

        let moreSentence = FocusHistorySection.spokenComparisonSentence(today: 4_800, difference: 600)
        XCTAssertEqual(moreSentence, "You focused 1 hour 20 minutes today, 10 minutes more than your 7-day average.")
        XCTAssertFalse(moreSentence.contains("1h 20m"))

        let lessSentence = FocusHistorySection.spokenComparisonSentence(today: 30, difference: -60)
        XCTAssertEqual(lessSentence, "You focused under 1 minute today, 1 minute less than your 7-day average.")
        XCTAssertFalse(lessSentence.contains("<1m"))

        let singleDaySentence = FocusHistorySection.spokenComparisonSentence(today: 60, difference: nil)
        XCTAssertEqual(singleDaySentence, "You focused 1 minute today.")

        let todayBar = FocusHistorySection.barAccessibilityLabel(label: "Focused today", value: 4_800)
        XCTAssertEqual(todayBar, "Focused today, 1 hour 20 minutes")
        XCTAssertFalse(todayBar.contains("1h 20m"))

        let avgBar = FocusHistorySection.barAccessibilityLabel(label: "7-day average", value: 30)
        XCTAssertEqual(avgBar, "7-day average, under 1 minute")
        XCTAssertFalse(avgBar.contains("<1m"))

        XCTAssertEqual(
            FocusHistorySection.barAccessibilityLabel(label: "7-day average", value: nil),
            "7-day average, No data"
        )

        XCTAssertEqual(
            FocusHistorySection.dayAccessibilityLabel(dateText: "Today", seconds: 4_800),
            "Today, 1 hour 20 minutes"
        )
        XCTAssertEqual(
            FocusHistorySection.dayAccessibilityLabel(dateText: "Today", seconds: 30),
            "Today, under 1 minute"
        )
        XCTAssertEqual(
            FocusHistorySection.dayAccessibilityLabel(dateText: "Today", seconds: 60),
            "Today, 1 minute"
        )
        XCTAssertEqual(
            FocusHistorySection.dayAccessibilityLabel(dateText: "Dec 27, 2026", seconds: nil),
            "Dec 27, 2026, no data"
        )
    }

    // MARK: - SWP-U02: StartFocusSheet Primary Button Label & Disabled Hints

    func testStartFocusPrimaryButtonLabelAndDisabledHintsSWPU02() {
        let pomodoroLabel = StartFocusSheet.primaryButtonAccessibilityLabel(isPomodoro: true, committedMinutes: 120)
        XCTAssertEqual(pomodoroLabel, "Begin Pomodoro, 2 hours")
        XCTAssertFalse(pomodoroLabel.contains("·"))
        XCTAssertFalse(pomodoroLabel.contains("min"))

        XCTAssertEqual(
            StartFocusSheet.primaryButtonAccessibilityLabel(isPomodoro: true, committedMinutes: 80),
            "Begin Pomodoro, 1 hour 20 minutes"
        )
        XCTAssertEqual(
            StartFocusSheet.primaryButtonAccessibilityLabel(isPomodoro: false, committedMinutes: 45),
            "Begin 45 minutes"
        )

        // Empty Block List
        XCTAssertEqual(
            StartFocusSheet.primaryButtonDisabledHint(
                startSelectionCount: 0,
                allowListMode: false,
                allowListIssueMessage: nil,
                isPomodoro: false,
                hasValidPomodoroPlan: false
            ),
            "Choose what rests first."
        )

        // Empty Allow List (fallback + explicit issue)
        XCTAssertEqual(
            StartFocusSheet.primaryButtonDisabledHint(
                startSelectionCount: 0,
                allowListMode: true,
                allowListIssueMessage: nil,
                isPomodoro: false,
                hasValidPomodoroPlan: false
            ),
            FlintSelectionIssue.emptyAllowList.message
        )
        XCTAssertEqual(
            StartFocusSheet.primaryButtonDisabledHint(
                startSelectionCount: 0,
                allowListMode: true,
                allowListIssueMessage: "Choose at least one individual app to keep open.",
                isPomodoro: false,
                hasValidPomodoroPlan: false
            ),
            "Choose at least one individual app to keep open."
        )

        // Invalid Pomodoro plan with valid selection
        XCTAssertEqual(
            StartFocusSheet.primaryButtonDisabledHint(
                startSelectionCount: 2,
                allowListMode: false,
                allowListIssueMessage: nil,
                isPomodoro: true,
                hasValidPomodoroPlan: false
            ),
            "Choose valid Pomodoro focus, rest, and round values first."
        )

        // Valid Pomodoro & valid Focus states return empty hint
        XCTAssertEqual(
            StartFocusSheet.primaryButtonDisabledHint(
                startSelectionCount: 2,
                allowListMode: false,
                allowListIssueMessage: nil,
                isPomodoro: true,
                hasValidPomodoroPlan: true
            ),
            ""
        )
        XCTAssertEqual(
            StartFocusSheet.primaryButtonDisabledHint(
                startSelectionCount: 2,
                allowListMode: false,
                allowListIssueMessage: nil,
                isPomodoro: false,
                hasValidPomodoroPlan: false
            ),
            ""
        )
    }

    // MARK: - SWP-U03: StartFocusSheet Pomodoro Spoken Value Units

    func testStartFocusSpokenPomodoroValueUnitsSWPU03() {
        let focus = StartFocusSheet.spokenPomodoroValue(title: "Focus", value: 25, unit: "min")
        XCTAssertEqual(focus, "Focus, 25 minutes")
        XCTAssertFalse(focus.contains("min "))

        let rest = StartFocusSheet.spokenPomodoroValue(title: "Rest", value: 1, unit: "min")
        XCTAssertEqual(rest, "Rest, 1 minute")

        XCTAssertEqual(
            StartFocusSheet.spokenPomodoroValue(title: "Rounds", value: 4, unit: ""),
            "Rounds, 4"
        )
        XCTAssertEqual(
            StartFocusSheet.spokenPomodoroValue(title: "Every", value: 2, unit: "rounds"),
            "Every, 2 rounds"
        )
        XCTAssertEqual(
            StartFocusSheet.spokenPomodoroValue(title: "Every", value: 1, unit: "rounds"),
            "Every, 1 round"
        )
    }

    // MARK: - SWP-U04: AddToSessionBlockSheet & ExtendSessionSheet Disabled Hints

    func testTightenAndExtendCommitButtonDisabledHintsSWPU04() throws {
        let frozen = try selection(apps: ["AppA"])
        let emptyAdditions = FamilyActivitySelection(includeEntireCategory: false)
        let emptyEval = FlintSessionTightenDraftEvaluation.evaluate(frozen: frozen, additions: emptyAdditions)
        XCTAssertFalse(emptyEval.canCommit)
        XCTAssertFalse(emptyEval.statusMessage.isEmpty)
        XCTAssertEqual(
            AddToSessionBlockSheet.commitButtonAccessibilityHint(for: emptyEval),
            emptyEval.statusMessage
        )

        let duplicateEval = FlintSessionTightenDraftEvaluation.evaluate(frozen: frozen, additions: frozen)
        XCTAssertFalse(duplicateEval.canCommit)
        XCTAssertEqual(
            AddToSessionBlockSheet.commitButtonAccessibilityHint(for: duplicateEval),
            duplicateEval.statusMessage
        )

        let novelAdditions = try selection(apps: ["AppB"])
        let validEval = FlintSessionTightenDraftEvaluation.evaluate(frozen: frozen, additions: novelAdditions)
        XCTAssertTrue(validEval.canCommit)
        XCTAssertEqual(AddToSessionBlockSheet.commitButtonAccessibilityHint(for: validEval), "")

        XCTAssertEqual(
            ExtendSessionSheet.commitButtonAccessibilityHint(canCommit: false),
            "This session is already at the 23h 59m maximum."
        )
        XCTAssertEqual(ExtendSessionSheet.commitButtonAccessibilityHint(canCommit: true), "")
    }

    // MARK: - SWP-U05: 375pt AX5 Layout Hosting for StartFocusSheet & FocusHistorySection

    func testStartFocusSheetAndFocusHistorySectionFit375ptAX5SWPU05() throws {
        let sel = try selection(apps: ["AppA", "AppB"])
        let longGroup = FlintAppGroup(
            id: "group-long-ax5",
            name: "Very Long Distracting Social Media & Streaming Apps Group",
            selection: sel
        )
        let vm = SessionViewModel(
            observeLifecycle: false,
            breakStatus: { .init() },
            breakPreview: { .unavailable },
            loadGroups: { [longGroup] },
            saveGroup: { _ in .success([longGroup]) },
            deleteGroup: { _ in .success([]) },
            persistBlockSelection: { _ in }
        )
        vm.selection = sel
        vm.isPomodoro = true
        vm.pomodoroRounds = 4
        vm.pomodoroLongRestMinutes = 15
        vm.pomodoroLongRestEvery = 2

        let startSheet = StartFocusSheet(vm: vm, onClose: {})
        let startSize = measure(startSheet, width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(startSize.width, 375.5)
        XCTAssertGreaterThan(startSize.height, 0)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintUXBatch4History-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let todayStart = calendar.startOfDay(for: now)
        let store = FlintHistoryStore(directory: dir, clock: { self.now }, calendar: calendar)
        for (offset, minutes) in [(-4, 30), (-2, 50), (-1, 60), (0, 80)] {
            let day = calendar.date(byAdding: .day, value: offset, to: todayStart)!
            let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
            let end = start.addingTimeInterval(Double(minutes * 60))
            let id = "batch4-\(offset)"
            store.append(.init(type: .started, session: id, at: start, plannedEnd: end,
                               tier: "easy", source: "manual", name: "Focus"))
            store.append(.init(type: .completed, session: id, at: end, route: nil))
        }

        let history = FocusHistoryModel(
            sink: FlintHistorySink(store: store),
            clock: { self.now },
            sessionClock: .init(now: { self.now }, monotonic: { 0 }, bootSessionID: { nil }, calendar: { calendar }),
            calendar: calendar,
            activeSession: { nil },
            acknowledgementKey: "flint.tests.batch4.\(UUID().uuidString)"
        )
        let loaded = expectation(description: "Focus history refreshed")
        history.refresh { _ in loaded.fulfill() }
        wait(for: [loaded], timeout: 5)

        let regularHistory = measure(FocusHistorySection(history: history, range: .week), width: 375, size: .large)
        let ax5History = measure(FocusHistorySection(history: history, range: .week), width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(ax5History.width, 375.5)
        XCTAssertGreaterThan(ax5History.height, regularHistory.height)

        let ax5Today = measure(FocusHistorySection(history: history, range: .today), width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(ax5Today.width, 375.5)
        XCTAssertGreaterThan(ax5Today.height, 0)
    }
}
