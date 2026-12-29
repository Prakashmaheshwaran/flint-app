import XCTest
import SwiftUI
import UIKit
import WidgetKit
@testable import FlintCore
@testable import Flint

/// Regression tests for Wave 6 #3 (Apple `FamilyActivityPicker` Freeze Tip & Allow-List Essentials
/// Guardrail: `W6-3-U01..U02`) and Polish Batch 3G (`3G-U01..U04`).
@MainActor
final class FlintWave6PickerGuidanceAndPolish3GTests: XCTestCase {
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

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
    }

    // MARK: - W6-3-U01: Allow-List Essentials Guardrail Predicate

    func testW63U01ShowsEssentialsGuardrailOnlyForOneOrTwoAllowedApps() {
        XCTAssertTrue(FlintAllowListGuidance.showsEssentialsGuardrail(allowListMode: true, allowedAppCount: 1))
        XCTAssertTrue(FlintAllowListGuidance.showsEssentialsGuardrail(allowListMode: true, allowedAppCount: 2))

        for count in [-1, 0, 3, 4, 10] {
            XCTAssertFalse(
                FlintAllowListGuidance.showsEssentialsGuardrail(allowListMode: true, allowedAppCount: count),
                "Guardrail must stay hidden for allowListMode=true, count=\(count)"
            )
        }
        for count in [-1, 0, 1, 2, 3, 10] {
            XCTAssertFalse(
                FlintAllowListGuidance.showsEssentialsGuardrail(allowListMode: false, allowedAppCount: count),
                "Guardrail must stay hidden in Block List mode for count=\(count)"
            )
        }
    }

    // MARK: - W6-3-U02: Picker Freeze Tip & Allow-List Essentials Copy, IDs & AX5 Layout

    func testW63U02GuidanceCopyIdentifiersAnd375ptAX5Layout() {
        XCTAssertEqual(
            FlintPickerGuidance.freezeTipText,
            "If Apple’s picker freezes while searching, close and reopen it or browse categories."
        )
        XCTAssertEqual(FlintPickerGuidance.freezeTipIdentifier, "picker.freezeTip")

        XCTAssertEqual(
            FlintAllowListGuidance.essentialsGuardrailText,
            "Double-check that essentials like Phone or Messages are selected — everything else is blocked."
        )
        XCTAssertEqual(FlintAllowListGuidance.essentialsGuardrailIdentifier, "allowList.essentialsGuardrail")

        let forbidden = ["·", "FamilyControls", "FamilyActivityPicker", "ApplicationToken", "bundle"]
        for copy in [FlintPickerGuidance.freezeTipText, FlintAllowListGuidance.essentialsGuardrailText] {
            XCTAssertFalse(copy.isEmpty)
            for token in forbidden {
                XCTAssertFalse(copy.contains(token), "Unexpected token '\(token)' in: \(copy)")
            }
        }

        // Verify both shared guidance views wrap cleanly within 375pt at Default and AX5.
        let tipLarge = measure(PickerFreezeTip(), width: 343, size: .large)
        let tipAX5 = measure(PickerFreezeTip(), width: 343, size: .accessibility5)
        XCTAssertLessThanOrEqual(tipLarge.width, 343.5)
        XCTAssertLessThanOrEqual(tipAX5.width, 343.5)
        XCTAssertGreaterThan(tipAX5.height, tipLarge.height)

        let guardrailLarge = measure(AllowListEssentialsGuardrail(), width: 343, size: .large)
        let guardrailAX5 = measure(AllowListEssentialsGuardrail(), width: 343, size: .accessibility5)
        XCTAssertLessThanOrEqual(guardrailLarge.width, 343.5)
        XCTAssertLessThanOrEqual(guardrailAX5.width, 343.5)
        XCTAssertGreaterThan(guardrailAX5.height, guardrailLarge.height)
    }

    // MARK: - 3G-U01: TodayView Status Pill Dot Token (Light & Dark Dynamic Resolution)

    func test3GU01TodayProtectionPillDotResolvesToEmberTextInLightAndDark() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let report = FlintArmingHealth.DomainReport(
            enabled: 2,
            attempted: 2,
            armed: 2,
            failures: [],
            updatedAt: now,
            observedActivities: ["a", "b"]
        )
        let health = FlintArmingHealth(domains: ["schedules": report])
        let observation = FlintProtectionObservation(
            observedAt: now,
            trigger: .foreground,
            domains: health.domains
        )

        let setupNeeded = TodayView.protectionPill(
            authorized: false,
            enabledNames: ["a"],
            health: health,
            observation: observation,
            at: now
        )
        let oneEnabled = TodayView.protectionPill(
            authorized: true,
            enabledNames: ["a"],
            health: health,
            observation: observation,
            at: now
        )
        let twoEnabled = TodayView.protectionPill(
            authorized: true,
            enabledNames: ["a", "b"],
            health: health,
            observation: observation,
            at: now
        )

        XCTAssertEqual(setupNeeded.text, "Setup needed")
        XCTAssertEqual(oneEnabled.text, "1 schedule enabled")
        XCTAssertEqual(twoEnabled.text, "2 schedules enabled")

        let dots = [
            try XCTUnwrap(setupNeeded.dot),
            try XCTUnwrap(oneEnabled.dot),
            try XCTUnwrap(twoEnabled.dot),
        ]

        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let expected = UIColor(FlintBrand.emberText).resolvedColor(with: traits)
            for dot in dots {
                XCTAssertEqual(
                    UIColor(dot).resolvedColor(with: traits),
                    expected,
                    "Expected TodayView.protectionPill dot to resolve to FlintBrand.emberText in \(style)"
                )
            }
        }

        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let rawEmberLight = UIColor(FlintBrand.ember).resolvedColor(with: lightTraits)
        let groundLight = UIColor(FlintBrand.ground).resolvedColor(with: lightTraits)
        let cardLight = UIColor(FlintBrand.card).resolvedColor(with: lightTraits)
        for dot in dots {
            let resolved = UIColor(dot).resolvedColor(with: lightTraits)
            XCTAssertNotEqual(resolved, rawEmberLight, "Must not use raw FlintBrand.ember in Light mode")
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(resolved, groundLight), 3.0)
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(resolved, cardLight), 3.0)
        }
    }

    // MARK: - 3G-U02: Glance Widget Visual Overnight/DST End Time & systemMedium AX5

    func test3GU02GlanceVisualEndTextMatchesEndTimeFormattingAcrossSameDayOvernightAndDST() throws {
        func presentation(checkedAt: Date?, plannedEnd: Date?) -> FlintGlancePresentation {
            let ref = checkedAt ?? nyDate(year: 2026, month: 12, day: 28, hour: 12, minute: 0)
            let session: FlintGlanceInput.Session? = plannedEnd.map { end in
                FlintGlanceInput.Session(
                    id: "sess-glance",
                    cause: .manual,
                    tier: "Hardcore",
                    isArmed: true,
                    startedAt: ref.addingTimeInterval(-300),
                    endsAt: end,
                    name: "Deep Work"
                )
            }
            let input = FlintGlanceInput(
                protection: plannedEnd == nil ? .idle : .enforcing,
                checkedAt: checkedAt,
                validUntil: plannedEnd ?? ref.addingTimeInterval(3600),
                session: session,
                protectionEndsAt: plannedEnd,
                next: nil,
                history: .init(availability: .value, seconds: 12 * 3600 + 45 * 60, inProgress: false, readAt: ref)
            )
            return FlintGlancePresentation(input, at: ref, calendar: nyCalendar, locale: enUS)
        }

        // Same-day same-offset: "Ends 5:00 PM"
        let sameDayRef = nyDate(year: 2026, month: 12, day: 28, hour: 14, minute: 0)
        let sameDayEnd = nyDate(year: 2026, month: 12, day: 28, hour: 17, minute: 0)
        let sameDayModel = presentation(checkedAt: sameDayRef, plannedEnd: sameDayEnd)
        let sameDayText = normalizeSpaces(try XCTUnwrap(FlintGlanceWidgetView.visualEndText(
            for: sameDayModel, now: sameDayRef, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        )))
        XCTAssertEqual(sameDayText, "Ends 5:00 PM")
        XCTAssertFalse(sameDayText.contains("·"))
        XCTAssertFalse(sameDayText.localizedCaseInsensitiveContains("tomorrow"))

        // Overnight: Mon Dec 28 23:57 -> Tue Dec 29 00:02 EST -> "Ends Tue, 12:02 AM"
        let overnightRef = nyDate(year: 2026, month: 12, day: 28, hour: 23, minute: 57)
        let overnightEnd = overnightRef.addingTimeInterval(5 * 60)
        let overnightModel = presentation(checkedAt: overnightRef, plannedEnd: overnightEnd)
        let overnightText = normalizeSpaces(try XCTUnwrap(FlintGlanceWidgetView.visualEndText(
            for: overnightModel, now: overnightRef, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        )))
        XCTAssertEqual(overnightText, "Ends Tue, 12:02 AM")
        XCTAssertFalse(overnightText.contains("·"))
        XCTAssertFalse(overnightText.localizedCaseInsensitiveContains("tomorrow"))

        // Fall-back DST: Sun Nov 1 01:57 EDT -> 01:02 EST -> "Ends 1:02 AM EST"
        let fallBackRef = Date(timeIntervalSince1970: 1_793_512_620)
        let fallBackEnd = fallBackRef.addingTimeInterval(5 * 60)
        let fallBackModel = presentation(checkedAt: fallBackRef, plannedEnd: fallBackEnd)
        let fallBackText = normalizeSpaces(try XCTUnwrap(FlintGlanceWidgetView.visualEndText(
            for: fallBackModel, now: fallBackRef, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        )))
        XCTAssertEqual(fallBackText, "Ends 1:02 AM EST")
        XCTAssertFalse(fallBackText.contains("·"))
        XCTAssertFalse(fallBackText.localizedCaseInsensitiveContains("tomorrow"))

        // Spring-forward DST: Sun Mar 8 01:57 EST -> 03:02 EDT -> "Ends 3:02 AM EDT"
        let springRef = nyDate(year: 2026, month: 3, day: 8, hour: 1, minute: 57)
        let springEnd = springRef.addingTimeInterval(5 * 60)
        let springModel = presentation(checkedAt: springRef, plannedEnd: springEnd)
        let springText = normalizeSpaces(try XCTUnwrap(FlintGlanceWidgetView.visualEndText(
            for: springModel, now: springRef, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        )))
        XCTAssertEqual(springText, "Ends 3:02 AM EDT")

        // Overnight + fall-back DST: Sat Oct 31 23:30 EDT -> Sun Nov 1 01:02 EST -> "Ends Sun, 1:02 AM EST"
        let bothRef = nyDate(year: 2026, month: 10, day: 31, hour: 23, minute: 30)
        let bothEnd = Date(timeIntervalSince1970: 1_793_512_920)
        let bothModel = presentation(checkedAt: bothRef, plannedEnd: bothEnd)
        let bothText = normalizeSpaces(try XCTUnwrap(FlintGlanceWidgetView.visualEndText(
            for: bothModel, now: bothRef, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        )))
        XCTAssertEqual(bothText, "Ends Sun, 1:02 AM EST")

        // Nil plannedEnd returns nil.
        let idleModel = presentation(checkedAt: sameDayRef, plannedEnd: nil)
        XCTAssertNil(FlintGlanceWidgetView.visualEndText(
            for: idleModel, now: sameDayRef, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))

        // Nil checkedAt fails closed in FlintGlancePresentation (`.unavailable`, `plannedEnd == nil`).
        let fallbackInput = FlintGlanceInput(
            protection: .enforcing,
            checkedAt: nil,
            validUntil: overnightEnd,
            session: FlintGlanceInput.Session(
                id: "sess-nil-checked",
                cause: .manual,
                tier: "Easy",
                isArmed: true,
                startedAt: overnightRef,
                endsAt: overnightEnd,
                name: "Focus"
            ),
            protectionEndsAt: overnightEnd,
            next: nil,
            history: .init(availability: .unavailable, seconds: nil, inProgress: false, readAt: overnightRef)
        )
        let fallbackModel = FlintGlancePresentation(fallbackInput, at: overnightRef, calendar: nyCalendar, locale: enUS)
        XCTAssertEqual(fallbackModel.status, .unavailable)
        XCTAssertNil(fallbackModel.plannedEnd)
        XCTAssertNil(FlintGlanceWidgetView.visualEndText(
            for: fallbackModel, now: overnightRef, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        ))

        // Direct coverage of the defensive `checkedAt ?? now` fallback on the pure helper overload.
        let directFallbackText = normalizeSpaces(try XCTUnwrap(FlintGlanceWidgetView.visualEndText(
            plannedEnd: overnightEnd,
            checkedAt: nil,
            now: overnightRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        )))
        XCTAssertEqual(directFallbackText, "Ends Tue, 12:02 AM")
        XCTAssertNil(FlintGlanceWidgetView.visualEndText(
            plannedEnd: nil,
            checkedAt: nil,
            now: overnightRef,
            calendar: nyCalendar,
            timeZone: nyZone,
            locale: enUS
        ))
    }

    func testRELB6F2GlanceSmallHeaderAndMediumHistoryDisplayPreserveVoiceOverAndPrivacy() throws {
        // Dedicated full-width end-time row applies only to systemSmall; systemMedium keeps the single-row HStack.
        XCTAssertTrue(FlintGlanceWidgetView.placesEndTextBelowHeader(for: .systemSmall))
        XCTAssertFalse(FlintGlanceWidgetView.placesEndTextBelowHeader(for: .systemMedium))
        XCTAssertFalse(FlintGlanceWidgetView.placesEndTextBelowHeader(for: .accessoryInline))
        XCTAssertFalse(FlintGlanceWidgetView.placesEndTextBelowHeader(for: .accessoryCircular))
        XCTAssertFalse(FlintGlanceWidgetView.placesEndTextBelowHeader(for: .accessoryRectangular))

        // W63-N2 overnight + fall-back DST fixture with 12h 45m in-progress history.
        let checkedAt = nyDate(year: 2026, month: 10, day: 31, hour: 23, minute: 30)
        let plannedEnd = Date(timeIntervalSince1970: 1_793_512_920) // Sun Nov 1 01:02 AM EST
        let nextStart = nyDate(year: 2026, month: 11, day: 1, hour: 20, minute: 30)
        let inProgressInput = FlintGlanceInput(
            protection: .enforcing,
            checkedAt: checkedAt,
            validUntil: checkedAt.addingTimeInterval(3600),
            session: FlintGlanceInput.Session(
                id: "sess-w63-n2",
                cause: .manual,
                tier: "Hardcore",
                isArmed: true,
                startedAt: checkedAt.addingTimeInterval(-600),
                endsAt: plannedEnd,
                name: "Night Wind-Down"
            ),
            protectionEndsAt: plannedEnd,
            next: FlintGlanceInput.Occurrence(
                startsAt: nextStart,
                endsAt: nextStart.addingTimeInterval(3600),
                name: "Night Wind-Down"
            ),
            history: .init(availability: .value, seconds: 12 * 3600 + 45 * 60, inProgress: true, readAt: checkedAt)
        )
        let inProgressModel = FlintGlancePresentation(inProgressInput, at: checkedAt, calendar: nyCalendar, locale: enUS)

        // systemMedium omits the redundant " · in progress at update" suffix when historyNote already shows it.
        XCTAssertEqual(inProgressModel.historyValue, "12h 45m · in progress at update")
        XCTAssertEqual(inProgressModel.historyNote, "In progress · as of update")
        XCTAssertEqual(FlintGlanceWidgetView.mediumHistoryDisplayValue(for: inProgressModel), "12h 45m")

        // visualEndText, Home VoiceOver label, and privacy redaction remain completely unchanged.
        let endText = normalizeSpaces(try XCTUnwrap(FlintGlanceWidgetView.visualEndText(
            for: inProgressModel, now: checkedAt, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        )))
        XCTAssertEqual(endText, "Ends Sun, 1:02 AM EST")
        let homeLabel = FlintGlanceWidgetView.homeAccessibilityLabel(
            for: inProgressModel, privacyRedacted: false, calendar: nyCalendar, timeZone: nyZone, locale: enUS
        )
        XCTAssertTrue(homeLabel.contains("Focused today: 12 hours 45 minutes, in progress at update."))
        XCTAssertFalse(homeLabel.contains("·"))
        XCTAssertEqual(
            FlintGlanceWidgetView.homeAccessibilityLabel(
                for: inProgressModel, privacyRedacted: true, calendar: nyCalendar, timeZone: nyZone, locale: enUS
            ),
            FlintGlanceWidgetView.redactedAccessibilityLabel
        )

        // Degraded + in-progress keeps full historyValue because historyNote is "Some history couldn't be read".
        let degradedInProgress = FlintGlancePresentation(
            inProgressInput.replacingHistory(.init(
                availability: .degraded, seconds: 12 * 3600 + 45 * 60, inProgress: true, readAt: checkedAt
            )),
            at: checkedAt,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(degradedInProgress.historyNote, "Some history couldn't be read")
        XCTAssertEqual(
            FlintGlanceWidgetView.mediumHistoryDisplayValue(for: degradedInProgress),
            "12h 45m · in progress at update"
        )

        // Same-day stale + in-progress keeps "12h 45m · as of update" verbatim because historyNote is "Open Flint to refresh".
        let sameDayCheckedAt = nyDate(year: 2026, month: 10, day: 31, hour: 12, minute: 0)
        let sameDayEnd = sameDayCheckedAt.addingTimeInterval(7_200)
        let sameDayInput = FlintGlanceInput(
            protection: .enforcing,
            checkedAt: sameDayCheckedAt,
            validUntil: sameDayCheckedAt.addingTimeInterval(1_800),
            session: FlintGlanceInput.Session(
                id: "sess-w63-n2-sameday",
                cause: .manual,
                tier: "Hardcore",
                isArmed: true,
                startedAt: sameDayCheckedAt.addingTimeInterval(-600),
                endsAt: sameDayEnd,
                name: "Deep Work"
            ),
            protectionEndsAt: sameDayEnd,
            next: nil,
            history: .init(availability: .value, seconds: 12 * 3600 + 45 * 60, inProgress: true, readAt: sameDayCheckedAt)
        )
        let staleInProgress = FlintGlancePresentation(
            sameDayInput,
            at: sameDayCheckedAt.addingTimeInterval(3_600),
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(staleInProgress.status, .stale)
        XCTAssertEqual(staleInProgress.historyNote, "Open Flint to refresh")
        XCTAssertEqual(
            FlintGlanceWidgetView.mediumHistoryDisplayValue(for: staleInProgress),
            "12h 45m · as of update"
        )

        // Crossing midnight from 23:30 to 00:30 rolls over to the next calendar day -> "Unavailable".
        let nextDayRollover = FlintGlancePresentation(
            inProgressInput,
            at: checkedAt.addingTimeInterval(3_600),
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(nextDayRollover.historyNote, "Open Flint to refresh")
        XCTAssertEqual(
            FlintGlanceWidgetView.mediumHistoryDisplayValue(for: nextDayRollover),
            "Unavailable"
        )

        // Completed, empty, and unavailable values pass through unchanged.
        let completed = FlintGlancePresentation(
            inProgressInput.replacingHistory(.init(
                availability: .value, seconds: 12 * 3600 + 45 * 60, inProgress: false, readAt: checkedAt
            )),
            at: checkedAt,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertNil(completed.historyNote)
        XCTAssertEqual(FlintGlanceWidgetView.mediumHistoryDisplayValue(for: completed), "12h 45m")

        let empty = FlintGlancePresentation(
            inProgressInput.replacingHistory(.init(
                availability: .empty, seconds: 0, inProgress: false, readAt: checkedAt
            )),
            at: checkedAt,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(FlintGlanceWidgetView.mediumHistoryDisplayValue(for: empty), "No sessions yet")

        let unavailable = FlintGlancePresentation(
            inProgressInput.replacingHistory(.init(
                availability: .unavailable, seconds: nil, inProgress: false, readAt: checkedAt
            )),
            at: checkedAt,
            calendar: nyCalendar,
            locale: enUS
        )
        XCTAssertEqual(FlintGlanceWidgetView.mediumHistoryDisplayValue(for: unavailable), "Unavailable")

        // Both systemSmall (158x158) and systemMedium (338x158) host cleanly in normal and privacy-redacted modes.
        let entry = FlintGlanceEntry(date: checkedAt, input: inProgressInput)
        for (family, size) in [
            (WidgetFamily.systemSmall, CGSize(width: 158, height: 158)),
            (WidgetFamily.systemMedium, CGSize(width: 338, height: 158)),
        ] {
            let normalHost = UIHostingController(rootView: FlintGlanceWidgetView(entry: entry, familyOverride: family))
            normalHost.view.frame = CGRect(origin: .zero, size: size)
            normalHost.view.setNeedsLayout()
            normalHost.view.layoutIfNeeded()
            let normalFit = normalHost.sizeThatFits(in: size)
            XCTAssertGreaterThan(normalFit.width, 0)
            XCTAssertGreaterThan(normalFit.height, 0)

            let redactedHost = UIHostingController(
                rootView: FlintGlanceWidgetView(entry: entry, familyOverride: family).redacted(reason: .privacy)
            )
            redactedHost.view.frame = CGRect(origin: .zero, size: size)
            redactedHost.view.setNeedsLayout()
            redactedHost.view.layoutIfNeeded()
            let redactedFit = redactedHost.sizeThatFits(in: size)
            XCTAssertGreaterThan(redactedFit.width, 0)
            XCTAssertGreaterThan(redactedFit.height, 0)
        }
    }

    // MARK: - 3G-U03: Emergency Pass Confirmation Dialogs Strip Middle Dot & Preserve Redaction

    func test3GU03EmergencyPassConfirmationMessagesStripMiddleDotAndPreserveRedaction() {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let sessionEnd = now.addingTimeInterval(1800)
        let ruleEnd = now.addingTimeInterval(3600)
        let resumeAt = now.addingTimeInterval(3600)
        let nextPassAt = now.addingTimeInterval(7 * 86_400)
        let clock = FlintClock(now: { now }, monotonic: { 100 }, bootSessionID: { "boot-3g" }, calendar: { .current })

        let session = FlintActiveSession(
            name: "Private Therapy Notes",
            startedAt: now,
            endsAt: sessionEnd,
            breakLevel: .hardcore,
            monitorName: "session-3g",
            monotonicStart: 100,
            bootSessionID: "boot-3g"
        )
        let rule = FlintPassCommitment(
            id: "schedule:secret",
            name: "Secret Evening Block",
            kind: .schedule,
            naturalStart: now.addingTimeInterval(-60),
            naturalEnd: ruleEnd,
            storeName: "flint.store",
            activityName: "flint.rule.secret",
            tier: .harder
        )
        let scope = FlintPassScope(revision: "rev-3g", sessions: [session], rules: [rule], stores: ["flint.store"])
        let preview = FlintPassPreview(
            scope: scope,
            resumeAt: resumeAt,
            nextPassAt: nextPassAt,
            issuedAt: FlintLedgerInstant(wall: now, monotonic: 100, bootID: "boot-3g")
        )

        // Normal (non-redacted) accessible confirmation dialog
        let normalAccessible = EmergencyPassDisclosure.accessibleConfirmationMessage(
            preview: preview, redacted: false, clock: clock
        )
        XCTAssertFalse(normalAccessible.contains("·"))
        XCTAssertTrue(normalAccessible.contains("Private Therapy Notes"))
        XCTAssertTrue(normalAccessible.contains("Secret Evening Block, ends \(FlintEmergencyPassStatus.dateText(ruleEnd))"))
        XCTAssertTrue(normalAccessible.contains("Resume estimate: \(FlintEmergencyPassStatus.dateText(resumeAt))"))
        XCTAssertTrue(normalAccessible.contains("Next pass estimate: \(FlintEmergencyPassStatus.dateText(nextPassAt))"))

        // Redacted (PIN-route) accessible confirmation dialog
        let redactedAccessible = EmergencyPassDisclosure.accessibleConfirmationMessage(
            preview: preview, redacted: true, clock: clock
        )
        XCTAssertFalse(redactedAccessible.contains("·"))
        XCTAssertFalse(redactedAccessible.contains("Private Therapy Notes"))
        XCTAssertFalse(redactedAccessible.contains("Secret Evening Block"))
        XCTAssertTrue(redactedAccessible.contains("Hardcore, \(FlintEmergencyPassStatus.dateText(sessionEnd))"))
        XCTAssertTrue(redactedAccessible.contains("Harder, ends \(FlintEmergencyPassStatus.dateText(ruleEnd))"))
        XCTAssertTrue(redactedAccessible.contains("Resume estimate: \(FlintEmergencyPassStatus.dateText(resumeAt))"))
        XCTAssertTrue(redactedAccessible.contains("Next pass estimate: \(FlintEmergencyPassStatus.dateText(nextPassAt))"))

        // Nil preview fallback
        XCTAssertEqual(
            EmergencyPassDisclosure.accessibleConfirmationMessage(preview: nil, redacted: false, clock: clock),
            "Refresh the recovery scope first."
        )

        // Normal disable confirmation dialog
        let normalDisable = EmergencyPassDisclosure.disableConfirmationMessage(
            scope: scope, redacted: false, clock: clock
        )
        XCTAssertFalse(normalDisable.contains("·"))
        XCTAssertTrue(normalDisable.contains("Secret Evening Block, ends \(FlintEmergencyPassStatus.dateText(ruleEnd))"))
        XCTAssertTrue(normalDisable.contains("These templates will be disabled. Usage counters are kept."))

        // Redacted (PIN-route) disable confirmation dialog
        let redactedDisable = EmergencyPassDisclosure.disableConfirmationMessage(
            scope: scope, redacted: true, clock: clock
        )
        XCTAssertFalse(redactedDisable.contains("·"))
        XCTAssertFalse(redactedDisable.contains("Secret Evening Block"))
        XCTAssertTrue(redactedDisable.contains("Harder, ends \(FlintEmergencyPassStatus.dateText(ruleEnd))"))
        XCTAssertTrue(redactedDisable.contains("These templates will be disabled. Usage counters are kept."))
    }

    // MARK: - 3G-U04: Daily Focus Target Menu Natural Spoken Option Titles

    func test3GU04DailyTargetMenuUsesSpokenTitlesWhileTriggerKeepsCompactPickerTitle() {
        for option in FocusDailyTarget.allCases {
            let menuTitle = FocusHistorySection.dailyTargetMenuItemTitle(for: option)
            let words = menuTitle.split(separator: " ")
            XCTAssertEqual(menuTitle, option.spokenTitle)
            XCTAssertFalse(menuTitle.contains("·"))
            XCTAssertFalse(words.contains("hr"), "Abbreviation 'hr' found in menu item: \(menuTitle)")
            XCTAssertFalse(words.contains("min"), "Abbreviation 'min' found in menu item: \(menuTitle)")

            let triggerTitle = FocusHistorySection.dailyTargetTriggerTitle(for: option)
            XCTAssertEqual(triggerTitle, "Daily target: \(option.pickerTitle)")
        }

        XCTAssertEqual(FocusHistorySection.dailyTargetMenuItemTitle(for: .off), "Off")
        XCTAssertEqual(FocusHistorySection.dailyTargetMenuItemTitle(for: .minutes30), "30 minutes")
        XCTAssertEqual(FocusHistorySection.dailyTargetMenuItemTitle(for: .hour1), "1 hour")
        XCTAssertEqual(FocusHistorySection.dailyTargetMenuItemTitle(for: .hours2), "2 hours")
        XCTAssertEqual(FocusHistorySection.dailyTargetTriggerTitle(for: .minutes30), "Daily target: 30 min")
        XCTAssertEqual(FocusHistorySection.dailyTargetTriggerTitle(for: .hour1), "Daily target: 1 hr")
    }

    // MARK: - Helpers

    private static func contrastRatio(_ lhs: UIColor, _ rhs: UIColor) -> Double {
        let l1 = relativeLuminance(lhs)
        let l2 = relativeLuminance(rhs)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func relativeLuminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linearize(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }
}
