import SwiftUI
import UIKit
import WidgetKit
import XCTest
@testable import Flint
@testable import FlintCore

/// Regression suite for Hardening Batch 3F (Luma Glance, Shortcuts & Focus Filter privacy,
/// accessibility, layout, and contrast audit: H-1, H-2, M-1..M-3, L-1..L-4).
@MainActor
final class FlintHardeningBatch3FPrivacyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var nyCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private var enUS: Locale { Locale(identifier: "en_US_POSIX") }

    private func stripLineComments(_ source: String) -> String {
        source
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    private func iosRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func measure<V: View>(_ view: V, width: CGFloat, height: CGFloat = 200) -> CGSize {
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        return host.sizeThatFits(in: CGSize(width: width, height: height))
    }

    private func makeInput(
        protection: FlintGlanceInput.Protection = .enforcing,
        validOffset: TimeInterval = 600,
        endOffset: TimeInterval = 1_800,
        phase: FlintGlanceInput.Session.Phase? = nil,
        round: Int? = nil,
        rounds: Int? = nil,
        phaseEndOffset: TimeInterval? = nil,
        headlineName: String? = "Deep study",
        headlineTier: String = "Harder",
        nextName: String? = "Work",
        historyAvailability: FlintGlanceInput.History.Availability = .value,
        historySeconds: TimeInterval? = 5_100, // 1h 25m
        historyInProgress: Bool = true
    ) -> FlintGlanceInput {
        let session = FlintGlanceInput.Session(
            id: "sess-3f",
            cause: phase != nil ? .pomodoro : .manual,
            tier: headlineTier,
            isArmed: true,
            startedAt: now.addingTimeInterval(-900),
            endsAt: now.addingTimeInterval(endOffset),
            name: headlineName,
            phase: phase,
            round: round,
            rounds: rounds,
            phaseEndsAt: phaseEndOffset.map { now.addingTimeInterval($0) }
        )
        let headline = headlineName.map {
            FlintGlanceInput.Cause(
                name: $0,
                kind: "session",
                tier: headlineTier,
                endsAt: now.addingTimeInterval(endOffset)
            )
        }
        let next = nextName.map {
            FlintGlanceInput.Occurrence(
                startsAt: now.addingTimeInterval(7_200),
                endsAt: now.addingTimeInterval(10_800),
                name: $0
            )
        }
        return FlintGlanceInput(
            protection: protection,
            checkedAt: now.addingTimeInterval(-30),
            validUntil: now.addingTimeInterval(validOffset),
            session: session,
            protectionEndsAt: protection == .idle ? nil : now.addingTimeInterval(endOffset),
            next: next,
            history: .init(
                availability: historyAvailability,
                seconds: historySeconds,
                inProgress: historyInProgress,
                readAt: now
            ),
            headline: headline
        )
    }

    // MARK: - H-1: Locked-Screen GetFocusStatusIntent Privacy

    #if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
    func testH1_GetFocusStatusIntentRequiresLocalDeviceAuthentication() {
        XCTAssertEqual(
            GetFocusStatusIntent.authenticationPolicy,
            .requiresLocalDeviceAuthentication,
            "Locked-iPhone Siri/Shortcuts must require device unlock before reporting Emergency Pass recovery or protection status"
        )
        XCTAssertFalse(GetFocusStatusIntent.openAppWhenRun)
    }
    #endif

    // MARK: - H-2: Lock Screen / StandBy Widget Privacy

    func testH2_IsTitlePrivacySensitiveCoversAllSensitiveStatesIncludingIdlePlannedRestAndDegraded() {
        let sensitiveStatuses: [FlintGlancePresentation.Status] = [
            .pass, .suspended, .degraded, .enforcing, .armed
        ]
        for status in sensitiveStatuses {
            XCTAssertTrue(
                FlintGlanceWidgetView.isTitlePrivacySensitive(status),
                "Expected status \(status) to be privacy-sensitive"
            )
        }

        let nonSensitiveStatuses: [FlintGlancePresentation.Status] = [
            .idle, .saved, .unavailable, .stale, .expired
        ]
        for status in nonSensitiveStatuses {
            XCTAssertFalse(
                FlintGlanceWidgetView.isTitlePrivacySensitive(status),
                "Expected plain status \(status) not to be privacy-sensitive"
            )
        }

        // Plain idle (no planned rest) -> not privacy-sensitive.
        let plainIdle = FlintGlancePresentation(
            makeInput(protection: .idle, phase: nil, phaseEndOffset: nil, headlineName: nil),
            at: now,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(plainIdle.status, .idle)
        XCTAssertNil(plainIdle.phaseSummary)
        XCTAssertFalse(FlintGlanceWidgetView.isTitlePrivacySensitive(for: plainIdle))

        // Idle with Pomodoro planned rest ("Pomodoro · planned rest") -> MUST be privacy-sensitive.
        let plannedRest = FlintGlancePresentation(
            makeInput(
                protection: .idle,
                phase: .rest,
                round: 2,
                rounds: 4,
                phaseEndOffset: 300,
                headlineName: nil
            ),
            at: now,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(plannedRest.status, .idle)
        XCTAssertNotNil(plannedRest.phaseSummary)
        XCTAssertEqual(plannedRest.title, "Pomodoro · planned rest")
        XCTAssertTrue(FlintGlanceWidgetView.isTitlePrivacySensitive(for: plannedRest))

        // Degraded, pass, suspended, enforcing, armed models -> all privacy-sensitive.
        for protection in [FlintGlanceInput.Protection.pass, .suspended, .degraded, .enforcing, .armed] {
            let model = FlintGlancePresentation(
                makeInput(protection: protection),
                at: now,
                calendar: nyCalendar,
                locale: enUS
            )
            XCTAssertTrue(
                FlintGlanceWidgetView.isTitlePrivacySensitive(for: model),
                "Expected model for \(protection) to be privacy-sensitive"
            )
        }
    }

    func testH2_WidgetSourceGuardsPrivacySensitiveOnHistoryNoteCountdownAndTitle() throws {
        let widgetURL = iosRootURL().appendingPathComponent("GlanceShared/FlintGlanceWidgetView.swift")
        let code = stripLineComments(try String(contentsOf: widgetURL, encoding: .utf8))

        // Title sensitivity uses model-aware overload (capturing .idle + planned rest).
        XCTAssertTrue(code.contains("Self.isTitlePrivacySensitive(for: model)"))
        XCTAssertFalse(code.contains("Self.isTitlePrivacySensitive(model.status)"))

        // historyNote must carry .privacySensitive().
        XCTAssertTrue(
            code.contains("Text(note).font(.caption2).lineLimit(2).privacySensitive()"),
            "historyNote must be marked .privacySensitive()"
        )

        // Whole countdown HStack ("to check") must carry .privacySensitive() and scaling.
        XCTAssertTrue(code.contains("Text(\"to check\").font(.caption2)"))
        let countdownBlock = code.components(separatedBy: "if let end = model.countdownEnd {").last ?? ""
        XCTAssertTrue(countdownBlock.contains(".privacySensitive()"))
        XCTAssertTrue(countdownBlock.contains(".lineLimit(1)"))
        XCTAssertTrue(countdownBlock.contains(".minimumScaleFactor(0.8)"))

        // Redacted branches exist so locked widgets collapse visually to generic copy.
        XCTAssertTrue(code.contains("if isPrivacyRedacted"))
    }

    // MARK: - M-1: Widget Spoken Properties & Static Home VoiceOver

    func testM1_GlanceSpokenPropertiesAndWidgetLabelsHaveZeroMiddleDotsOrAbbreviations() {
        // 1. Pomodoro planned rest + <1m history.
        let plannedRest = FlintGlancePresentation(
            makeInput(
                protection: .idle,
                phase: .rest,
                round: 1,
                rounds: 4,
                phaseEndOffset: 300,
                headlineName: nil,
                nextName: nil,
                historyAvailability: .value,
                historySeconds: 30,
                historyInProgress: false
            ),
            at: now,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(plannedRest.title, "Pomodoro · planned rest")
        XCTAssertEqual(plannedRest.spokenTitle, "Pomodoro, planned rest")
        XCTAssertFalse(plannedRest.spokenTitle.contains("·"))
        XCTAssertEqual(plannedRest.historyValue, "<1m")
        XCTAssertEqual(plannedRest.spokenHistoryValue, "under 1 minute")
        XCTAssertNotNil(plannedRest.spokenPhaseSummary)
        XCTAssertFalse(plannedRest.spokenPhaseSummary?.contains("·") == true)

        for family in [WidgetFamily.accessoryCircular, .accessoryInline, .accessoryRectangular] {
            let label = FlintGlanceWidgetView.accessoryAccessibilityLabel(
                for: plannedRest,
                family: family,
                privacyRedacted: false,
                calendar: nyCalendar,
                locale: enUS
            )
            XCTAssertTrue(label.contains("Pomodoro, planned rest"), "Family \(family) must speak spokenTitle")
            XCTAssertFalse(label.contains("·"), "Family \(family) must never speak literal middle dot: \(label)")
            XCTAssertFalse(label.contains("<1m"), "Family \(family) must never speak raw <1m: \(label)")
            XCTAssertEqual(
                FlintGlanceWidgetView.accessoryAccessibilityLabel(
                    for: plannedRest,
                    family: family,
                    privacyRedacted: true,
                    calendar: nyCalendar,
                    locale: enUS
                ),
                FlintGlanceWidgetView.redactedAccessibilityLabel
            )
        }

        // 2. Active Pomodoro focus + 1h 25m in-progress history + check-in boundary before planned end.
        let activeFocus = FlintGlancePresentation(
            makeInput(
                protection: .enforcing,
                validOffset: 600,
                endOffset: 1_800,
                phase: .focus,
                round: 2,
                rounds: 4,
                phaseEndOffset: 1_200,
                headlineName: "Deep study",
                headlineTier: "Harder",
                nextName: "Work",
                historyAvailability: .value,
                historySeconds: 5_100, // 1h 25m
                historyInProgress: true
            ),
            at: now,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(activeFocus.causeSummary, "Deep study · Harder")
        XCTAssertEqual(activeFocus.spokenCauseSummary, "Deep study, Harder")
        XCTAssertEqual(activeFocus.phaseSummary, "Focus · round 2 of 4")
        XCTAssertEqual(activeFocus.spokenPhaseSummary, "Focus, round 2 of 4")
        XCTAssertEqual(activeFocus.historyNote, "In progress · as of update")
        XCTAssertEqual(activeFocus.spokenHistoryNote, "In progress, as of update")
        XCTAssertEqual(activeFocus.historyValue, "1h 25m · in progress at update")
        XCTAssertEqual(activeFocus.spokenHistoryValue, "1 hour 25 minutes, in progress at update")

        let homeLabel = FlintGlanceWidgetView.homeAccessibilityLabel(
            for: activeFocus,
            privacyRedacted: false,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertTrue(homeLabel.contains("Flint. Enforcing at last check."))
        XCTAssertTrue(homeLabel.contains("Focus, round 2 of 4."))
        XCTAssertTrue(homeLabel.contains("Deep study, Harder."))
        XCTAssertTrue(homeLabel.contains("Check in by "))
        XCTAssertTrue(homeLabel.contains("Ends at "))
        XCTAssertTrue(homeLabel.contains("Next, Work,"))
        XCTAssertTrue(homeLabel.contains("Focused today: 1 hour 25 minutes, in progress at update."))
        XCTAssertTrue(homeLabel.contains("Checked at "))
        XCTAssertFalse(homeLabel.contains("·"), "Home VoiceOver label must never contain literal middle dot: \(homeLabel)")
        XCTAssertFalse(homeLabel.contains("1h 25m"), "Home VoiceOver label must never contain raw 1h 25m: \(homeLabel)")
        XCTAssertFalse(homeLabel.contains("FLINT"), "Home VoiceOver label must not shout all-caps FLINT: \(homeLabel)")

        // Redacted Home widget always collapses to generic label.
        XCTAssertEqual(
            FlintGlanceWidgetView.homeAccessibilityLabel(
                for: activeFocus,
                privacyRedacted: true,
                calendar: nyCalendar,
                locale: enUS
            ),
            FlintGlanceWidgetView.redactedAccessibilityLabel
        )
        XCTAssertEqual(
            FlintGlanceWidgetView.homeAccessibility(for: activeFocus, privacyRedacted: false),
            .ignoreChildren(label: FlintGlanceWidgetView.homeAccessibilityLabel(for: activeFocus, privacyRedacted: false))
        )

        // Degraded history note is preserved in Home VoiceOver without middle dots.
        let degradedHistory = FlintGlancePresentation(
            makeInput(historyAvailability: .degraded, historySeconds: 30, historyInProgress: false),
            at: now,
            calendar: nyCalendar,
            locale: enUS
        )
        let degradedHomeLabel = FlintGlanceWidgetView.homeAccessibilityLabel(
            for: degradedHistory,
            privacyRedacted: false,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertTrue(degradedHomeLabel.contains("Focused today: under 1 minute."))
        XCTAssertTrue(degradedHomeLabel.contains("Some history couldn't be read."))
        XCTAssertFalse(degradedHomeLabel.contains("<1m"))
        XCTAssertFalse(degradedHomeLabel.contains("·"))
    }

    func testM1_M3_WidgetSourceRemovesCombineChildrenAndAppliesCompactScaling() throws {
        let widgetURL = iosRootURL().appendingPathComponent("GlanceShared/FlintGlanceWidgetView.swift")
        let code = stripLineComments(try String(contentsOf: widgetURL, encoding: .utf8))

        XCTAssertFalse(code.contains("combineChildren"), "Home widget must not use .combineChildren")
        XCTAssertFalse(code.contains(".accessibilityElement(children: .combine)"))
        XCTAssertTrue(code.contains(".accessibilityElement(children: .ignore)"))
        XCTAssertTrue(code.contains("Self.homeAccessibilityLabel(for: model, privacyRedacted: isPrivacyRedacted)"))

        // M-3: systemSmall stacks "Focused today" vertically above historyValue and scales cleanly.
        XCTAssertTrue(code.contains("VStack(alignment: .leading, spacing: 1)"))
        XCTAssertGreaterThanOrEqual(
            code.components(separatedBy: ".minimumScaleFactor(0.8)").count - 1,
            6,
            "Header, accessoryRectangular history, countdown, and systemSmall rows must apply minimumScaleFactor(0.8)"
        )

        // Layout measurement smoke check for compact widgets with long history and planned rest.
        let longHistoryEntry = FlintGlanceEntry(date: now, input: makeInput(historySeconds: 5_100, historyInProgress: true))
        let restEntry = FlintGlanceEntry(
            date: now,
            input: makeInput(protection: .idle, phase: .rest, round: 1, rounds: 4, phaseEndOffset: 300, headlineName: nil)
        )
        for entry in [longHistoryEntry, restEntry] {
            for (family, size) in [
                (WidgetFamily.systemSmall, CGSize(width: 158, height: 158)),
                (.systemMedium, CGSize(width: 338, height: 158)),
                (.accessoryRectangular, CGSize(width: 168, height: 72)),
                (.accessoryInline, CGSize(width: 220, height: 28)),
                (.accessoryCircular, CGSize(width: 60, height: 60)),
            ] {
                let normalSize = measure(
                    FlintGlanceWidgetView(entry: entry, familyOverride: family),
                    width: size.width,
                    height: size.height
                )
                let redactedSize = measure(
                    FlintGlanceWidgetView(entry: entry, familyOverride: family).redacted(reason: .privacy),
                    width: size.width,
                    height: size.height
                )
                XCTAssertGreaterThan(normalSize.width, 0)
                XCTAssertGreaterThan(normalSize.height, 0)
                XCTAssertGreaterThan(redactedSize.width, 0)
                XCTAssertGreaterThan(redactedSize.height, 0)
            }
        }
    }

    // MARK: - M-2 & L-1: Dynamic Island Expanded Bottom VoiceOver & Zero Raw FlintBrand.ember

    func testM2_DynamicIslandExpandedBottomSpokenLabelsHaveZeroMiddleDotsAcrossAllModes() {
        guard #available(iOS 16.1, *) else { return }
        let start = now
        let phaseEnd = now.addingTimeInterval(300)
        let sessionEnd = now.addingTimeInterval(1_800)

        let states: [(String, FlintFocusActivityAttributes.ContentState, String)] = [
            (
                "focus",
                .init(cause: "Deep study", tier: "Harder", startedAt: start, endsAt: sessionEnd, staleAt: sessionEnd, needsCheck: false, mode: .focus),
                "Planned end "
            ),
            (
                "ordinaryBreak",
                .init(cause: "5-min break", tier: "Easy", startedAt: start, endsAt: sessionEnd, staleAt: phaseEnd, needsCheck: false, mode: .ordinaryBreak, windowEndsAt: phaseEnd),
                "Break ends "
            ),
            (
                "emergencyRecovery",
                .init(cause: "Emergency Pass", tier: "Recovery", startedAt: start, endsAt: sessionEnd, staleAt: sessionEnd, needsCheck: false, mode: .emergencyRecovery, windowEndsAt: sessionEnd),
                "Resumes around "
            ),
            (
                "plannedRestWithEnd",
                .init(cause: "Deep study", tier: "Harder", startedAt: start, endsAt: sessionEnd, staleAt: phaseEnd, needsCheck: false, phase: .rest, phaseEndsAt: phaseEnd, mode: .plannedRest),
                "Planned rest, focus resumes "
            ),
            (
                "plannedRestNoEnd",
                .init(cause: "Deep study", tier: "Harder", startedAt: start, endsAt: sessionEnd, staleAt: sessionEnd, needsCheck: false, phase: .rest, phaseEndsAt: nil, mode: .plannedRest),
                "Pomodoro planned rest. Open Flint."
            ),
        ]

        for (name, state, expectedPrefix) in states {
            let active = state.expandedBottomAccessibilityLabel(
                stale: false, privacyRedacted: false, calendar: nyCalendar, locale: enUS
            )
            XCTAssertTrue(active.hasPrefix(expectedPrefix), "\(name): got \(active)")
            XCTAssertTrue(active.hasSuffix("Open Flint."), "\(name): got \(active)")
            XCTAssertFalse(active.contains("·"), "\(name): literal middle dot in \(active)")

            XCTAssertEqual(
                state.expandedBottomAccessibilityLabel(stale: true, privacyRedacted: false, calendar: nyCalendar, locale: enUS),
                "Open Flint",
                "\(name) stale"
            )
            XCTAssertEqual(
                state.expandedBottomAccessibilityLabel(stale: false, privacyRedacted: true, calendar: nyCalendar, locale: enUS),
                "Open Flint",
                "\(name) redacted"
            )
        }
    }

    func testL1_M2_LiveActivitySourceHasZeroRawFlintBrandEmberAndNoCombineBottom() throws {
        let liveURL = iosRootURL().appendingPathComponent("Extensions/FlintWidgetsExtension/FlintFocusLiveActivity.swift")
        let code = stripLineComments(try String(contentsOf: liveURL, encoding: .utf8))

        let rawEmberMatches = code
            .components(separatedBy: "FlintBrand.ember")
            .dropFirst()
            .filter { !$0.hasPrefix("Text") }
        XCTAssertTrue(
            rawEmberMatches.isEmpty,
            "FlintFocusLiveActivity.swift must have 0 raw FlintBrand.ember foregrounds (use FlintBrand.emberText)"
        )
        XCTAssertTrue(code.contains("FlintBrand.emberText"))
        XCTAssertFalse(
            code.contains(".accessibilityElement(children: .combine)"),
            "FlintFocusLiveActivity.swift must not use .accessibilityElement(children: .combine)"
        )
        XCTAssertTrue(code.contains("state.expandedBottomAccessibilityLabel("))
    }

    // MARK: - L-2, L-3, L-4: Focus Filter Subtitle, Duration Range & Spoken Arrows

    #if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
    func testL2_FocusFilterSubtitleUsesNaturalProseWithoutMiddleDotsOrMinAbbreviations() {
        let cases: [(FocusFilterBreakLevel, Int, String)] = [
            (.easy, 0, "Easy, while the Focus is on"),
            (.easy, 1, "Easy, 1 minute"),
            (.easy, 45, "Easy, 45 minutes"),
            (.harder, 1, "Harder, 1 minute, ending needs a wait"),
            (.harder, 60, "Harder, 60 minutes, ending needs a wait"),
            (.hardcore, 30, "Hardcore, 30 minutes, runs until the set end"),
            (.harder, 0, "Harder to stop needs a set length — set Minutes, or this won’t start"),
            (.hardcore, 0, "Hardcore needs a set length — set Minutes, or this won’t start"),
            (.easy, -5, "Minutes can’t be negative — set 0 or more"),
            (.hardcore, 1_440, "Minutes can’t exceed \(FlintShortcutsRunner.maxSessionMinutes) — choose a shorter length"),
        ]

        for (level, minutes, expected) in cases {
            let filter = FlintFocusFilter()
            filter.strictness = level
            filter.minutes = minutes
            let subtitle = filter.subtitleText
            XCTAssertEqual(subtitle, expected)
            XCTAssertFalse(subtitle.contains("·"), "Focus Filter subtitle must not contain literal middle dot: \(subtitle)")
            XCTAssertFalse(subtitle.contains(" min "), "Focus Filter subtitle must not abbreviate minutes: \(subtitle)")
            XCTAssertFalse(subtitle.hasSuffix(" min"), "Focus Filter subtitle must not abbreviate minutes: \(subtitle)")
            XCTAssertNotNil(filter.displayRepresentation.subtitle)
        }
    }

    func testL3_FocusFilterDurationRangeMatchesShortcutsMaximum() {
        XCTAssertEqual(FocusFilterView.durationRange, 15...1425)
        XCTAssertLessThanOrEqual(
            FocusFilterView.durationRange.upperBound,
            FlintShortcutsRunner.maxSessionMinutes,
            "Focus Filter duration picker max must not exceed FlintShortcutsRunner.maxSessionMinutes (1439)"
        )
        XCTAssertGreaterThan(
            FocusFilterView.durationRange.upperBound + 15,
            FlintShortcutsRunner.maxSessionMinutes,
            "Focus Filter duration picker upper bound must be the largest 15-minute step <= maxSessionMinutes"
        )
        let draft = RuleNumberDraft(original: 60, range: FocusFilterView.durationRange, step: 15)
        XCTAssertTrue(draft.accepts(FocusFilterView.durationRange.lowerBound))
        XCTAssertTrue(
            draft.accepts(FocusFilterView.durationRange.upperBound),
            "RuleNumberDraft must accept FocusFilterView.durationRange.upperBound as a valid 15-minute step"
        )
        XCTAssertFalse(draft.accepts(1435))
        XCTAssertFalse(draft.accepts(1440))
    }
    #endif

    func testL4_FocusFilterAccessibilityLabelsHaveZeroLiteralArrows() throws {
        let dummyGroup = FlintAppGroup(id: "g-1", name: "Work", selection: .init())
        let groupFooters: [String] = [
            FocusFilterView.groupFooterAccessibilityLabel(appGroupID: "g-1", savedGroups: [dummyGroup]),
            FocusFilterView.groupFooterAccessibilityLabel(appGroupID: nil, savedGroups: [dummyGroup]),
            FocusFilterView.groupFooterAccessibilityLabel(appGroupID: "missing", savedGroups: [dummyGroup]),
            FocusFilterView.groupFooterAccessibilityLabel(appGroupID: nil, savedGroups: []),
            FocusFilterView.groupFooterAccessibilityLabel(appGroupID: "g-1", savedGroups: nil),
        ]
        for label in groupFooters {
            XCTAssertFalse(label.contains("→"), "groupFooterAccessibilityLabel must not contain literal arrow: \(label)")
            XCTAssertFalse(label.contains("->"), "groupFooterAccessibilityLabel must not contain ASCII arrow: \(label)")
        }
        XCTAssertTrue(
            FocusFilterView.groupFooterAccessibilityLabel(appGroupID: "g-1", savedGroups: [dummyGroup])
                .contains("Settings, then Focus.")
        )

        XCTAssertFalse(FocusFilterView.setupStepsAccessibilityLabel.contains("→"))
        XCTAssertTrue(FocusFilterView.setupStepsAccessibilityLabel.contains("Open Settings, then Focus"))

        XCTAssertFalse(FocusFilterView.setupFooterAccessibilityLabel.contains("→"))
        XCTAssertTrue(FocusFilterView.setupFooterAccessibilityLabel.contains("Settings, then Focus."))

        // Static source guard: FocusFilterView wires all 3 overrides and removes 15...1440.
        let viewURL = iosRootURL().appendingPathComponent("Flint/Features/FocusFilter/FocusFilterView.swift")
        let code = stripLineComments(try String(contentsOf: viewURL, encoding: .utf8))
        XCTAssertFalse(code.contains("15...1440"), "FocusFilterView must not allow 1440 minutes")
        XCTAssertTrue(code.contains("range: Self.durationRange"))
        XCTAssertTrue(code.contains(".accessibilityLabel(Self.groupFooterAccessibilityLabel("))
        XCTAssertTrue(code.contains(".accessibilityLabel(Self.setupStepsAccessibilityLabel)"))
        XCTAssertTrue(code.contains(".accessibilityLabel(Self.setupFooterAccessibilityLabel)"))
    }
}
