import XCTest
import SwiftUI
import FamilyControls
@testable import FlintCore
@testable import Flint

/// Regression tests for Wave 6 #1 (Plain-Language Screen Time Auth Errors & Help Troubleshooting)
/// and Hardening Batch 3E (Entry/Secondary `A11Y-E01..E08` & Final-Surfaces `A11Y-F01..F06`).
@MainActor
final class FlintWave6AuthAndA11yTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_206_800)

    // MARK: - W6-1-U01: FamilyControlsError plain-language mapping

    func testW61U01EveryFamilyControlsErrorMapsToPlainLanguageWithoutRawCodes() {
        var cases: [FamilyControlsError] = [
            .authorizationCanceled,
            .authorizationConflict,
            .restricted,
            .invalidAccountType,
            .unavailable,
            .authenticationMethodUnavailable,
            .networkError,
            .invalidArgument,
        ]
        if #available(iOS 26.4, *) {
            cases.append(.unauthorized)
        }

        let forbiddenSubstrings = ["FamilyControls", "NSCocoaErrorDomain", "error "]
        for fcError in cases {
            let text = AuthorizationErrorCopy.message(for: fcError)
            XCTAssertFalse(text.isEmpty, "Expected plain-language message for \(fcError)")
            for forbidden in forbiddenSubstrings {
                XCTAssertFalse(text.contains(forbidden), "Raw substring '\(forbidden)' leaked in: \(text)")
            }
        }

        XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.authorizationConflict).contains("Another app already controls Screen Time"))
        XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.restricted).contains("Content & Privacy Restrictions"))
        XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.invalidAccountType).contains("Apple Account"))
        XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.unavailable).contains("isn’t available right now"))
        XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.authenticationMethodUnavailable).contains("passcode, Face ID, or Touch ID"))
        XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.networkError).contains("Check your connection"))
        XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.invalidArgument).contains("couldn’t start the permission request"))
        if #available(iOS 26.4, *) {
            XCTAssertTrue(AuthorizationErrorCopy.message(for: FamilyControlsError.unauthorized).contains("Apps with Screen Time Access"))
        }

        let generic = NSError(domain: "NSCocoaErrorDomain", code: 4097, userInfo: [
            NSLocalizedDescriptionKey: "The operation couldn’t be completed. (FamilyControls.FamilyControlsError error 5.)"
        ])
        let fallback = AuthorizationErrorCopy.message(for: generic)
        XCTAssertEqual(fallback, AuthorizationErrorCopy.fallbackMessage)
        for forbidden in forbiddenSubstrings {
            XCTAssertFalse(fallback.contains(forbidden))
        }
    }

    // MARK: - W6-1-U02: Silent cancel, denied precedence, and mapped error delivery

    func testW61U02CancellationStaysSilentDeniedTakesPrecedenceAndConflictMapsCleanly() async {
        let canceledModel = AuthorizationModel(readStatus: { .notDetermined }, request: {
            throw FamilyControlsError.authorizationCanceled
        })
        await canceledModel.requestAuthorization()
        XCTAssertNil(canceledModel.lastError)

        let taskCanceledModel = AuthorizationModel(readStatus: { .notDetermined }, request: {
            throw CancellationError()
        })
        await taskCanceledModel.requestAuthorization()
        XCTAssertNil(taskCanceledModel.lastError)

        var deniedStatus = AuthorizationStatus.notDetermined
        let deniedModel = AuthorizationModel(readStatus: { deniedStatus }, request: {
            deniedStatus = .denied
            throw FamilyControlsError.authorizationConflict
        })
        await deniedModel.requestAuthorization()
        XCTAssertEqual(deniedModel.status, .denied)
        XCTAssertNil(deniedModel.lastError)

        let conflictModel = AuthorizationModel(readStatus: { .notDetermined }, request: {
            throw FamilyControlsError.authorizationConflict
        })
        await conflictModel.requestAuthorization()
        XCTAssertEqual(
            conflictModel.lastError,
            AuthorizationErrorCopy.message(for: FamilyControlsError.authorizationConflict)
        )
    }

    // MARK: - W6-1-U03: Deduplicated HelpTroubleshootingChecklist

    func testW61U03HelpTroubleshootingChecklistHasThreeDeduplicatedItems() {
        XCTAssertEqual(HelpTroubleshootingChecklist.toggleTitle, "Troubleshooting Screen Time")
        XCTAssertEqual(HelpTroubleshootingChecklist.items.count, 3)

        let hardeningIDs = Set(HelpHardeningChecklist.items.map(\.id))
        let hardeningTitles = Set(HelpHardeningChecklist.items.map(\.title))
        for item in HelpTroubleshootingChecklist.items {
            XCTAssertFalse(item.id.isEmpty)
            XCTAssertFalse(item.title.isEmpty)
            XCTAssertFalse(item.detail.isEmpty)
            XCTAssertFalse(hardeningIDs.contains(item.id))
            XCTAssertFalse(hardeningTitles.contains(item.title))
            XCTAssertNotEqual(item.detail, HelpView.websitesDisclosureCopy)
        }
    }

    // MARK: - A11Y-E01 & A11Y-E02: Sleep spoken helpers and save message

    func testA11YE01AndE02SleepSpokenHelpersStripMiddleDotAndSaveMessageOmitsRevision() {
        let english = Locale(identifier: "en_US")
        let schedule = FlintSchedule(startHour: 22, startMinute: 30, endHour: 7, endMinute: 0)

        for level in [FlintSleepAssistLevel.off, .windDown, .fullAssist] {
            for tier: BreakLevel? in [nil, .easy, .harder, .hardcore] {
                let spoken = SleepPresentation.spokenAssistSummary(level, tier: tier)
                XCTAssertFalse(spoken.contains("·"), "Unexpected middle dot in \(spoken)")
            }
        }
        XCTAssertEqual(SleepPresentation.spokenAssistSummary(.fullAssist, tier: .hardcore), "Full Assist, Hardcore")
        XCTAssertEqual(SleepPresentation.spokenSavedRuleTitle(name: "Sleep Mode", tier: .harder), "Sleep Mode, Harder")
        XCTAssertEqual(SleepPresentation.spokenAllowedGroupPickerLabel(name: "Essentials", appCount: 1), "Essentials, 1 app")
        XCTAssertEqual(SleepPresentation.spokenAllowedGroupPickerLabel(name: "Essentials", appCount: 3), "Essentials, 3 apps")

        let offSummary = SleepModeView.spokenSummaryLine(
            enabled: false,
            schedule: schedule,
            sleepAssist: .fullAssist,
            nightBreakLevel: .hardcore,
            allowedAppCount: 2,
            locale: english
        )
        XCTAssertEqual(offSummary, "Off")

        let activeSummary = SleepModeView.spokenSummaryLine(
            enabled: true,
            schedule: schedule,
            sleepAssist: .fullAssist,
            nightBreakLevel: .harder,
            allowedAppCount: 2,
            locale: english
        )
        XCTAssertFalse(activeSummary.contains("·"))
        XCTAssertTrue(activeSummary.contains("Full Assist, Harder"))
        XCTAssertTrue(activeSummary.contains("2 apps stay open"))

        XCTAssertEqual(SleepModeViewModel.savedConfirmationMessage, "Sleep settings saved.")
        XCTAssertFalse(SleepModeViewModel.savedConfirmationMessage.contains("Revision"))
    }

    // MARK: - A11Y-E03, A11Y-E04, A11Y-E08: WebRestrictionsView outcomes, styles, and saving cue

    func testA11YE03E04E08WebRestrictionsOutcomesAnnouncementsAndStyles() {
        let outcomes: [FlintWebRestrictionEditor.Outcome] = [
            .saved,
            .protected(until: now.addingTimeInterval(3600)),
            .protected(until: nil),
            .waiting(seconds: 45),
            .confirmationRequired,
            .busy,
            .unavailable,
            .invalid("Invalid domain list."),
            .deletionBlocked(blockers: [], nextOpportunity: nil, hasOpenEnded: false),
        ]

        for outcome in outcomes {
            let msg = WebRestrictionsView.message(for: outcome)
            XCTAssertFalse(msg.isEmpty)
            let style = WebRestrictionsView.statusStyle(for: outcome)
            XCTAssertFalse(style.symbol.isEmpty)

            if case .deletionBlocked = outcome {
                XCTAssertNil(WebRestrictionsView.announcement(for: outcome), "deletionBlocked presents a sheet and should not double-announce")
            } else {
                XCTAssertEqual(WebRestrictionsView.announcement(for: outcome), msg)
            }
        }
        XCTAssertNil(WebRestrictionsView.announcement(for: nil))
        XCTAssertEqual(WebRestrictionsView.statusStyle(for: .saved).symbol, "checkmark.circle")
        XCTAssertEqual(WebRestrictionsView.statusStyle(for: .waiting(seconds: 10)).symbol, "clock")
        XCTAssertEqual(WebRestrictionsView.statusStyle(for: .confirmationRequired).symbol, "clock")
        XCTAssertEqual(WebRestrictionsView.statusStyle(for: .unavailable).symbol, "exclamationmark.triangle")
        XCTAssertEqual(WebRestrictionsView.savingBannerText, "Saving website rules…")
    }

    // MARK: - A11Y-E05, A11Y-E06, A11Y-E07: Onboarding, AuthorizationControls, HelpStatusLine

    func testA11YE05E06E07EntryAndHelpSpokenCopy() {
        XCTAssertEqual(OnboardingPresentation.welcomeFooterAccessibilityLabel, "Open source, built in the open")
        XCTAssertFalse(OnboardingPresentation.welcomeFooterAccessibilityLabel.contains("·"))

        XCTAssertFalse(AuthorizationControls.settingsUnavailableMessage.isEmpty)
        XCTAssertTrue(AuthorizationControls.settingsUnavailableMessage.contains("Settings"))

        let adjusted = HelpStatusLine.adjustedNextAccessibilityLabel(for: now)
        XCTAssertFalse(adjusted.contains("·"))
        XCTAssertTrue(adjusted.contains("adjusted after restart or clock change"))
    }

    // MARK: - A11Y-F01: AppDetailPresentation.Row.accessibilitySummary

    func testA11YF01AppDetailRowAccessibilitySummaryStripsMiddleDot() throws {
        let inactiveCause = FlintProtectionStatusSnapshot.Cause(
            id: "schedule.work",
            kind: .recurringSchedule,
            displayName: "Work",
            tier: .harder,
            end: now.addingTimeInterval(3600),
            enforcing: false
        )
        let presentation = AppDetailPresentation(.init(
            state: .notProtected,
            causes: [inactiveCause],
            openCount: nil,
            openCap: nil,
            coverageUncertain: false,
            ordinaryBreakEnd: nil
        ))
        let row = try XCTUnwrap(presentation.rows.first)
        XCTAssertFalse(row.accessibilitySummary.contains("·"))
        XCTAssertTrue(row.accessibilitySummary.contains("Work, Schedule, Harder, Active, not blocking right now, ends "))
    }

    // MARK: - A11Y-F02: BlockedStatusPresentation spoken row & entry subtitle

    func testA11YF02BlockedStatusSpokenRowAndEntrySubtitleContainNoMiddleDot() {
        let end = now.addingTimeInterval(3600)
        let limitCause = FlintProtectionStatusSnapshot.Cause(
            id: "limit.social",
            kind: .timeLimit,
            displayName: "Social",
            tier: .harder,
            end: end,
            enforcing: false
        )
        let allowCause = FlintProtectionStatusSnapshot.Cause(
            id: "session.deep",
            kind: .session,
            displayName: "Deep Focus",
            tier: .hardcore,
            end: end,
            enforcing: true
        )
        let snapshot = FlintProtectionStatusSnapshot(
            observedAt: now,
            validUntil: end,
            state: .protected,
            session: nil,
            headline: allowCause,
            causes: [allowCause, limitCause],
            nextOccurrence: nil,
            pass: .init(eligibility: .available),
            degradedReasons: []
        )
        let presentation = BlockedStatusPresentation(.init(
            snapshot: snapshot,
            selectionHints: [
                allowCause.id: .allowList(exceptions: 2),
                limitCause.id: .chosen(items: 4, includesCategories: true),
            ],
            now: now
        ))

        XCTAssertEqual(presentation.rows.count, 2)
        for row in presentation.rows {
            XCTAssertFalse(row.accessibilitySummary.contains("·"), "Found middle dot in: \(row.accessibilitySummary)")
        }
        XCTAssertFalse(presentation.spokenEntrySubtitle.contains("·"))
        XCTAssertEqual(presentation.spokenEntrySubtitle, "2 rules may apply, see overlaps and end times")

        let allowOnlySnapshot = FlintProtectionStatusSnapshot(
            observedAt: now,
            validUntil: end,
            state: .protected,
            session: nil,
            headline: allowCause,
            causes: [allowCause],
            nextOccurrence: nil,
            pass: .init(eligibility: .available),
            degradedReasons: []
        )
        let allowOnly = BlockedStatusPresentation(.init(
            snapshot: allowOnlySnapshot,
            selectionHints: [allowCause.id: .allowList(exceptions: 1)],
            now: now
        ))
        XCTAssertEqual(allowOnly.spokenEntrySubtitle, "An allow list is active, see what it covers")
        XCTAssertFalse(allowOnly.spokenEntrySubtitle.contains("·"))

        let singleBlock = BlockedStatusPresentation(.init(
            snapshot: allowOnlySnapshot,
            selectionHints: [allowCause.id: .chosen(items: 3, includesCategories: false)],
            now: now
        ))
        XCTAssertEqual(singleBlock.spokenEntrySubtitle, "1 rule is active, see end time and scope")
        XCTAssertFalse(singleBlock.spokenEntrySubtitle.contains("·"))
    }

    // MARK: - A11Y-F04: StartFocusSheet levelBadge AX5 corner radius

    func testA11YF04StartFocusLevelBadgeAdaptsCornerRadiusForAccessibilitySizes() {
        XCTAssertEqual(StartFocusSheet.levelBadgeCornerRadius(accessibilitySize: false), 999)
        XCTAssertEqual(StartFocusSheet.levelBadgeCornerRadius(accessibilitySize: true), 12)
    }

    // MARK: - A11Y-F05: FlintSessionHealthPresentation duration formatting

    func testA11YF05SessionHealthFormatsSingularPluralAndLongDurations() {
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 0), "0 seconds")
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 1), "1 second")
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 42), "42 seconds")
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 60), "1 minute")
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 90), "1 minute, 30 seconds")
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 3600), "1 hour")
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 3660), "1 hour, 1 minute")
        XCTAssertEqual(FlintSessionHealthPresentation.formatDuration(seconds: 7200), "2 hours")

        let oneSecondHealth = FlintSessionHealth(lastTimeAnomaly: .init(
            kind: .prematureEnd,
            seconds: 1,
            sessionID: "s-1",
            detectedAt: now
        ))
        let oneSecondMessages = FlintSessionHealthPresentation.messages(health: oneSecondHealth, report: nil)
        XCTAssertTrue(oneSecondMessages.first?.contains("(1 second)") == true)
        XCTAssertFalse(oneSecondMessages.first?.contains("1 seconds") == true)

        let oneHourHealth = FlintSessionHealth(lastTimeAnomaly: .init(
            kind: .wallAhead,
            seconds: 3600,
            sessionID: "s-2",
            detectedAt: now
        ))
        let oneHourMessages = FlintSessionHealthPresentation.messages(health: oneHourHealth, report: nil)
        XCTAssertTrue(oneHourMessages.first?.contains("(1 hour)") == true)
    }

    // MARK: - A11Y-F06: TotalActivityContent spoken header

    func testA11YF06TotalActivityHeaderSpokenLabelContainsNoMiddleDot() {
        XCTAssertEqual(TotalActivityContent.headerAccessibilityLabel(isWeek: true), "Screen Time, last 7 days")
        XCTAssertFalse(TotalActivityContent.headerAccessibilityLabel(isWeek: true).contains("·"))
        XCTAssertEqual(TotalActivityContent.headerAccessibilityLabel(isWeek: false), "Screen Time today")
    }
}
