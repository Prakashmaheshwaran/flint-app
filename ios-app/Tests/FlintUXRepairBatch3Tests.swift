import FamilyControls
import ManagedSettings
import SwiftUI
import UIKit
import WidgetKit
import XCTest
@testable import Flint
@testable import FlintCore

/// Unit & 375pt AX5 layout regressions for Core UX & Accessibility Repair Batch 3,
/// Break-State Hierarchy (`foqos#431`), and Collapsible iOS Hardening Checklist (`foqos#509`)
/// (`UX3-U01..UX3-U11`).
@MainActor
final class FlintUXRepairBatch3Tests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
    }

    private func instant(at date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> FlintLedgerInstant {
        FlintLedgerInstant(wall: date, monotonic: 10_000, bootID: "batch3-boot")
    }

    // MARK: - UX3-U01: PendingEditDelayCard Corrupt/Invalid VoiceOver Parity

    func testPendingEditDelayCardAccessibilitySummaryMatchesCorruptAndInvalidStateUX3U01() {
        let baseInstant = instant()
        let anchor = FlintEditDelayAnchor(duration: 3_600, remainingSeconds: 2_400, instant: baseInstant)

        // Corrupt pending change while status == .countingDown -> "waiting for verification", never "ready in".
        let corrupt = FlintPendingEditDelay(
            action: .turnOff,
            baseRevision: 2,
            snapshot: Data("x".utf8),
            fingerprint: "fp-corrupt",
            anchor: anchor,
            status: .countingDown,
            isCorrupt: true
        )
        let corruptSummary = PendingEditDelayCard.accessibilitySummary(
            ruleName: "Bedtime",
            pending: corrupt,
            remainingSeconds: 2_400
        )
        XCTAssertTrue(corruptSummary.contains("waiting for verification"))
        XCTAssertFalse(corruptSummary.contains("ready in"))

        // Non-corrupt but invalid pending change (empty fingerprint / missing snapshot for .edit) -> "waiting for verification".
        let invalid = FlintPendingEditDelay(
            action: .edit,
            baseRevision: 2,
            snapshot: nil,
            fingerprint: "",
            anchor: anchor,
            status: .countingDown,
            isCorrupt: false
        )
        XCTAssertFalse(invalid.isValid)
        let invalidSummary = PendingEditDelayCard.accessibilitySummary(
            ruleName: "Bedtime",
            pending: invalid,
            remainingSeconds: 2_400
        )
        XCTAssertTrue(invalidSummary.contains("waiting for verification"))
        XCTAssertFalse(invalidSummary.contains("ready in"))

        // Valid .countingDown pending change still announces spoken remaining duration.
        let valid = FlintPendingEditDelay(
            action: .turnOff,
            baseRevision: 2,
            snapshot: Data("x".utf8),
            fingerprint: "fp-valid",
            anchor: anchor,
            status: .countingDown,
            isCorrupt: false
        )
        XCTAssertTrue(valid.isValid)
        let validSummary = PendingEditDelayCard.accessibilitySummary(
            ruleName: "Bedtime",
            pending: valid,
            remainingSeconds: 2_400
        )
        XCTAssertTrue(validSummary.contains("ready in"))
        XCTAssertTrue(validSummary.contains("40 minutes"))
        XCTAssertFalse(validSummary.contains("waiting for verification"))
    }

    // MARK: - UX3-U02: EditDelaySettingsRow Spoken Value Text

    func testEditDelaySettingsRowSpokenValueTextUX3U02() {
        let baseInstant = instant()
        XCTAssertEqual(EditDelaySettingsRow.spokenValueText(for: .absent, now: baseInstant), "Off")
        XCTAssertEqual(
            EditDelaySettingsRow.spokenValueText(for: .unavailable, now: baseInstant),
            "24-hour safety delay"
        )
        XCTAssertEqual(
            EditDelaySettingsRow.spokenValueText(
                for: .loaded(FlintEditDelayConfig(duration: .hours6)),
                now: baseInstant
            ),
            FlintEditDelayDuration.hours6.spokenLabel
        )

        let pendingSetting = FlintEditDelayPendingSetting(
            target: .off,
            anchor: FlintEditDelayAnchor(duration: 21_600, remainingSeconds: 8_100, instant: baseInstant)
        )
        let pendingText = EditDelaySettingsRow.spokenValueText(
            for: .loaded(FlintEditDelayConfig(duration: .hours6, pendingChange: pendingSetting)),
            now: baseInstant
        )
        XCTAssertEqual(pendingText, "Changing in 2 hours and 15 minutes")
        XCTAssertFalse(pendingText.contains("2h 15m"))
    }

    // MARK: - UX3-U03: EditDelaySettingsView Unavailable Duration Row Hint

    func testEditDelaySettingsDurationRowAccessibilityHintUX3U03() {
        XCTAssertEqual(
            EditDelaySettingsView.durationRowAccessibilityHint(readState: .unavailable),
            "Unavailable while the 24-hour safety delay is active. Use Start 24-hour reset above."
        )
        XCTAssertEqual(EditDelaySettingsView.durationRowAccessibilityHint(readState: .absent), "")
        XCTAssertEqual(
            EditDelaySettingsView.durationRowAccessibilityHint(
                readState: .loaded(FlintEditDelayConfig(duration: .hour1))
            ),
            ""
        )
    }

    // MARK: - UX3-U04: InstagramPresetActionHints

    func testInstagramPresetActionHintsUX3U04() {
        XCTAssertEqual(
            InstagramPresetActionHints.chooseAppHint(permitsSetup: false, interactionDisabled: false),
            "Allow Screen Time access above first."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.chooseAppHint(permitsSetup: true, interactionDisabled: true),
            "Wait for the current check to finish."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.chooseAppHint(permitsSetup: true, interactionDisabled: false),
            ""
        )

        XCTAssertEqual(
            InstagramPresetActionHints.reviewAndEnableHint(
                permitsSetup: false, hasSelectedApp: false, canEnable: false, interactionDisabled: false
            ),
            "Allow Screen Time access above first."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.reviewAndEnableHint(
                permitsSetup: true, hasSelectedApp: false, canEnable: false, interactionDisabled: false
            ),
            "Choose one app above first."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.reviewAndEnableHint(
                permitsSetup: true, hasSelectedApp: true, canEnable: true, interactionDisabled: true
            ),
            "Wait for the current check to finish."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.reviewAndEnableHint(
                permitsSetup: true, hasSelectedApp: true, canEnable: false, interactionDisabled: false
            ),
            "Review the status above before enabling."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.reviewAndEnableHint(
                permitsSetup: true, hasSelectedApp: true, canEnable: true, interactionDisabled: false
            ),
            ""
        )

        XCTAssertEqual(
            InstagramPresetActionHints.disableAtBoundaryHint(permitsSetup: false, interactionDisabled: false),
            "Allow Screen Time access above first."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.disableAtBoundaryHint(permitsSetup: true, interactionDisabled: true),
            "Wait for the current check to finish."
        )
        XCTAssertEqual(
            InstagramPresetActionHints.disableAtBoundaryHint(permitsSetup: true, interactionDisabled: false),
            ""
        )
    }

    // MARK: - UX3-U05: SelectionSummaryRow Category Note & Disabled Hint

    func testSelectionSummaryRowAccessibilityLabelAndHintUX3U05() {
        let withCategory = SelectionSummaryRow.accessibilityLabel(
            emptyTitle: "Choose what rests",
            verb: "Block",
            counts: SelectionCounts(apps: 2, categories: 1, sites: 0),
            categoryNote: "A category includes every app in it."
        )
        XCTAssertEqual(withCategory, "Block 2 apps, 1 category. A category includes every app in it.")

        let withoutCategory = SelectionSummaryRow.accessibilityLabel(
            emptyTitle: "Choose what rests",
            verb: "Block",
            counts: SelectionCounts(apps: 2, categories: 0, sites: 1),
            categoryNote: "A category includes every app in it."
        )
        XCTAssertEqual(withoutCategory, "Block 2 apps, 1 site")
        XCTAssertFalse(withoutCategory.contains("category includes"))

        let emptyLabel = SelectionSummaryRow.accessibilityLabel(
            emptyTitle: "Choose what rests",
            verb: "Block",
            counts: SelectionCounts(),
            categoryNote: "A category includes every app in it."
        )
        XCTAssertEqual(emptyLabel, "Choose what rests, apps, categories and sites")

        XCTAssertEqual(SelectionSummaryRow.accessibilityHint(isEnabled: true), "Opens Apple’s picker")
        XCTAssertEqual(SelectionSummaryRow.accessibilityHint(isEnabled: false), "")
    }

    // MARK: - UX3-U06: RuleCountControl & CooldownChoices Disabled Hints

    func testRuleCountControlAndCooldownChoicesDisabledHintsUX3U06() {
        XCTAssertEqual(
            RuleCountControl.disabledAccessibilityHint(
                isEnabled: false,
                disabledHint: "Locked while this rule can’t be edited."
            ),
            "Locked while this rule can’t be edited."
        )
        XCTAssertEqual(
            RuleCountControl.disabledAccessibilityHint(
                isEnabled: true,
                disabledHint: "Locked while this rule can’t be edited."
            ),
            ""
        )

        XCTAssertEqual(
            CooldownChoices.accessibilityHint(isEnabled: false),
            "Locked while this rule can’t be edited."
        )
        XCTAssertEqual(
            CooldownChoices.accessibilityHint(isEnabled: true),
            "Sets both values in this draft."
        )
    }

    // MARK: - UX3-U07: Today Cooldown & Delayed Block Spoken Pills

    func testTodayCooldownAndDelayedBlockSpokenPillsUX3U07() {
        let cooldownEnd = now.addingTimeInterval(80 * 60)
        let cooldownStatus = FlintUsageCooldownRuleStatus(
            id: "cool-1",
            name: "Social",
            usageMinutes: 5,
            cooldownMinutes: 80,
            enabled: true,
            cooling: true,
            cooldownEnd: cooldownEnd,
            removeAfterCooldown: false,
            needsRepair: false,
            wakeUnavailable: false,
            message: ""
        )
        let cooldownCard = FlintTodayCooldownCardState.resolve(
            status: cooldownStatus,
            itemCount: 2,
            at: now,
            liveGate: .enforcing
        )
        XCTAssertEqual(cooldownCard.pill, "1h 20m left")
        XCTAssertEqual(cooldownCard.spokenPill, "1 hour 20 minutes left")

        let blockingDelayed = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Evening",
            phase: .blocking(until: now.addingTimeInterval(80 * 60)),
            graceMinutes: 15,
            blockMinutes: 80,
            blockStart: now.addingTimeInterval(-60),
            blockEnd: now.addingTimeInterval(80 * 60),
            needsRepair: false,
            enteredBlocking: true
        )
        let blockingCard = FlintDelayedBlockCardState.resolve(
            status: blockingDelayed,
            at: now,
            liveGate: .enforcing
        )
        XCTAssertEqual(blockingCard.pill, "1h 20m left")
        XCTAssertEqual(blockingCard.spokenPill, "1 hour 20 minutes left")

        let graceDelayed = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Evening",
            phase: .grace(until: now.addingTimeInterval(15 * 60), blockEnd: now.addingTimeInterval(95 * 60)),
            graceMinutes: 15,
            blockMinutes: 80,
            blockStart: now.addingTimeInterval(15 * 60),
            blockEnd: now.addingTimeInterval(95 * 60),
            needsRepair: false
        )
        let graceCard = FlintDelayedBlockCardState.resolve(
            status: graceDelayed,
            at: now,
            liveGate: .enforcing
        )
        XCTAssertEqual(graceCard.pill, "Starts in 15m")
        XCTAssertEqual(graceCard.spokenPill, "Starts in 15 minutes")
    }

    // MARK: - UX3-U08: Glance Spoken Duration & Lock Screen Redaction Invariant

    func testGlanceSpokenDurationAndAccessoryRectangularAccessibilityUX3U08() {
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(-5), "Unavailable")
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(.infinity), "Unavailable")
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(0), "0 minutes")
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(30), "under 1 minute")
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(60), "1 minute")
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(2_700), "45 minutes")
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(3_600), "1 hour")
        XCTAssertEqual(FlintGlancePresentation.spokenDuration(4_800), "1 hour 20 minutes")

        let input80m = FlintGlanceInput(
            protection: .enforcing,
            checkedAt: now.addingTimeInterval(-10),
            validUntil: now.addingTimeInterval(600),
            session: .init(
                id: "s1", cause: .manual, tier: "Harder", isArmed: true,
                startedAt: now.addingTimeInterval(-300), endsAt: now.addingTimeInterval(1_200)
            ),
            protectionEndsAt: now.addingTimeInterval(1_200),
            next: nil,
            history: .init(availability: .value, seconds: 4_800, inProgress: true, readAt: now)
        )
        let model80m = FlintGlancePresentation(input80m, at: now)
        let unredacted80m = FlintGlanceWidgetView.accessoryAccessibilityLabel(
            for: model80m,
            family: .accessoryRectangular,
            privacyRedacted: false
        )
        XCTAssertTrue(unredacted80m.contains("1 hour 20 minutes, in progress at update"))
        XCTAssertFalse(unredacted80m.contains("1h 20m"))
        XCTAssertFalse(unredacted80m.contains("·"))

        let redacted80m = FlintGlanceWidgetView.accessoryAccessibilityLabel(
            for: model80m,
            family: .accessoryRectangular,
            privacyRedacted: true
        )
        XCTAssertEqual(redacted80m, "Flint. Open Flint to check.")

        let input30s = input80m.replacingHistory(
            .init(availability: .value, seconds: 30, inProgress: true, readAt: now)
        )
        let model30s = FlintGlancePresentation(input30s, at: now)
        let unredacted30s = FlintGlanceWidgetView.accessoryAccessibilityLabel(
            for: model30s,
            family: .accessoryRectangular,
            privacyRedacted: false
        )
        XCTAssertTrue(unredacted30s.contains("under 1 minute, in progress at update"))
        XCTAssertFalse(unredacted30s.contains("<1m"))
        XCTAssertFalse(unredacted30s.contains("·"))
    }

    // MARK: - UX3-U09: SessionBreakActionLayout Hierarchy & Confirmation Contract

    func testSessionBreakActionLayoutForAllBreakLevelsUX3U09() {
        XCTAssertEqual(SessionBreakActionLayout.resumeButtonTitle, "Resume block now")

        XCTAssertEqual(SessionBreakActionLayout.endButtonTitle(for: .easy), "End session")
        XCTAssertEqual(SessionBreakActionLayout.endButtonTitle(for: .harder), "End early")
        XCTAssertNil(SessionBreakActionLayout.endButtonTitle(for: .hardcore))

        XCTAssertTrue(SessionBreakActionLayout.requiresEndConfirmationDialog(for: .easy))
        XCTAssertFalse(SessionBreakActionLayout.requiresEndConfirmationDialog(for: .harder))
        XCTAssertFalse(SessionBreakActionLayout.requiresEndConfirmationDialog(for: .hardcore))

        XCTAssertEqual(
            SessionBreakActionLayout.breakStatusAccessibilityLabel(applicationPending: true, remaining: 180),
            "Applying break"
        )
        let activeLabel = SessionBreakActionLayout.breakStatusAccessibilityLabel(
            applicationPending: false,
            remaining: 180
        )
        XCTAssertTrue(activeLabel.hasPrefix("Break, "))
        XCTAssertTrue(activeLabel.hasSuffix(" left"))
    }

    // MARK: - UX3-U10: HelpHardeningChecklist Static Model

    func testHelpHardeningChecklistContentAndHonestyUX3U10() {
        XCTAssertEqual(HelpHardeningChecklist.toggleTitle, "Harden iOS Settings (optional)")
        XCTAssertEqual(HelpHardeningChecklist.items.count, 3)

        let passcode = HelpHardeningChecklist.items[0]
        XCTAssertEqual(passcode.title, "Trusted Screen Time passcode")
        XCTAssertTrue(passcode.detail.contains("Settings → Screen Time → Lock Screen Time Settings"))
        XCTAssertTrue(passcode.detail.contains("Flint never sets, reads, or verifies iOS Screen Time passcodes."))

        let deletingApps = HelpHardeningChecklist.items[1]
        XCTAssertEqual(deletingApps.title, "Deleting Apps")
        XCTAssertTrue(deletingApps.detail.contains("Deleting Apps"))
        XCTAssertTrue(deletingApps.detail.contains("Results depend on iOS."))

        let dateTime = HelpHardeningChecklist.items[2]
        XCTAssertEqual(dateTime.title, "Date & Time lock")
        XCTAssertTrue(dateTime.detail.contains("Setting Time Zone"))
        XCTAssertTrue(dateTime.detail.contains("Travel note"))
        XCTAssertTrue(dateTime.detail.contains("time-zone"))
    }

    // MARK: - UX3-U11: 375pt Default & AX5 Layout Hosting

    func testBatch3ViewsFit375ptDefaultAndAX5UX3U11() {
        let baseInstant = instant()
        let pending = FlintPendingEditDelay(
            action: .delete,
            baseRevision: 2,
            snapshot: nil,
            fingerprint: "fp-del",
            anchor: FlintEditDelayAnchor(duration: 3_600, remainingSeconds: 0, instant: baseInstant),
            status: .readyForHostDelete
        )
        let pendingCard = PendingEditDelayCard(
            ruleName: "Long Bedtime Schedule Name",
            pending: pending,
            onCommitDelete: {},
            onCancel: { false }
        )
        let pendingLarge = measure(pendingCard, width: 375, size: .large)
        let pendingAX5 = measure(pendingCard, width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(pendingLarge.width, 375.5)
        XCTAssertLessThanOrEqual(pendingAX5.width, 375.5)
        XCTAssertGreaterThanOrEqual(pendingLarge.height, 44)
        XCTAssertGreaterThan(pendingAX5.height, pendingLarge.height)

        let disabledSelectionRow = SelectionSummaryRow(
            selection: FamilyActivitySelection(),
            emptyTitle: "Choose what rests"
        )
        .disabled(true)
        let selLarge = measure(disabledSelectionRow, width: 375, size: .large)
        let selAX5 = measure(disabledSelectionRow, width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(selLarge.width, 375.5)
        XCTAssertLessThanOrEqual(selAX5.width, 375.5)
        XCTAssertGreaterThan(selAX5.height, selLarge.height)

        let disabledChoices = CooldownChoices(cycle: .constant(.init(usage: 5, block: 25)))
            .disabled(true)
        let choicesLarge = measure(disabledChoices, width: 375, size: .large)
        let choicesAX5 = measure(disabledChoices, width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(choicesLarge.width, 375.5)
        XCTAssertLessThanOrEqual(choicesAX5.width, 375.5)
        XCTAssertGreaterThanOrEqual(choicesLarge.height, 44)
        XCTAssertGreaterThan(choicesAX5.height, choicesLarge.height)

        let expandedHelp = HelpView(initialShowHardeningChecklist: true)
        let helpLarge = measure(expandedHelp, width: 375, size: .large)
        let helpAX5 = measure(expandedHelp, width: 375, size: .accessibility5)
        XCTAssertLessThanOrEqual(helpLarge.width, 375.5)
        XCTAssertLessThanOrEqual(helpAX5.width, 375.5)
        XCTAssertGreaterThan(helpAX5.height, 0)
    }
}
