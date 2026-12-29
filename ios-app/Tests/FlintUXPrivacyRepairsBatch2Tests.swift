import SwiftUI
import UIKit
import WidgetKit
import XCTest
@testable import Flint
@testable import FlintCore

/// Targeted unit & presentation regressions for Core UX, Accessibility & Lock Screen Privacy
/// Repair Batch 2 (Part 1 P1-1..P1-3, P2-1..P2-5; Part 2 P1-1..P1-2, P2-1..P2-5; plus
/// `EmberToggleStyle` disabled dimming and Edit Delay Decision #1 explainer alignment).
@MainActor
final class FlintUXPrivacyRepairsBatch2Tests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    // MARK: - Part 2 P1-1: Lock Screen Widget Privacy & VoiceOver

    func testGlanceWidgetRedactsAccessoryVoiceOverAndMarksSensitiveStates() {
        let input = FlintGlanceInput(
            protection: .pass,
            checkedAt: now.addingTimeInterval(-10),
            validUntil: now.addingTimeInterval(1_800),
            session: nil,
            protectionEndsAt: now.addingTimeInterval(1_800),
            next: .init(startsAt: now.addingTimeInterval(3_600), endsAt: now.addingTimeInterval(5_400), name: "Deep work"),
            history: .init(availability: .value, seconds: 5_400, inProgress: true, readAt: now)
        )
        let passModel = FlintGlancePresentation(input, at: now)
        XCTAssertEqual(passModel.status, .pass)
        XCTAssertTrue(FlintGlanceWidgetView.isTitlePrivacySensitive(.pass))
        XCTAssertTrue(FlintGlanceWidgetView.isTitlePrivacySensitive(.suspended))
        XCTAssertTrue(FlintGlanceWidgetView.isTitlePrivacySensitive(.enforcing))
        XCTAssertTrue(FlintGlanceWidgetView.isTitlePrivacySensitive(.armed))
        XCTAssertTrue(FlintGlanceWidgetView.isTitlePrivacySensitive(.degraded))
        XCTAssertFalse(FlintGlanceWidgetView.isTitlePrivacySensitive(.idle))

        for family in [WidgetFamily.accessoryInline, .accessoryCircular, .accessoryRectangular] {
            let redacted = FlintGlanceWidgetView.accessoryAccessibilityLabel(
                for: passModel,
                family: family,
                privacyRedacted: true
            )
            XCTAssertEqual(redacted, "Flint. Open Flint to check.")
            XCTAssertFalse(redacted.contains("Emergency Pass"))
            XCTAssertFalse(redacted.contains("Focused today"))
        }

        let enforcingInput = FlintGlanceInput(
            protection: .enforcing,
            checkedAt: now.addingTimeInterval(-10),
            validUntil: now.addingTimeInterval(600),
            session: .init(
                id: "s1", cause: .manual, tier: "Harder", isArmed: true,
                startedAt: now.addingTimeInterval(-300), endsAt: now.addingTimeInterval(1_200)
            ),
            protectionEndsAt: now.addingTimeInterval(1_200),
            next: .init(startsAt: now.addingTimeInterval(3_600), endsAt: now.addingTimeInterval(5_400)),
            history: .init(availability: .value, seconds: 2_700, inProgress: true, readAt: now)
        )
        let enforcingModel = FlintGlancePresentation(enforcingInput, at: now)
        let rectLabel = FlintGlanceWidgetView.accessoryAccessibilityLabel(
            for: enforcingModel,
            family: .accessoryRectangular,
            privacyRedacted: false
        )
        XCTAssertTrue(rectLabel.contains("Enforcing at last check"))
        XCTAssertTrue(rectLabel.contains("Focused today:"))
        XCTAssertFalse(rectLabel.contains("·"), "VoiceOver summary should not speak literal middle dots")
    }

    func testGlanceHomeWidgetRedactsVoiceOverWhenPrivacyRedacted() {
        let passInput = FlintGlanceInput(
            protection: .pass,
            checkedAt: now.addingTimeInterval(-10),
            validUntil: now.addingTimeInterval(1_800),
            session: nil,
            protectionEndsAt: now.addingTimeInterval(1_800),
            next: .init(startsAt: now.addingTimeInterval(3_600), endsAt: now.addingTimeInterval(5_400), name: "Deep work"),
            history: .init(availability: .value, seconds: 5_400, inProgress: true, readAt: now)
        )
        let suspendedInput = FlintGlanceInput(
            protection: .suspended,
            checkedAt: now.addingTimeInterval(-10),
            validUntil: now.addingTimeInterval(1_800),
            session: nil,
            protectionEndsAt: nil,
            next: .init(startsAt: now.addingTimeInterval(3_600), endsAt: now.addingTimeInterval(5_400), name: "Deep work"),
            history: .init(availability: .value, seconds: 3_600, inProgress: false, readAt: now)
        )
        let enforcingInput = FlintGlanceInput(
            protection: .enforcing,
            checkedAt: now.addingTimeInterval(-10),
            validUntil: now.addingTimeInterval(600),
            session: .init(
                id: "s1", cause: .manual, tier: "Harder", isArmed: true,
                startedAt: now.addingTimeInterval(-300), endsAt: now.addingTimeInterval(1_200)
            ),
            protectionEndsAt: now.addingTimeInterval(1_200),
            next: .init(startsAt: now.addingTimeInterval(3_600), endsAt: now.addingTimeInterval(5_400), name: "Deep work"),
            history: .init(availability: .value, seconds: 2_700, inProgress: true, readAt: now)
        )

        let passModel = FlintGlancePresentation(passInput, at: now)
        let suspendedModel = FlintGlancePresentation(suspendedInput, at: now)
        let enforcingModel = FlintGlancePresentation(enforcingInput, at: now)
        XCTAssertEqual(passModel.status, .pass)
        XCTAssertNotNil(passModel.plannedEnd)
        XCTAssertEqual(suspendedModel.status, .suspended)
        XCTAssertEqual(enforcingModel.status, .enforcing)

        for model in [passModel, suspendedModel, enforcingModel] {
            let redacted = FlintGlanceWidgetView.homeAccessibility(for: model, privacyRedacted: true)
            XCTAssertEqual(
                redacted,
                .ignoreChildren(label: FlintGlanceWidgetView.redactedAccessibilityLabel)
            )
            if case .ignoreChildren(let label) = redacted {
                XCTAssertEqual(label, "Flint. Open Flint to check.")
                XCTAssertFalse(label.contains("Emergency Pass"))
                XCTAssertFalse(label.contains("suspended"))
                XCTAssertFalse(label.contains("Ends"))
                XCTAssertFalse(label.contains("Focused today"))
            } else {
                XCTFail("Expected home widget to collapse children when privacyRedacted is true")
            }

            XCTAssertEqual(
                FlintGlanceWidgetView.homeAccessibility(for: model, privacyRedacted: false),
                .ignoreChildren(
                    label: FlintGlanceWidgetView.homeAccessibilityLabel(for: model, privacyRedacted: false)
                )
            )
        }

        for family in [WidgetFamily.accessoryInline, .accessoryCircular, .accessoryRectangular] {
            XCTAssertEqual(
                FlintGlanceWidgetView.accessoryAccessibilityLabel(
                    for: suspendedModel,
                    family: family,
                    privacyRedacted: true
                ),
                FlintGlanceWidgetView.redactedAccessibilityLabel
            )
        }

        for input in [passInput, suspendedInput] {
            let entry = FlintGlanceEntry(date: now, input: input)
            for (family, width) in [(WidgetFamily.systemSmall, CGFloat(160)), (.systemMedium, 340), (.accessoryRectangular, 170)] {
                let redactedView = FlintGlanceWidgetView(entry: entry, familyOverride: family)
                    .redacted(reason: .privacy)
                let unredactedView = FlintGlanceWidgetView(entry: entry, familyOverride: family)
                let redactedSize = measure(redactedView, width: width, size: .large)
                let unredactedSize = measure(unredactedView, width: width, size: .large)
                XCTAssertGreaterThan(redactedSize.height, 0)
                XCTAssertGreaterThan(unredactedSize.height, 0)
            }
        }
    }

    // MARK: - Part 2 P1-2: Activity Report AX5, Spoken Durations & Fallback Scaling

    func testActivityReportSpokenDurationAndVoiceOverLabels() {
        XCTAssertEqual(TotalActivityContent.spokenFormat(0), "0 minutes")
        XCTAssertEqual(TotalActivityContent.spokenFormat(30), "under 1 minute")
        XCTAssertEqual(TotalActivityContent.spokenFormat(60), "1 minute")
        XCTAssertEqual(TotalActivityContent.spokenFormat(120), "2 minutes")
        XCTAssertEqual(TotalActivityContent.spokenFormat(3_600), "1 hour")
        XCTAssertEqual(TotalActivityContent.spokenFormat(15_000), "4 hours 10 minutes")
        XCTAssertEqual(TotalActivityContent.spokenFormat(3_660), "1 hour 1 minute")

        let app = ActivitySummary.App(name: "Instagram", duration: 15_000, pickups: 1)
        XCTAssertEqual(
            TotalActivityContent.appRowAccessibilityLabel(app),
            "Instagram, 4 hours 10 minutes, 1 pickup"
        )
        let multiPickup = ActivitySummary.App(name: "News", duration: 45, pickups: 4)
        XCTAssertEqual(
            TotalActivityContent.appRowAccessibilityLabel(multiPickup),
            "News, under 1 minute, 4 pickups"
        )

        let peak = ActivitySummary.Day(start: now, duration: 5_400)
        let peakLabel = TotalActivityContent.peakAccessibilityLabel(for: peak)
        XCTAssertTrue(peakLabel.contains("1 hour 30 minutes"))
        XCTAssertFalse(peakLabel.contains("1h 30m"))

        let ridgeLabel = TotalActivityContent.ridgeAccessibilityLabel(for: [peak])
        XCTAssertTrue(ridgeLabel.contains("1 hour 30 minutes"))
        XCTAssertFalse(ridgeLabel.contains("1h 30m"))
    }

    func testReportFontFallbacksScaleWithDynamicTypeWhilePreservingBaseRatio() {
        let baseDisplay = ReportFont.scaledSize(52, textStyle: .title1, dynamicTypeSize: .large)
        let baseText = ReportFont.scaledSize(11, textStyle: .body, dynamicTypeSize: .large)
        XCTAssertGreaterThan(baseDisplay / baseText, 3)

        let axDisplay = ReportFont.scaledSize(52, textStyle: .title1, dynamicTypeSize: .accessibility5)
        let axText = ReportFont.scaledSize(15, textStyle: .body, dynamicTypeSize: .accessibility5)
        let defaultText = ReportFont.scaledSize(15, textStyle: .body, dynamicTypeSize: .large)
        XCTAssertGreaterThan(axDisplay, baseDisplay)
        XCTAssertGreaterThan(axText, defaultText)
    }

    func testActivityReport7DayAndAppRowsFit375ptAX5() {
        let days = (0..<7).map { offset in
            ActivitySummary.Day(
                start: now.addingTimeInterval(Double(offset) * 86_400),
                duration: Double((offset + 1) * 1_800)
            )
        }
        let summary = ActivitySummary(
            total: 50_400,
            days: days,
            apps: [
                .init(name: "Long Social Media Feed Application", duration: 15_000, pickups: 61),
                .init(name: "News Reader", duration: 45, pickups: 1),
            ]
        )
        let regular = measure(TotalActivityContent(summary: summary), width: 375, size: .large)
        let ax5 = measure(TotalActivityContent(summary: summary), width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(ax5.width, 375.5)
        XCTAssertGreaterThan(ax5.height, regular.height)
    }

    // MARK: - Part 1 P1-1 & foqos#650 P2 Synergy: EmberToggleStyle

    func testEmberToggleStyleDimsDisabledSwitchesConsistently() {
        XCTAssertEqual(EmberToggleStyle.effectiveOpacity(isEnabled: true), 1.0, accuracy: 0.001)
        XCTAssertEqual(EmberToggleStyle.effectiveOpacity(isEnabled: false), 0.45, accuracy: 0.001)

        let enabledRow = Toggle("Restrict app deletion", isOn: .constant(true))
            .toggleStyle(EmberToggleStyle())
        let disabledRow = Toggle("Restrict app deletion", isOn: .constant(true))
            .toggleStyle(EmberToggleStyle())
            .disabled(true)
        let regularSize = measure(enabledRow, width: 335, size: .large)
        let axSize = measure(disabledRow, width: 335, size: .accessibility5)
        XCTAssertGreaterThanOrEqual(regularSize.height, 44)
        XCTAssertGreaterThan(axSize.height, regularSize.height)
        XCTAssertLessThanOrEqual(axSize.width, 335.5)
    }

    // MARK: - Part 1 P1-2 & P2-2: Onboarding & Authorization

    func testOnboardingAndAuthorizationApprovedStateCopy() {
        XCTAssertEqual(OnboardingPresentation.permissionsEyebrow, "Permissions")
        XCTAssertFalse(OnboardingPresentation.permissionsEyebrow.contains("Step 1 of 2"))

        XCTAssertEqual(
            AuthorizationControls.primaryActionTitle(
                isApproved: true, isDenied: false, isRequesting: false, lastError: nil
            ),
            "Continue"
        )
        XCTAssertEqual(
            AuthorizationControls.primaryActionTitle(
                isApproved: false, isDenied: false, isRequesting: false, lastError: nil
            ),
            "Allow Screen Time"
        )
        XCTAssertEqual(
            AuthorizationControls.primaryActionTitle(
                isApproved: false, isDenied: false, isRequesting: true, lastError: nil
            ),
            "Requesting access…"
        )
        XCTAssertEqual(
            AuthorizationControls.primaryActionTitle(
                isApproved: false, isDenied: false, isRequesting: false, lastError: "Timed out"
            ),
            "Retry Screen Time"
        )
        XCTAssertEqual(
            AuthorizationControls.primaryActionTitle(
                isApproved: false, isDenied: true, isRequesting: false, lastError: nil
            ),
            "Open Settings"
        )
    }

    // MARK: - Part 1 P1-3: Settings "App lock" Unavailable State

    func testSettingsAppLockRowDisablesAndGuidesRecoveryWhenUnavailable() {
        XCTAssertTrue(SettingsAppLockRowPresentation.isDisabled(pinStatus: .unavailable))
        XCTAssertFalse(SettingsAppLockRowPresentation.isDisabled(pinStatus: .set))
        XCTAssertFalse(SettingsAppLockRowPresentation.isDisabled(pinStatus: .notSet))

        XCTAssertEqual(
            SettingsAppLockRowPresentation.accessibilityHint(pinStatus: .unavailable),
            "PIN storage is unavailable right now. Recovery remains in Emergency Pass."
        )
        XCTAssertEqual(SettingsAppLockRowPresentation.accessibilityHint(pinStatus: .set), "")
        XCTAssertNotNil(SettingsAppLockRowPresentation.unavailableDetail(pinStatus: .unavailable))
        XCTAssertNil(SettingsAppLockRowPresentation.unavailableDetail(pinStatus: .notSet))
    }

    // MARK: - Part 1 P2-1, P2-4, P2-5: Editor Hints, Limit Spoken Rows & Sleep Save Hint

    func testFlintEditorHeaderAndRuleEditorDisabledHints() {
        XCTAssertEqual(
            FlintEditorHeader.saveAccessibilityHint(canSave: true, disabledHint: "Choose apps first."),
            ""
        )
        XCTAssertEqual(
            FlintEditorHeader.saveAccessibilityHint(canSave: false, disabledHint: "Choose apps first."),
            "Choose apps first."
        )
        XCTAssertEqual(
            FlintEditorHeader.saveAccessibilityHint(canSave: false, disabledHint: nil),
            ""
        )

        XCTAssertEqual(
            ScheduleEditor.saveDisabledHint(
                selectionIssue: .emptySelection,
                allowList: false,
                isOneTime: false,
                oneShotIssue: nil,
                hasStoredDays: true,
                scheduleIssue: nil
            ),
            FlintSelectionIssue.emptySelection.message(for: .blockList)
        )
        XCTAssertEqual(
            ScheduleEditor.saveDisabledHint(
                selectionIssue: nil,
                allowList: false,
                isOneTime: false,
                oneShotIssue: nil,
                hasStoredDays: false,
                scheduleIssue: nil
            ),
            "Choose at least one day to save this schedule."
        )
        XCTAssertEqual(
            ScheduleEditor.saveDisabledHint(
                selectionIssue: nil,
                allowList: false,
                isOneTime: true,
                oneShotIssue: .startInPast,
                hasStoredDays: true,
                scheduleIssue: nil
            ),
            FlintOneShotIssue.startInPast.message
        )

        XCTAssertEqual(
            UsageCooldownEditor.saveDisabledHint(
                editsLocked: true,
                lockBannerMessage: "Edits stay locked until confirmed.",
                selectionIssue: nil,
                cycleValid: true
            ),
            "Edits stay locked until confirmed."
        )
        XCTAssertEqual(
            UsageCooldownEditor.saveDisabledHint(
                editsLocked: false,
                lockBannerMessage: nil,
                selectionIssue: .emptySelection,
                cycleValid: true
            ),
            FlintSelectionIssue.emptySelection.message
        )
        XCTAssertEqual(
            UsageCooldownEditor.saveDisabledHint(
                editsLocked: false,
                lockBannerMessage: nil,
                selectionIssue: nil,
                cycleValid: false
            ),
            "Choose a valid use and block duration before saving."
        )

        XCTAssertEqual(
            SleepModeView.saveDisabledHint(readFailed: true, needsReopen: false),
            "Saved Sleep settings couldn’t be read. Retry loading before saving."
        )
        XCTAssertEqual(
            SleepModeView.saveDisabledHint(readFailed: false, needsReopen: true),
            "Reopen Sleep to review updated settings before saving."
        )
        XCTAssertEqual(SleepModeView.saveDisabledHint(readFailed: false, needsReopen: false), "")
    }

    func testLimitsAndOpenLimitsRowVoiceOverUseNaturalUnits() {
        let limitLabel = LimitsView.rowAccessibilityLabel(
            name: "Social",
            thresholdMinutes: 30,
            breakLevel: .harder,
            requiresTierReview: true,
            statusCaption: "Armed"
        )
        XCTAssertTrue(limitLabel.contains("30 minutes per day"))
        XCTAssertFalse(limitLabel.contains("min/day"))
        XCTAssertTrue(limitLabel.contains("Review migrated tier"))
        XCTAssertTrue(limitLabel.contains("Armed"))

        let oneMinute = LimitsView.rowAccessibilityLabel(
            name: "Quick check",
            thresholdMinutes: 1,
            breakLevel: .easy,
            requiresTierReview: false,
            statusCaption: nil
        )
        XCTAssertTrue(oneMinute.contains("1 minute per day"))

        let openLabel = OpenLimitsView.rowAccessibilityLabel(
            name: "Feeds",
            opensAllowed: 3,
            breakLevel: .hardcore,
            timeZoneID: "America/New_York",
            requiresTierReview: false,
            statusCaption: "Armed"
        )
        XCTAssertTrue(openLabel.contains("3 opens per day"))
        XCTAssertFalse(openLabel.contains("opens/day"))

        let singleOpen = OpenLimitsView.rowAccessibilityLabel(
            name: "Email",
            opensAllowed: 1,
            breakLevel: .easy,
            timeZoneID: "UTC",
            requiresTierReview: false,
            statusCaption: nil
        )
        XCTAssertTrue(singleOpen.contains("1 open per day"))
    }

    // MARK: - Part 2 P2-1: Focus Filter Unavailable Saved Groups

    func testFocusFilterHandlesUnreadableSavedGroupsTruthfully() {
        XCTAssertTrue(FocusFilterView.showsUnavailableSavedGroupTag(appGroupID: "group-1", savedGroups: nil))
        XCTAssertFalse(FocusFilterView.showsUnavailableSavedGroupTag(appGroupID: nil, savedGroups: nil))
        XCTAssertTrue(FocusFilterView.isGroupPickerDisabled(savedGroups: nil))
        XCTAssertFalse(FocusFilterView.isGroupPickerDisabled(savedGroups: []))
        XCTAssertEqual(
            FocusFilterView.groupPickerAccessibilityHint(savedGroups: nil),
            "Unavailable until saved app groups can be read."
        )
        XCTAssertEqual(FocusFilterView.groupPickerAccessibilityHint(savedGroups: []), "")

        let unavailableFooter = FocusFilterView.groupFooter(appGroupID: "group-1", savedGroups: nil)
        XCTAssertEqual(
            unavailableFooter,
            "Your saved default wasn’t changed. Reopen Flint to try loading saved app groups again."
        )
        XCTAssertFalse(unavailableFooter.contains("Save an app group in Start focus"))

        let missingFooter = FocusFilterView.groupFooter(appGroupID: "group-1", savedGroups: [])
        XCTAssertTrue(missingFooter.contains("no longer saved"))

        let emptyFooter = FocusFilterView.groupFooter(appGroupID: nil, savedGroups: [])
        XCTAssertTrue(emptyFooter.contains("Save an app group in Start focus"))
    }

    // MARK: - Part 2 P2-2: Emergency Pass Reduce Motion & Done Label

    func testEmergencyPassReduceMotionHoldAndContextAwareDoneLabel() {
        XCTAssertEqual(EmergencyPassSheetLayout.doneButtonAccessibilityLabel(isRecovering: false, redacted: false), "Keep focusing")
        XCTAssertEqual(EmergencyPassSheetLayout.doneButtonAccessibilityLabel(isRecovering: true, redacted: false), "Done")
        XCTAssertEqual(EmergencyPassSheetLayout.doneButtonAccessibilityLabel(isRecovering: false, redacted: true), "Done")
        XCTAssertEqual(EmergencyPassSheetLayout.doneButtonAccessibilityLabel(isRecovering: true, redacted: true), "Done")

        // Under Reduce Motion, touch-down never snaps the progress bar to 100%; it switches copy and subtle tint.
        XCTAssertEqual(EmergencyPassSheetLayout.holdFillProgress(pressing: true, reduceMotion: true), 0)
        XCTAssertEqual(EmergencyPassSheetLayout.holdFillProgress(pressing: true, reduceMotion: false), 1)
        XCTAssertEqual(EmergencyPassSheetLayout.holdSteadyTintOpacity(holding: true, reduceMotion: true), 0.14, accuracy: 0.001)
        XCTAssertEqual(EmergencyPassSheetLayout.holdSteadyTintOpacity(holding: false, reduceMotion: true), 0, accuracy: 0.001)
        XCTAssertEqual(
            EmergencyPassSheetLayout.holdButtonTitle(holding: true, reduceMotion: true),
            "Keep holding for 2 seconds…"
        )
        XCTAssertEqual(
            EmergencyPassSheetLayout.holdButtonTitle(holding: false, reduceMotion: true),
            "Hold for 2 seconds to use pass"
        )
        XCTAssertEqual(
            EmergencyPassSheetLayout.holdButtonTitle(holding: true, reduceMotion: false),
            "Hold for 2 seconds to use pass"
        )
    }

    // MARK: - Part 2 P2-3: Block Status & Rule Deletion Guard Check-Again Announcements

    func testBlockedStatusAndRuleDeletionGuardRecheckAnnouncements() {
        let unavailable = BlockedStatusPresentation.from(coverage: nil, now: now)
        XCTAssertEqual(
            BlockedStatusSheet.recheckAnnouncement(for: unavailable),
            "Status updated. Can’t check blocks."
        )

        XCTAssertEqual(
            RuleDeletionGuardPresentation.recheckAnnouncement(for: .allowed, recovery: .enforcing),
            "Status updated. Deletion is now allowed."
        )
        XCTAssertEqual(
            RuleDeletionGuardPresentation.recheckAnnouncement(
                for: .blocked(blockers: [], nextOpportunity: nil, hasOpenEnded: false),
                recovery: .enforcing
            ),
            "Status updated. Deletion is still blocked while protection is active."
        )
        XCTAssertEqual(
            RuleDeletionGuardPresentation.recheckAnnouncement(for: .unavailable, recovery: .paused(now.addingTimeInterval(600))),
            "Status updated. Deletion is unavailable during Emergency Pass recovery."
        )
        XCTAssertEqual(
            RuleDeletionGuardPresentation.recheckAnnouncement(for: .unavailable, recovery: .applying),
            "Status updated. Emergency Pass recovery still needs to finish."
        )
        XCTAssertEqual(
            RuleDeletionGuardPresentation.recheckAnnouncement(for: .unavailable, recovery: .unavailable),
            "Status updated. Protection status is still unavailable."
        )
    }

    // MARK: - Part 2 P2-4: PIN Disabled Button Hints

    func testPINActionAccessibilityHintsExplainDisabledReasons() {
        XCTAssertEqual(
            PINActionAccessibilityHints.unlockHint(pinEmpty: true, isLockedOut: false, remaining: 0),
            "Enter your PIN first."
        )
        XCTAssertTrue(
            PINActionAccessibilityHints.unlockHint(pinEmpty: false, isLockedOut: true, remaining: 45)
                .contains("Unavailable during wait.")
        )
        XCTAssertEqual(
            PINActionAccessibilityHints.unlockHint(pinEmpty: false, isLockedOut: false, remaining: 0),
            ""
        )

        XCTAssertEqual(
            PINActionAccessibilityHints.continueHint(pinEmpty: true, isLockedOut: false, remaining: 0),
            "Enter your current PIN first."
        )
        XCTAssertTrue(
            PINActionAccessibilityHints.continueHint(pinEmpty: true, isLockedOut: true, remaining: 30)
                .contains("Unavailable during wait.")
        )

        XCTAssertEqual(
            PINActionAccessibilityHints.setupSaveHint(
                canSave: true, pinStatus: .notSet, isLocked: false, pin: "1234", confirmation: "1234"
            ),
            ""
        )
        XCTAssertEqual(
            PINActionAccessibilityHints.setupSaveHint(
                canSave: false, pinStatus: .unavailable, isLocked: false, pin: "1234", confirmation: "1234"
            ),
            "PIN storage is unavailable right now."
        )
        XCTAssertEqual(
            PINActionAccessibilityHints.setupSaveHint(
                canSave: false, pinStatus: .notSet, isLocked: false, pin: "", confirmation: ""
            ),
            "Enter a 4 to 6 digit PIN first."
        )
        XCTAssertEqual(
            PINActionAccessibilityHints.setupSaveHint(
                canSave: false, pinStatus: .notSet, isLocked: false, pin: "12", confirmation: ""
            ),
            "Use 4 to 6 digits with no spaces."
        )
        XCTAssertEqual(
            PINActionAccessibilityHints.setupSaveHint(
                canSave: false, pinStatus: .notSet, isLocked: false, pin: "1234", confirmation: ""
            ),
            "Confirm your new PIN to save."
        )
        XCTAssertEqual(
            PINActionAccessibilityHints.setupSaveHint(
                canSave: false, pinStatus: .notSet, isLocked: false, pin: "1234", confirmation: "1235"
            ),
            "PINs don’t match. Enter the same PIN twice."
        )
    }

    // MARK: - Part 2 P2-5: Today Natural Spoken Durations

    func testTodaySpokenDurationsAvoidAbbreviations() {
        XCTAssertEqual(FlintDisplayText.spokenDuration(until: now.addingTimeInterval(4_800), from: now), "1 hour 20 minutes")
        XCTAssertEqual(FlintDisplayText.spokenDuration(until: now.addingTimeInterval(3_600), from: now), "1 hour")
        XCTAssertEqual(FlintDisplayText.spokenDuration(until: now.addingTimeInterval(60), from: now), "1 minute")
        XCTAssertEqual(FlintDisplayText.spokenDuration(until: now.addingTimeInterval(0), from: now), "0 minutes")

        XCTAssertEqual(FocusHistoryText.spokenDuration(4_800), "1 hour 20 minutes")
        XCTAssertEqual(FocusHistoryText.spokenDuration(30), "under 1 minute")
        XCTAssertEqual(FocusHistoryText.spokenDuration(60), "1 minute")
        XCTAssertEqual(FocusHistoryText.spokenDuration(7_200), "2 hours")
        XCTAssertEqual(FocusHistoryText.spokenDuration(nil), "No data")

        let spoken = TodayView.spokenStats(
            focusedToday: 4_800,
            restingCount: 3,
            isEnforcing: true,
            isAllowListSession: false
        )
        XCTAssertEqual(spoken, "1 hour 20 minutes focused today, 3 items resting now")
        XCTAssertFalse(spoken.contains("1h 20m"))

        let subMinute = TodayView.spokenStats(
            focusedToday: 25,
            restingCount: 0,
            isEnforcing: true,
            isAllowListSession: false
        )
        XCTAssertEqual(subMinute, "under 1 minute focused today")
    }

    // MARK: - Decision #1: Edit Delay Explainer Alignment

    func testEditDelayExplainerExcludesInstagramPresetExplicitly() {
        XCTAssertEqual(
            EditDelaySettingsView.explainerCopy,
            "Add a waiting period before you can weaken, turn off, or delete a saved rule while it isn't running. Applies to schedules outside their active hours, usage cooldowns between lockouts, and paused limits. Active blocks, daily limits, and the Instagram preset keep their own protection rules."
        )
        XCTAssertTrue(EditDelaySettingsView.explainerCopy.contains("paused limits"))
        XCTAssertTrue(EditDelaySettingsView.explainerCopy.contains("Instagram preset"))
        XCTAssertFalse(EditDelaySettingsView.explainerCopy.contains("paused rules"))
    }
}
