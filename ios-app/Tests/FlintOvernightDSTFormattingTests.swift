import Foundation
import XCTest
@testable import Flint
@testable import FlintCore

/// Deterministic regression tests for Hardening Batch 3C Part 2B (`D4`, `A11Y-L2`, Wave 6 #2):
/// calendar- and DST-aware end-time formatting across host views, Shortcuts/Siri, Glance Live
/// Activities / Dynamic Island / Widgets, `PendingEditDelayCard`, and `QueuedRuleChangeView`.
@MainActor
final class FlintOvernightDSTFormattingTests: XCTestCase {
    private let nyZone = TimeZone(identifier: "America/New_York")!
    private let enUS = Locale(identifier: "en_US")

    private var nyCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = nyZone
        return cal
    }

    private func nyDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int = 0
    ) -> Date {
        let comps = DateComponents(
            calendar: nyCalendar,
            timeZone: nyZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return nyCalendar.date(from: comps)!
    }

    private func normalizeSpaces(_ value: String) -> String {
        value.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    // MARK: - 1. Shared FlintEndTimeFormatting Core Matrix

    func testSameDaySameOffsetUsesCompactClockTimeOnly() {
        let ref = nyDate(year: 2026, month: 12, day: 28, hour: 12, minute: 0)
        let end = nyDate(year: 2026, month: 12, day: 28, hour: 12, minute: 55)

        XCTAssertFalse(FlintEndTimeFormatting.crossesCalendarDay(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone))
        XCTAssertFalse(FlintEndTimeFormatting.crossesDSTOffset(end, relativeTo: ref, timeZone: nyZone))

        let display = normalizeSpaces(FlintEndTimeFormatting.display(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let spoken = normalizeSpaces(FlintEndTimeFormatting.spoken(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(display, "12:55 PM")
        XCTAssertEqual(spoken, "12:55 PM")
        XCTAssertFalse(display.contains("EST"))
        XCTAssertFalse(display.contains("Mon"))
        XCTAssertFalse(display.localizedCaseInsensitiveContains("tomorrow"))
        XCTAssertFalse(spoken.contains("·"))
    }

    func testMidnightCrossingUsesWeekdayAndNeverStaticTomorrow() {
        // Mon Dec 28, 2026 23:57 EST -> Tue Dec 29, 2026 00:02 EST (+5 min).
        let ref = nyDate(year: 2026, month: 12, day: 28, hour: 23, minute: 57)
        let end = ref.addingTimeInterval(5 * 60)

        XCTAssertTrue(FlintEndTimeFormatting.crossesCalendarDay(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone))
        XCTAssertFalse(FlintEndTimeFormatting.crossesDSTOffset(end, relativeTo: ref, timeZone: nyZone))

        let display = normalizeSpaces(FlintEndTimeFormatting.display(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let spoken = normalizeSpaces(FlintEndTimeFormatting.spoken(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(display, "Tue, 12:02 AM")
        XCTAssertEqual(spoken, "Tuesday, 12:02 AM")
        XCTAssertFalse(display.localizedCaseInsensitiveContains("tomorrow"))
        XCTAssertFalse(spoken.localizedCaseInsensitiveContains("tomorrow"))
        XCTAssertFalse(display.contains("·"))
        XCTAssertFalse(spoken.contains("·"))
    }

    func testSpringForwardDSTAppendsAbbreviatedTimeZone() {
        // Sun Mar 8, 2026 01:57 EST -> 03:02 EDT (+5 min).
        let ref = nyDate(year: 2026, month: 3, day: 8, hour: 1, minute: 57)
        let end = ref.addingTimeInterval(5 * 60)

        XCTAssertFalse(FlintEndTimeFormatting.crossesCalendarDay(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone))
        XCTAssertTrue(FlintEndTimeFormatting.crossesDSTOffset(end, relativeTo: ref, timeZone: nyZone))

        let display = normalizeSpaces(FlintEndTimeFormatting.display(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let spoken = normalizeSpaces(FlintEndTimeFormatting.spoken(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(display, "3:02 AM EDT")
        XCTAssertEqual(spoken, "3:02 AM EDT")
        XCTAssertFalse(spoken.contains("·"))
    }

    func testFallBackDSTIncludesESTSoEndNeverLooksInThePast() {
        // Sun Nov 1, 2026 01:57 EDT (UTC-4) -> 01:02 EST (UTC-5), +5 min real time.
        let ref = Date(timeIntervalSince1970: 1_793_512_620) // 2026-11-01T05:57:00Z = 01:57 EDT
        let end = ref.addingTimeInterval(5 * 60)             // 2026-11-01T06:02:00Z = 01:02 EST

        XCTAssertEqual(nyZone.secondsFromGMT(for: ref), -4 * 3600)
        XCTAssertEqual(nyZone.secondsFromGMT(for: end), -5 * 3600)
        XCTAssertFalse(FlintEndTimeFormatting.crossesCalendarDay(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone))
        XCTAssertTrue(FlintEndTimeFormatting.crossesDSTOffset(end, relativeTo: ref, timeZone: nyZone))

        let display = normalizeSpaces(FlintEndTimeFormatting.display(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let spoken = normalizeSpaces(FlintEndTimeFormatting.spoken(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(display, "1:02 AM EST")
        XCTAssertEqual(spoken, "1:02 AM EST")
        XCTAssertTrue(display.contains("EST"))
        XCTAssertTrue(spoken.contains("EST"))
    }

    func testOvernightPlusFallBackDSTIncludesWeekdayAndZone() {
        // Sat Oct 31, 2026 23:30 EDT -> Sun Nov 1, 2026 01:02 EST.
        let ref = nyDate(year: 2026, month: 10, day: 31, hour: 23, minute: 30)
        let end = Date(timeIntervalSince1970: 1_793_512_920) // 2026-11-01T06:02:00Z = 01:02 EST

        let display = normalizeSpaces(FlintEndTimeFormatting.display(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let spoken = normalizeSpaces(FlintEndTimeFormatting.spoken(end, relativeTo: ref, calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(display, "Sun, 1:02 AM EST")
        XCTAssertEqual(spoken, "Sunday, 1:02 AM EST")
        XCTAssertFalse(display.localizedCaseInsensitiveContains("tomorrow"))
        XCTAssertFalse(spoken.contains("·"))
    }

    // MARK: - 2. Host Surfaces: SessionView & TodayView

    func testSessionViewUsesStableLogicalEndAndDisambiguatesOvernightAndDST() {
        let now = nyDate(year: 2026, month: 12, day: 28, hour: 23, minute: 55)
        let logicalEnd = now.addingTimeInterval(60 * 60) // Tue Dec 29, 00:55 EST
        let driftedRawEnd = now.addingTimeInterval(20 * 60) // Stale raw wall endsAt should be superseded by monotonic anchor

        let calendar = nyCalendar
        let clock = FlintClock(
            now: { now },
            monotonic: { 5_000 },
            bootSessionID: { "boot-test" },
            calendar: { calendar }
        )

        let session = FlintActiveSession(
            id: "sess-overnight",
            name: "Night Study",
            startedAt: now,
            endsAt: driftedRawEnd,
            breakLevel: .hardcore,
            monitorName: "flint.session.overnight",
            monotonicStart: 5_000,
            bootSessionID: "boot-test",
            plannedDuration: 3_600
        )

        XCTAssertEqual(SessionView.resolvedEndDate(for: session, clock: clock), logicalEnd)

        let endsVisual = normalizeSpaces(SessionView.endsLine(for: session, clock: clock, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let endsSpoken = normalizeSpaces(SessionView.spokenEndsLine(for: session, clock: clock, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let detailVisual = normalizeSpaces(SessionView.levelDetail(for: session, clock: clock, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let detailSpoken = normalizeSpaces(SessionView.spokenLevelDetail(for: session, clock: clock, calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(endsVisual, "ends Tue, 12:55 AM · 60 min session")
        XCTAssertEqual(endsSpoken, "Ends Tuesday, 12:55 AM, 60-minute session")
        XCTAssertFalse(endsSpoken.contains("·"))
        XCTAssertEqual(detailVisual, "Hardcore runs until Tue, 12:55 AM unless you use Emergency Pass.")
        XCTAssertEqual(detailSpoken, "Hardcore runs until Tuesday, 12:55 AM unless you use Emergency Pass.")
        XCTAssertFalse(detailSpoken.contains("·"))

        // TodayView sessionLine & pausedSessionSubtitle also follow stableLogicalEnd and DST/overnight formatting.
        let todayVisual = normalizeSpaces(TodayView.sessionLine(for: session, clock: clock, restingCount: 2, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let todaySpoken = normalizeSpaces(TodayView.spokenSessionLine(for: session, clock: clock, restingCount: 2, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let pausedVisual = normalizeSpaces(TodayView.pausedSessionSubtitle(for: session, clock: clock, statusSentence: "Screen Time access is off", calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let pausedSpoken = normalizeSpaces(TodayView.spokenPausedSessionSubtitle(for: session, clock: clock, statusSentence: "Screen Time access is off", calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(todayVisual, "Hardcore · Until Tue, 12:55 AM · 2 items")
        XCTAssertEqual(todaySpoken, "Hardcore, Until Tuesday, 12:55 AM, 2 items")
        XCTAssertFalse(todaySpoken.contains("·"))
        XCTAssertEqual(pausedVisual, "Session until Tue, 12:55 AM · screen time access is off")
        XCTAssertEqual(pausedSpoken, "Session until Tuesday, 12:55 AM, screen time access is off")
        XCTAssertFalse(pausedSpoken.contains("·"))
    }

    func testSessionViewAndTodayViewFallBackDSTIncludesEST() {
        let ref = Date(timeIntervalSince1970: 1_793_512_620) // 2026-11-01 01:57 EDT
        let end = ref.addingTimeInterval(5 * 60)             // 2026-11-01 01:02 EST
        let calendar = nyCalendar
        let clock = FlintClock(
            now: { ref },
            monotonic: { 1_000 },
            bootSessionID: { "boot-dst" },
            calendar: { calendar }
        )
        let session = FlintActiveSession(
            id: "sess-dst",
            name: "Late Sprint",
            startedAt: ref,
            endsAt: end,
            breakLevel: .hardcore,
            monitorName: "flint.session.dst",
            monotonicStart: 1_000,
            bootSessionID: "boot-dst",
            plannedDuration: 300
        )

        let endsVisual = normalizeSpaces(SessionView.endsLine(for: session, clock: clock, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let endsSpoken = normalizeSpaces(SessionView.spokenEndsLine(for: session, clock: clock, calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let todayVisual = normalizeSpaces(TodayView.sessionLine(for: session, clock: clock, restingCount: 0, calendar: nyCalendar, timeZone: nyZone, locale: enUS))

        XCTAssertEqual(endsVisual, "ends at 1:02 AM EST · 5 min session")
        XCTAssertEqual(endsSpoken, "Ends at 1:02 AM EST, 5-minute session")
        XCTAssertEqual(todayVisual, "Hardcore · Until 1:02 AM EST")
    }

    // MARK: - 3. Shortcuts: GetFocusStatusIntent Midnight & DST Speech

    #if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
    func testGetFocusStatusIntentOvernightAndDSTSpeechPreservesGenericPrivacy() {
        // Midnight crossing: Mon 23:55 EST -> Tue 00:55 EST
        let midnightRef = nyDate(year: 2026, month: 12, day: 28, hour: 23, minute: 55)
        let midnightEnd = midnightRef.addingTimeInterval(3_600)
        let overnightSession = FlintFocusStatusSnapshot(
            isActive: true,
            strictness: .hardcore,
            endsAt: midnightEnd,
            isOnBreak: false,
            isEmergencyRecovery: false,
            observedAt: midnightRef
        )
        let overnightSpeech = normalizeSpaces(
            overnightSession.spokenDialog(calendar: nyCalendar, timeZone: nyZone, locale: enUS)
        )
        XCTAssertEqual(overnightSpeech, "A Hardcore focus session is running until Tuesday, 12:55 AM.")
        XCTAssertFalse(overnightSpeech.contains("·"))
        XCTAssertFalse(overnightSpeech.localizedCaseInsensitiveContains("tomorrow"))

        // Fall-back DST on a break: Sun Nov 1 01:57 EDT -> 01:02 EST
        let dstRef = Date(timeIntervalSince1970: 1_793_512_620)
        let dstEnd = dstRef.addingTimeInterval(5 * 60)
        let dstBreak = FlintFocusStatusSnapshot(
            isActive: true,
            strictness: .harder,
            endsAt: dstEnd,
            isOnBreak: true,
            isEmergencyRecovery: false,
            observedAt: dstRef
        )
        let dstSpeech = normalizeSpaces(
            dstBreak.spokenDialog(calendar: nyCalendar, timeZone: nyZone, locale: enUS)
        )
        XCTAssertEqual(dstSpeech, "A Harder focus session is on a break. The session runs until 1:02 AM EST.")
        XCTAssertTrue(dstSpeech.contains("EST"))
        XCTAssertFalse(dstSpeech.contains("·"))

        // Spring-forward DST: Sun Mar 8 01:57 EST -> 03:02 EDT
        let springRef = nyDate(year: 2026, month: 3, day: 8, hour: 1, minute: 57)
        let springEnd = springRef.addingTimeInterval(5 * 60)
        let springSnap = FlintFocusStatusSnapshot(
            isActive: true,
            strictness: .easy,
            endsAt: springEnd,
            isOnBreak: false,
            isEmergencyRecovery: false,
            observedAt: springRef
        )
        let springSpeech = normalizeSpaces(
            springSnap.spokenDialog(calendar: nyCalendar, timeZone: nyZone, locale: enUS)
        )
        XCTAssertEqual(springSpeech, "An Easy focus session is running until 3:02 AM EDT.")
    }
    #endif

    // MARK: - 4. Glance Live Activity, Dynamic Island & Widget Surfaces

    func testGlanceLiveActivityOvernightNeverUsesTomorrowAndPreservesRedaction() {
        guard #available(iOS 16.1, *) else { return }
        let start = nyDate(year: 2026, month: 12, day: 28, hour: 23, minute: 57)
        let breakEnd = start.addingTimeInterval(5 * 60) // Tue Dec 29 00:02 EST
        let sessionEnd = start.addingTimeInterval(60 * 60) // Tue Dec 29 00:57 EST

        let state = FlintFocusActivityAttributes.ContentState(
            cause: "5-min break",
            tier: "Easy",
            startedAt: start,
            endsAt: sessionEnd,
            staleAt: breakEnd,
            needsCheck: false,
            mode: .ordinaryBreak,
            windowEndsAt: breakEnd
        )

        let displayEnd = normalizeSpaces(state.formattedDisplayEnd(calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let lockSummary = normalizeSpaces(FlintFocusActivityView.accessibilitySummary(
            state: state, needsCheck: false, privacyRedacted: false,
            calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))
        let centerLabel = normalizeSpaces(state.expandedCenterAccessibilityLabel(
            stale: false, privacyRedacted: false,
            calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))
        let bottomLabel = normalizeSpaces(state.expandedBottomAccessibilityLabel(
            stale: false, privacyRedacted: false,
            calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))

        XCTAssertEqual(displayEnd, "Tue, 12:02 AM")
        XCTAssertFalse(displayEnd.localizedCaseInsensitiveContains("tomorrow"))
        XCTAssertEqual(lockSummary, "Flint 5-minute break, Easy. Break ends Tuesday, 12:02 AM. At zero, open Flint to check.")
        XCTAssertEqual(centerLabel, "Break time left, ends Tuesday, 12:02 AM")
        XCTAssertEqual(bottomLabel, "Break ends Tuesday, 12:02 AM. Open Flint.")
        XCTAssertFalse(lockSummary.contains("·"))
        XCTAssertFalse(centerLabel.contains("·"))
        XCTAssertFalse(bottomLabel.contains("·"))

        // Lock Screen / StandBy privacy redaction remains 100% generic.
        XCTAssertEqual(
            FlintFocusActivityView.accessibilitySummary(
                state: state, needsCheck: false, privacyRedacted: true,
                calendar: nyCalendar, timeZone: nyZone, locale: enUS
            ),
            "Flint. Open Flint to check."
        )
        XCTAssertEqual(
            state.expandedCenterAccessibilityLabel(
                stale: false, privacyRedacted: true,
                calendar: nyCalendar, timeZone: nyZone, locale: enUS
            ),
            "Flint"
        )
        XCTAssertEqual(
            state.expandedBottomAccessibilityLabel(
                stale: false, privacyRedacted: true,
                calendar: nyCalendar, timeZone: nyZone, locale: enUS
            ),
            "Open Flint"
        )
    }

    func testGlanceLiveActivityAndWidgetFallBackDSTIncludesEST() {
        guard #available(iOS 16.1, *) else { return }
        let start = Date(timeIntervalSince1970: 1_793_512_620) // Sun Nov 1 2026 01:57 EDT
        let breakEnd = start.addingTimeInterval(5 * 60)      // Sun Nov 1 2026 01:02 EST
        let sessionEnd = start.addingTimeInterval(60 * 60)   // Sun Nov 1 2026 01:57 EST

        let state = FlintFocusActivityAttributes.ContentState(
            cause: "5-min break",
            tier: "Harder",
            startedAt: start,
            endsAt: sessionEnd,
            staleAt: breakEnd,
            needsCheck: false,
            mode: .ordinaryBreak,
            windowEndsAt: breakEnd
        )

        let displayEnd = normalizeSpaces(state.formattedDisplayEnd(calendar: nyCalendar, timeZone: nyZone, locale: enUS))
        let lockSummary = normalizeSpaces(FlintFocusActivityView.accessibilitySummary(
            state: state, needsCheck: false, privacyRedacted: false,
            calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))
        let centerLabel = normalizeSpaces(state.expandedCenterAccessibilityLabel(
            stale: false, privacyRedacted: false,
            calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))
        let bottomLabel = normalizeSpaces(state.expandedBottomAccessibilityLabel(
            stale: false, privacyRedacted: false,
            calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))

        XCTAssertEqual(displayEnd, "1:02 AM EST")
        XCTAssertEqual(lockSummary, "Flint 5-minute break, Harder. Break ends at 1:02 AM EST. At zero, open Flint to check.")
        XCTAssertEqual(centerLabel, "Break time left, ends at 1:02 AM EST")
        XCTAssertEqual(bottomLabel, "Break ends at 1:02 AM EST. Open Flint.")

        // Widget Pomodoro planned rest crossing fall-back DST.
        let restSession = FlintGlanceInput.Session(
            id: "pomo-dst",
            cause: .pomodoro,
            tier: "Harder",
            isArmed: true,
            startedAt: start.addingTimeInterval(-1500),
            endsAt: sessionEnd,
            name: "Pomodoro",
            phase: .rest,
            round: 1,
            rounds: 4,
            phaseEndsAt: breakEnd
        )
        let input = FlintGlanceInput(
            protection: .idle,
            checkedAt: start,
            validUntil: sessionEnd,
            session: restSession,
            protectionEndsAt: sessionEnd,
            next: nil,
            history: .init(availability: .empty, seconds: nil, inProgress: false, readAt: start)
        )
        let presentation = FlintGlancePresentation(input, at: start, calendar: nyCalendar, locale: enUS)
        let phaseDisplay = normalizeSpaces(presentation.phaseSummary ?? "")
        let phaseSpoken = normalizeSpaces(presentation.spokenPhaseSummary ?? "")

        XCTAssertEqual(phaseDisplay, "Rest · focus resumes 1:02 AM EST")
        XCTAssertEqual(phaseSpoken, "Rest, focus resumes 1:02 AM EST")
        XCTAssertFalse(phaseSpoken.contains("·"))
    }

    // MARK: - 5. A11Y-L2 & Wave 6 #2: PendingEditDelayCard & QueuedRuleChangeView

    func testPendingEditDelayCardDisambiguatesOvernightAndDSTWithZeroMiddleDot() {
        let midnightRef = nyDate(year: 2026, month: 12, day: 28, hour: 23, minute: 50)
        let midnightEnd = nyDate(year: 2026, month: 12, day: 29, hour: 0, minute: 30)
        let instant = FlintLedgerInstant(wall: midnightRef, monotonic: 100, bootID: "boot-ed")
        let pending = FlintPendingEditDelay(
            action: .turnOff,
            baseRevision: 1,
            snapshot: Data("{}".utf8),
            fingerprint: "fp-overnight",
            anchor: FlintEditDelayAnchor(duration: 3_600, remainingSeconds: 0, instant: instant),
            status: .deferredToActiveOccurrence
        )

        let overnightVisual = normalizeSpaces(PendingEditDelayCard.overlapText(
            activeOccurrenceEnd: midnightEnd,
            referenceDate: midnightRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
        let overnightSpoken = normalizeSpaces(PendingEditDelayCard.accessibilitySummary(
            ruleName: "Bedtime",
            pending: pending,
            remainingSeconds: 0,
            activeOccurrenceEnd: midnightEnd,
            referenceDate: midnightRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
        XCTAssertEqual(overnightVisual, "Waiting for active block to end Tue, 12:30 AM.")
        XCTAssertEqual(overnightSpoken, "Edit Delay active. Waiting for active block to end Tuesday, 12:30 AM.")
        XCTAssertFalse(overnightSpoken.contains("·"))

        // Fall-back DST: 01:57 EDT -> 01:02 EST.
        let dstRef = Date(timeIntervalSince1970: 1_793_512_620)
        let dstEnd = dstRef.addingTimeInterval(5 * 60)
        let dstVisual = normalizeSpaces(PendingEditDelayCard.overlapText(
            activeOccurrenceEnd: dstEnd,
            referenceDate: dstRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
        let dstSpoken = normalizeSpaces(PendingEditDelayCard.accessibilitySummary(
            ruleName: "Bedtime",
            pending: pending,
            remainingSeconds: 0,
            activeOccurrenceEnd: dstEnd,
            referenceDate: dstRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
        XCTAssertEqual(dstVisual, "Waiting for active block to end at 1:02 AM EST.")
        XCTAssertEqual(dstSpoken, "Edit Delay active. Waiting for active block to end at 1:02 AM EST.")
        XCTAssertFalse(dstSpoken.contains("·"))
    }

    func testQueuedRuleChangeViewRemovesSpokenMiddleDotAndDisambiguatesDST() throws {
        let dstRef = Date(timeIntervalSince1970: 1_793_512_620) // 01:57 EDT
        let dstEnd = dstRef.addingTimeInterval(5 * 60)         // 01:02 EST
        let snapshot = try JSONSerialization.data(withJSONObject: [
            "name": "Night Socials",
            "breakLevel": "harder",
            "thresholdMinutes": 30
        ])
        let queued = FlintQueuedRuleChange(
            action: .edit,
            baseRevision: 2,
            window: FlintRuleWindow(start: dstRef.addingTimeInterval(-3600), end: dstEnd),
            snapshot: snapshot,
            fingerprint: "fp-dst"
        )

        let display = normalizeSpaces(QueuedRuleChangeView.displaySummary(
            for: queued,
            referenceDate: dstRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
        let spoken = normalizeSpaces(QueuedRuleChangeView.spokenSummary(
            for: queued,
            referenceDate: dstRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))

        XCTAssertTrue(display.contains("1:02 AM EST"))
        XCTAssertEqual(spoken, "Queued: Night Socials, Harder, 30 min/day, after 1:02 AM EST")
        XCTAssertFalse(spoken.contains("·"))

        // Overnight crossing without DST.
        let midnightRef = nyDate(year: 2026, month: 12, day: 28, hour: 23, minute: 55)
        let midnightEnd = nyDate(year: 2026, month: 12, day: 29, hour: 0, minute: 15)
        let turnOff = FlintQueuedRuleChange(
            action: .turnOff,
            baseRevision: 2,
            window: FlintRuleWindow(start: midnightRef.addingTimeInterval(-3600), end: midnightEnd),
            snapshot: nil,
            fingerprint: "fp-off"
        )
        let midnightDisplay = normalizeSpaces(QueuedRuleChangeView.displaySummary(
            for: turnOff,
            referenceDate: midnightRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
        let midnightSpoken = normalizeSpaces(QueuedRuleChangeView.spokenSummary(
            for: turnOff,
            referenceDate: midnightRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
        XCTAssertEqual(midnightDisplay, "Queued: turn off · after Tue, 12:15 AM")
        XCTAssertEqual(midnightSpoken, "Queued: turn off, after Tuesday, 12:15 AM")
        XCTAssertFalse(midnightSpoken.contains("·"))
    }
}
