import XCTest
import SwiftUI
@testable import Flint
@testable import FlintCore

final class FlintInstagramPresetFeedbackTests: XCTestCase {
    private let boundary = Date(timeIntervalSince1970: 1_800_039_600)
    private let checkTime = Date(timeIntervalSince1970: 1_800_000_000)

    func testFailedSaveThenCheckDoesNotReplayOrConfirmAndRemovesStaleDirection() throws {
        let ready = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )
        var state = InstagramPresetFeedbackState()

        // Failed enable reports unconfirmed failure with error tone.
        let saveToken = try XCTUnwrap(state.beginMutation(.enable))
        XCTAssertTrue(state.isMutating)
        XCTAssertFalse(state.canStartManualCheck)
        let failureAnnouncement = state.finishMutation(token: saveToken, kind: .enable, succeeded: false)
        XCTAssertFalse(state.isMutating)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: false))
        XCTAssertEqual(state.notice?.isError, true)
        XCTAssertEqual(state.notice?.placement, .hardcoreSection)
        XCTAssertEqual(failureAnnouncement, state.notice?.message)
        XCTAssertTrue(try XCTUnwrap(state.notice?.message).contains("tap Check again"))

        // Background poll after failure neither clears the unconfirmed state nor announces.
        let pollEffect = state.applyStatusUpdate(
            previous: ready,
            latest: ready,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(pollEffect.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: false))

        // Explicit Check again transitions into checking state without replaying a mutation.
        let checkToken = try XCTUnwrap(state.beginManualCheck())
        XCTAssertTrue(state.isCheckingManually)
        XCTAssertFalse(state.isMutating)
        XCTAssertEqual(state.checkFeedback, .checking)
        XCTAssertEqual(state.checkFeedback.inlineText, "Checking…")

        // Completing manual check removes stale "tap Check again" direction while keeping
        // the unconfirmed failure clear and never claiming the failed save succeeded.
        let checkEffect = state.finishManualCheck(
            token: checkToken,
            previous: ready,
            latest: ready,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertTrue(checkEffect.applied)
        XCTAssertFalse(state.isCheckingManually)
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime))
        XCTAssertTrue(try XCTUnwrap(state.checkFeedback.inlineText).hasPrefix("Checked · "))
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))
        let updatedNotice = try XCTUnwrap(state.notice?.message)
        XCTAssertFalse(updatedNotice.localizedCaseInsensitiveContains("tap Check again"))
        XCTAssertTrue(updatedNotice.localizedCaseInsensitiveContains("wasn’t confirmed"))
        XCTAssertEqual(
            checkEffect.announcement,
            "Checked. Ready to choose an app. Earlier enable change wasn’t confirmed."
        )

        // Duplicate delivery of the same manual check token never announces twice.
        let duplicate = state.finishManualCheck(
            token: checkToken,
            previous: ready,
            latest: ready,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(5)
        )
        XCTAssertFalse(duplicate.applied)
        XCTAssertNil(duplicate.announcement)

        // Failed disable follows the same non-replaying, non-confirming contract.
        let disableToken = try XCTUnwrap(state.beginMutation(.disable))
        _ = state.finishMutation(token: disableToken, kind: .disable, succeeded: false)
        XCTAssertEqual(state.notice, .mutationFailed(.disable, checkedSinceFailure: false))
        let secondCheck = try XCTUnwrap(state.beginManualCheck())
        let disableCheckEffect = state.finishManualCheck(
            token: secondCheck,
            previous: ready,
            latest: ready,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(60)
        )
        XCTAssertEqual(state.notice, .mutationFailed(.disable, checkedSinceFailure: true))
        XCTAssertFalse(try XCTUnwrap(state.notice?.message).localizedCaseInsensitiveContains("tap Check again"))
        XCTAssertEqual(
            disableCheckEffect.announcement,
            "Checked. Ready to choose an app. Earlier disable change wasn’t confirmed."
        )

        // Only a subsequent successful mutation clears the unconfirmed notice.
        let retryToken = try XCTUnwrap(state.beginMutation(.disable))
        XCTAssertNil(state.finishMutation(token: retryToken, kind: .disable, succeeded: true))
        XCTAssertNil(state.notice)
        XCTAssertEqual(state.checkFeedback, .idle)
    }

    func testInterruptedPickerAndReviewDistinguishedFromFailedMutation() throws {
        let ready = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )
        let revoked = InstagramPresetSnapshot(
            access: .required,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Screen Time access required."
        )
        var state = InstagramPresetFeedbackState()

        // Status/access change while picker is open closes picker with interruption notice, not failed save.
        state.beginPicking()
        let pickerEffect = state.applyStatusUpdate(
            previous: ready,
            latest: revoked,
            isPicking: true,
            confirmation: nil
        )
        XCTAssertTrue(pickerEffect.shouldClosePicker)
        XCTAssertFalse(pickerEffect.shouldCloseConfirmation)
        XCTAssertEqual(state.notice, .interrupted(.picker))
        XCTAssertEqual(state.notice?.isError, false)
        XCTAssertEqual(state.notice?.placement, .selectionSection)
        XCTAssertEqual(pickerEffect.announcement, state.notice?.message)
        XCTAssertFalse(try XCTUnwrap(state.notice?.message).localizedCaseInsensitiveContains("Couldn’t save"))

        // SwiftUI firing onChange(of: picking) after programmatic close must not overwrite the interruption.
        XCTAssertNil(state.handlePickerDismissed(hasValidSelection: false, status: ready))
        XCTAssertEqual(state.notice, .interrupted(.picker))

        // Manual Check again clears an interruption (no mutation failed).
        let checkAfterInterrupt = try XCTUnwrap(state.beginManualCheck())
        let clearedEffect = state.finishManualCheck(
            token: checkAfterInterrupt,
            previous: revoked,
            latest: ready,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertNil(state.notice)
        XCTAssertEqual(clearedEffect.announcement, "Checked. Ready to choose an app.")

        // User-driven picker dismissal with invalid selection reports selection validation, not failed save.
        state.beginPicking()
        let invalidAnnouncement = state.handlePickerDismissed(hasValidSelection: false, status: ready)
        XCTAssertEqual(state.notice, .invalidSelection)
        XCTAssertEqual(state.notice?.placement, .selectionSection)
        XCTAssertEqual(invalidAnnouncement, "Choose one app and remove all categories and websites.")
        XCTAssertNil(state.handlePickerDismissed(hasValidSelection: true, status: ready))
        XCTAssertNil(state.notice)

        // Status drift while confirmation review is open interrupts review cleanly.
        let owner = UUID()
        let disabledPreset = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: true,
            hasToken: true,
            message: "Preset off."
        )
        let activeReplacement = InstagramPresetSnapshot(
            access: .ready,
            id: UUID(),
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let review = try XCTUnwrap(
            InstagramPresetConfirmation.prepareEnable(
                prior: disabledPreset,
                latest: disabledPreset,
                boundary: boundary,
                encodedSelection: Data([1, 2, 3])
            )
        )
        let reviewEffect = state.applyStatusUpdate(
            previous: disabledPreset,
            latest: activeReplacement,
            isPicking: false,
            confirmation: review
        )
        XCTAssertFalse(reviewEffect.shouldClosePicker)
        XCTAssertTrue(reviewEffect.shouldCloseConfirmation)
        XCTAssertEqual(state.notice, .interrupted(.review))
        XCTAssertEqual(state.notice?.isError, false)
        XCTAssertEqual(state.notice?.placement, .hardcoreSection)
        XCTAssertEqual(reviewEffect.announcement, state.notice?.message)
        XCTAssertFalse(try XCTUnwrap(state.notice?.message).localizedCaseInsensitiveContains("Couldn’t save"))
    }

    func testStaleOwnerBlocksStaleEnableAndDisableRevalidation() throws {
        let ownerA = UUID()
        let ownerB = UUID()
        let selectionData = Data([0xAA, 0xBB])
        let nextBoundary = boundary.addingTimeInterval(86_400)

        // 1. Fresh enable preserves expected id == nil separately from .enable operation.
        let empty = InstagramPresetSnapshot(access: .ready, id: nil, disabled: false, hasToken: false)
        let freshReview = try XCTUnwrap(
            InstagramPresetConfirmation.prepareEnable(
                prior: empty,
                latest: empty,
                boundary: boundary,
                encodedSelection: selectionData
            )
        )
        XCTAssertEqual(freshReview.operation, .enable)
        XCTAssertEqual(freshReview.expected, .init(id: nil, disabled: false, queued: nil))
        XCTAssertTrue(freshReview.canCommit(against: empty, currentBoundary: boundary))

        let appearedActive = InstagramPresetSnapshot(access: .ready, id: ownerA, disabled: false, hasToken: true)
        let appearedDisabled = InstagramPresetSnapshot(access: .ready, id: ownerA, disabled: true, hasToken: true)
        XCTAssertFalse(freshReview.canCommit(against: appearedActive, currentBoundary: boundary))
        XCTAssertFalse(freshReview.canCommit(against: appearedDisabled, currentBoundary: boundary))
        XCTAssertFalse(freshReview.canCommit(against: empty, currentBoundary: nextBoundary))
        XCTAssertFalse(freshReview.canCommit(against: empty, currentBoundary: nil))

        // 2. Re-enabling a disabled preset preserves expected UUID and disabled flag separately from .enable.
        let disabledA = InstagramPresetSnapshot(access: .ready, id: ownerA, disabled: true, hasToken: true)
        let reenableReview = try XCTUnwrap(
            InstagramPresetConfirmation.prepareEnable(
                prior: disabledA,
                latest: disabledA,
                boundary: boundary,
                encodedSelection: selectionData
            )
        )
        XCTAssertEqual(reenableReview.operation, .enable)
        XCTAssertEqual(reenableReview.expected, .init(id: ownerA, disabled: true, queued: nil))
        XCTAssertTrue(reenableReview.canCommit(against: disabledA, currentBoundary: boundary))

        // Deleted owner, swapped disabled owner, already-enabled owner, or lost access must block stale enable.
        let disabledB = InstagramPresetSnapshot(access: .ready, id: ownerB, disabled: true, hasToken: true)
        let enabledA = InstagramPresetSnapshot(access: .ready, id: ownerA, disabled: false, hasToken: true)
        let unavailableA = InstagramPresetSnapshot(access: .unavailable, id: ownerA, disabled: true, hasToken: true)
        let queuedA = InstagramPresetSnapshot(access: .ready, id: ownerA, queued: boundary, disabled: true, hasToken: true)
        XCTAssertFalse(reenableReview.canCommit(against: empty, currentBoundary: boundary))
        XCTAssertFalse(reenableReview.canCommit(against: disabledB, currentBoundary: boundary))
        XCTAssertFalse(reenableReview.canCommit(against: enabledA, currentBoundary: boundary))
        XCTAssertFalse(reenableReview.canCommit(against: unavailableA, currentBoundary: boundary))
        XCTAssertFalse(reenableReview.canCommit(against: queuedA, currentBoundary: boundary))

        // Pre-flight rejects opening enable confirmation if disabled preset changed state before review.
        XCTAssertNil(
            InstagramPresetConfirmation.prepareEnable(
                prior: disabledA,
                latest: enabledA,
                boundary: boundary,
                encodedSelection: selectionData
            )
        )
        XCTAssertNil(
            InstagramPresetConfirmation.prepareEnable(
                prior: disabledA,
                latest: disabledB,
                boundary: boundary,
                encodedSelection: selectionData
            )
        )

        // 3. Disable confirmation revalidates owner, active state, unqueued state, access, and boundary.
        let disableReview = try XCTUnwrap(
            InstagramPresetConfirmation.prepareDisable(
                owner: ownerA,
                latest: enabledA,
                boundary: boundary
            )
        )
        XCTAssertEqual(disableReview.operation, .disable(id: ownerA))
        XCTAssertEqual(disableReview.expected, .init(id: ownerA, disabled: false, queued: nil))
        XCTAssertNil(disableReview.selection)
        XCTAssertTrue(disableReview.canCommit(against: enabledA, currentBoundary: boundary))

        let enabledB = InstagramPresetSnapshot(access: .ready, id: ownerB, disabled: false, hasToken: true)
        let queuedActiveA = InstagramPresetSnapshot(access: .ready, id: ownerA, queued: boundary, disabled: false, hasToken: true)
        XCTAssertFalse(disableReview.canCommit(against: enabledB, currentBoundary: boundary))
        XCTAssertFalse(disableReview.canCommit(against: empty, currentBoundary: boundary))
        XCTAssertFalse(disableReview.canCommit(against: disabledA, currentBoundary: boundary))
        XCTAssertFalse(disableReview.canCommit(against: queuedActiveA, currentBoundary: boundary))
        XCTAssertFalse(disableReview.canCommit(against: enabledA, currentBoundary: nextBoundary))
    }

    func testPassOrReadFailureUnavailableStatesNeverInferCooldownOffOrParseStrings() throws {
        // Emergency Pass copy uses up-to-60-minute wording and confirms navigation does not spend a pass.
        XCTAssertTrue(InstagramPresetCopy.emergencyPassSummary.contains("up to 60 minutes"))
        XCTAssertFalse(InstagramPresetCopy.emergencyPassSummary.localizedCaseInsensitiveContains("for an hour"))
        XCTAssertTrue(InstagramPresetCopy.emergencyPassSummary.localizedCaseInsensitiveContains("resume sooner"))
        XCTAssertTrue(InstagramPresetCopy.emergencyPassButtonHint.localizedCaseInsensitiveContains("does not use a pass"))

        // Recovery active, pending application, or unreadable ledger all map to unavailable access:
        // setup is blocked, Emergency Pass sheet remains reachable, and Check again reports Unavailable.
        let owner = UUID()
        let unavailableMisleadingText = InstagramPresetSnapshot(
            access: .unavailable,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "The cooldown is off for now. Available."
        )
        XCTAssertFalse(unavailableMisleadingText.canEnable(hasSelectedApp: true))

        var state = InstagramPresetFeedbackState()
        XCTAssertTrue(state.canOpenEmergencyPass)

        let token = try XCTUnwrap(state.beginManualCheck())
        XCTAssertTrue(state.canOpenEmergencyPass, "Emergency Pass must remain reachable during manual checks")
        let effect = state.finishManualCheck(
            token: token,
            previous: unavailableMisleadingText,
            latest: unavailableMisleadingText,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertTrue(effect.applied)
        XCTAssertEqual(state.checkFeedback, .completed(access: .unavailable, at: checkTime))
        XCTAssertEqual(state.checkFeedback.inlineText, "Checked · Unavailable")
        XCTAssertTrue(state.checkFeedback.isWarning)
        XCTAssertEqual(state.checkFeedback.symbolName, "exclamationmark.circle")
        XCTAssertEqual(effect.announcement, "Checked. The cooldown is off for now. Available.")
        XCTAssertNil(state.notice)

        // Screen Time access required reports warning feedback without parsing strings.
        let accessRequired = InstagramPresetSnapshot(
            access: .required,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Screen Time access required."
        )
        let reqToken = try XCTUnwrap(state.beginManualCheck())
        let reqEffect = state.finishManualCheck(
            token: reqToken,
            previous: unavailableMisleadingText,
            latest: accessRequired,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(60)
        )
        XCTAssertEqual(state.checkFeedback.inlineText, "Checked · Access needed")
        XCTAssertTrue(state.checkFeedback.isWarning)
        XCTAssertEqual(reqEffect.announcement, "Checked. Screen Time access required.")

        // Delete outcomes never infer cooldown is off on generic .unavailable failure.
        let deleteUnavailableToken = try XCTUnwrap(state.beginMutation(.delete))
        XCTAssertFalse(state.canOpenEmergencyPass, "Emergency Pass is paused only while a mutation executes")
        let unavailableDelete = state.finishDelete(token: deleteUnavailableToken, outcome: .unavailable)
        XCTAssertTrue(state.canOpenEmergencyPass)
        XCTAssertFalse(unavailableDelete.opensDeletionGuard)
        XCTAssertEqual(state.notice, .mutationFailed(.delete, checkedSinceFailure: false))
        XCTAssertEqual(unavailableDelete.announcement, "Flint couldn’t confirm whether the preset was deleted.")

        // Checking after an unavailable delete keeps the unconfirmed state clear without claiming deletion.
        let checkAfterDeleteFail = try XCTUnwrap(state.beginManualCheck())
        let deleteCheckEffect = state.finishManualCheck(
            token: checkAfterDeleteFail,
            previous: unavailableMisleadingText,
            latest: unavailableMisleadingText,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(120)
        )
        XCTAssertEqual(state.notice, .mutationFailed(.delete, checkedSinceFailure: true))
        XCTAssertTrue(try XCTUnwrap(state.notice?.message).localizedCaseInsensitiveContains("wasn’t confirmed"))
        XCTAssertEqual(
            deleteCheckEffect.announcement,
            "Checked. The cooldown is off for now. Available. Earlier delete wasn’t confirmed."
        )

        let deleteBlockedToken = try XCTUnwrap(state.beginMutation(.delete))
        let blockedDelete = state.finishDelete(
            token: deleteBlockedToken,
            outcome: .deletionBlocked(blockers: [], nextOpportunity: boundary, hasOpenEnded: false)
        )
        XCTAssertTrue(blockedDelete.opensDeletionGuard)
        XCTAssertNil(blockedDelete.announcement)

        let deleteDisabledOnlyToken = try XCTUnwrap(state.beginMutation(.delete))
        let disabledOnlyDelete = state.finishDelete(token: deleteDisabledOnlyToken, outcome: .disabledOnly)
        XCTAssertFalse(disabledOnlyDelete.opensDeletionGuard)
        XCTAssertEqual(state.notice, .deleteRequiresDisable)
        XCTAssertEqual(
            disabledOnlyDelete.announcement,
            "Turn off the Instagram preset first, then delete it once protection has ended."
        )

        // Check while preset is still active keeps deleteRequiresDisable; once disabled it clears.
        let stillActive = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let activeCheck = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: activeCheck,
            previous: stillActive,
            latest: stillActive,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(180)
        )
        XCTAssertEqual(state.notice, .deleteRequiresDisable)

        let nowOff = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: true,
            hasToken: true,
            message: "Preset off."
        )
        let offCheck = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: offCheck,
            previous: stillActive,
            latest: nowOff,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(240)
        )
        XCTAssertNil(state.notice)

        #if canImport(DeviceActivity) && canImport(FamilyControls) && canImport(ManagedSettings)
        // Verify typed bridge from FlintInstagram.Status preserves structured fields without string parsing.
        if #available(iOS 17.4, *) {
            let coreStatus = FlintInstagram.Status(
                access: .unavailable,
                token: nil,
                id: owner,
                queued: nil,
                message: "Preset off.",
                disabled: false
            )
            let bridged = InstagramPresetSnapshot(coreStatus)
            XCTAssertEqual(bridged.access, .unavailable)
            XCTAssertEqual(bridged.id, owner)
            XCTAssertFalse(bridged.disabled, "Bridged state must reflect typed disabled flag, never message text")
            XCTAssertFalse(bridged.hasToken)
        }
        #endif
    }

    func testBackgroundPollsAndAutoRefreshNeverTriggerManualFeedbackOrAnnouncements() throws {
        let initial = InstagramPresetSnapshot(
            access: .ready,
            id: UUID(),
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let updated = InstagramPresetSnapshot(
            access: .ready,
            id: initial.id,
            disabled: false,
            hasToken: true,
            message: "Block scheduled until 11:00 AM."
        )
        var state = InstagramPresetFeedbackState()

        // Repeated background polls produce zero manual check feedback and zero announcements.
        for snapshot in [initial, updated, initial] {
            let effect = state.applyStatusUpdate(
                previous: initial,
                latest: snapshot,
                isPicking: false,
                confirmation: nil
            )
            XCTAssertTrue(effect.applied)
            XCTAssertNil(effect.announcement)
            XCTAssertEqual(state.checkFeedback, .idle)
            XCTAssertFalse(state.isCheckingManually)
        }

        // Auto-refresh never displays checking feedback, never announces, and never blocks manual Check again.
        let autoToken = try XCTUnwrap(state.beginAutoRefresh())
        XCTAssertEqual(state.activity, .autoRefreshing)
        XCTAssertFalse(state.isCheckingManually)
        XCTAssertFalse(state.isCheckDisabled)
        XCTAssertEqual(state.checkFeedback, .idle)

        // User tapping Check again supersedes an in-flight auto-refresh cleanly.
        let manualToken = try XCTUnwrap(state.beginManualCheck())
        XCTAssertEqual(state.activity, .manualChecking)
        XCTAssertEqual(state.checkFeedback, .checking)
        XCTAssertFalse(state.canStartAutoRefresh)

        // Stale auto-refresh completing later is ignored and cannot clobber manual check state.
        let staleAuto = state.finishAutoRefresh(
            token: autoToken,
            previous: initial,
            latest: initial,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertFalse(staleAuto.applied)
        XCTAssertNil(staleAuto.announcement)
        XCTAssertEqual(state.activity, .manualChecking)
        XCTAssertEqual(state.checkFeedback, .checking)

        // Manual check completes and announces exactly once.
        let manualDone = state.finishManualCheck(
            token: manualToken,
            previous: initial,
            latest: updated,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertTrue(manualDone.applied)
        XCTAssertEqual(state.activity, .idle)
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime))
        XCTAssertEqual(manualDone.announcement, "Checked. Block scheduled until 11:00 AM.")

        // Later auto-refreshes and background polls keep manual completion intact without re-announcing.
        let laterAuto = try XCTUnwrap(state.beginAutoRefresh())
        let laterAutoDone = state.finishAutoRefresh(
            token: laterAuto,
            previous: updated,
            latest: updated,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(laterAutoDone.applied)
        XCTAssertNil(laterAutoDone.announcement)
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime))

        let laterPoll = state.applyStatusUpdate(
            previous: updated,
            latest: updated,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(laterPoll.announcement)
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime))
    }

    func testCompletedCheckFeedbackInvalidatesSilentlyOnAccessOrOwnerChangeAndRetainsFailures() throws {
        let ownerA = UUID()
        let ownerB = UUID()
        let readyA = InstagramPresetSnapshot(
            access: .ready,
            id: ownerA,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let readyAUpdatedMessage = InstagramPresetSnapshot(
            access: .ready,
            id: ownerA,
            disabled: false,
            hasToken: true,
            message: "Block scheduled until 11:00 AM."
        )
        let requiredA = InstagramPresetSnapshot(
            access: .required,
            id: ownerA,
            disabled: false,
            hasToken: true,
            message: "Screen Time access required."
        )
        let unavailableA = InstagramPresetSnapshot(
            access: .unavailable,
            id: ownerA,
            disabled: false,
            hasToken: true,
            message: "Protection state unavailable."
        )
        let readyB = InstagramPresetSnapshot(
            access: .ready,
            id: ownerB,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let readyNone = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )

        var state = InstagramPresetFeedbackState()

        // Seed an unconfirmed mutation failure to prove silent invalidation retains unsaved warnings.
        let failedToken = try XCTUnwrap(state.beginMutation(.enable))
        _ = state.finishMutation(token: failedToken, kind: .enable, succeeded: false)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: false))

        // 1. Manual check returns .required -> poll restoring .ready silently invalidates completed feedback.
        let reqCheck = try XCTUnwrap(state.beginManualCheck())
        let reqDone = state.finishManualCheck(
            token: reqCheck,
            previous: readyA,
            latest: requiredA,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertEqual(state.checkFeedback, .completed(access: .required, at: checkTime))
        XCTAssertEqual(state.checkFeedback.inlineText, "Checked · Access needed")
        XCTAssertEqual(
            reqDone.announcement,
            "Checked. Screen Time access required. Earlier enable change wasn’t confirmed."
        )
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))

        // Duplicate manual-check delivery still announces once only.
        let dupReq = state.finishManualCheck(
            token: reqCheck,
            previous: readyA,
            latest: requiredA,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(2)
        )
        XCTAssertFalse(dupReq.applied)
        XCTAssertNil(dupReq.announcement)

        // Unchanged poll keeps "Checked · Access needed" and emits no announcement.
        let sameReqPoll = state.applyStatusUpdate(
            previous: requiredA,
            latest: requiredA,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(sameReqPoll.announcement)
        XCTAssertEqual(state.checkFeedback, .completed(access: .required, at: checkTime))

        // Poll restoring .ready invalidates obsolete .required feedback silently while retaining failure.
        let restoredByPoll = state.applyStatusUpdate(
            previous: requiredA,
            latest: readyA,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(restoredByPoll.applied)
        XCTAssertNil(restoredByPoll.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))

        // 2. Manual check returns .unavailable -> auto-refresh restoring .ready invalidates silently.
        let unavailCheck = try XCTUnwrap(state.beginManualCheck())
        let unavailDone = state.finishManualCheck(
            token: unavailCheck,
            previous: readyA,
            latest: unavailableA,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(60)
        )
        XCTAssertEqual(state.checkFeedback, .completed(access: .unavailable, at: checkTime.addingTimeInterval(60)))
        XCTAssertEqual(state.checkFeedback.inlineText, "Checked · Unavailable")
        XCTAssertNotNil(unavailDone.announcement)

        let restoreAuto = try XCTUnwrap(state.beginAutoRefresh())
        let restoreAutoEffect = state.finishAutoRefresh(
            token: restoreAuto,
            previous: unavailableA,
            latest: readyA,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(restoreAutoEffect.applied)
        XCTAssertNil(restoreAutoEffect.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))

        // 3. Reverse direction: manual check returns .ready -> unchanged poll/auto-refresh keeps it,
        //    then .required or .unavailable invalidates silently.
        let readyCheck1 = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: readyCheck1,
            previous: readyA,
            latest: readyA,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(120)
        )
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime.addingTimeInterval(120)))

        let unchangedPoll = state.applyStatusUpdate(
            previous: readyA,
            latest: readyAUpdatedMessage,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(unchangedPoll.announcement)
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime.addingTimeInterval(120)))

        let dropToUnavailable = state.applyStatusUpdate(
            previous: readyAUpdatedMessage,
            latest: unavailableA,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(dropToUnavailable.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))

        let readyCheck2 = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: readyCheck2,
            previous: unavailableA,
            latest: readyA,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(180)
        )
        let dropAuto = try XCTUnwrap(state.beginAutoRefresh())
        let dropToRequired = state.finishAutoRefresh(
            token: dropAuto,
            previous: readyA,
            latest: requiredA,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(dropToRequired.applied)
        XCTAssertNil(dropToRequired.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))

        // 4. Owner changes (ownerA -> ownerB via poll, ownerB -> nil via auto-refresh, nil -> ownerA via poll)
        //    all invalidate obsolete completed feedback silently without clearing retained failure.
        let ownerCheck1 = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: ownerCheck1,
            previous: requiredA,
            latest: readyA,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(240)
        )
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime.addingTimeInterval(240)))

        let swappedOwnerPoll = state.applyStatusUpdate(
            previous: readyA,
            latest: readyB,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(swappedOwnerPoll.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))

        let ownerCheck2 = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: ownerCheck2,
            previous: readyB,
            latest: readyB,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(300)
        )
        let removedAuto = try XCTUnwrap(state.beginAutoRefresh())
        let removedOwnerEffect = state.finishAutoRefresh(
            token: removedAuto,
            previous: readyB,
            latest: readyNone,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(removedOwnerEffect.applied)
        XCTAssertNil(removedOwnerEffect.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))

        let ownerCheck3 = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: ownerCheck3,
            previous: readyNone,
            latest: readyNone,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(360)
        )
        let appearedOwnerPoll = state.applyStatusUpdate(
            previous: readyNone,
            latest: readyA,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(appearedOwnerPoll.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.notice, .mutationFailed(.enable, checkedSinceFailure: true))
    }

    func testInvalidSelectionClearsOnlyWhenObsoleteAcrossPollsAutoAndManualChecks() throws {
        let owner = UUID()
        let readyEmpty = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )
        let readyEmptyUpdatedMessage = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Choose an app to continue."
        )
        let savedActive = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let savedDisabled = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: true,
            hasToken: true,
            message: "Preset off."
        )
        let accessRequired = InstagramPresetSnapshot(
            access: .required,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Screen Time access required."
        )
        let unavailable = InstagramPresetSnapshot(
            access: .unavailable,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Protection state unavailable."
        )
        let checking = InstagramPresetSnapshot(
            access: .checking,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Checking Screen Time access…"
        )

        func seedInvalidSelection(_ state: inout InstagramPresetFeedbackState) {
            state.beginPicking()
            let announcement = state.handlePickerDismissed(hasValidSelection: false, status: readyEmpty)
            XCTAssertEqual(announcement, "Choose one app and remove all categories and websites.")
            XCTAssertEqual(state.transientNotice, .invalidSelection)
            XCTAssertEqual(state.notices(in: .selectionSection), [.invalidSelection])
        }

        // Control: while access still permits setup and no owner exists, polls, auto-refresh,
        // and manual check all keep the invalid-selection warning visible without extra poll chatter.
        var state = InstagramPresetFeedbackState()
        seedInvalidSelection(&state)

        let sameReadyPoll = state.applyStatusUpdate(
            previous: readyEmpty,
            latest: readyEmptyUpdatedMessage,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(sameReadyPoll.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.transientNotice, .invalidSelection)
        XCTAssertEqual(state.notices(in: .selectionSection), [.invalidSelection])

        let readyAuto = try XCTUnwrap(state.beginAutoRefresh())
        let readyAutoEffect = state.finishAutoRefresh(
            token: readyAuto,
            previous: readyEmptyUpdatedMessage,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(readyAutoEffect.applied)
        XCTAssertNil(readyAutoEffect.announcement)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.transientNotice, .invalidSelection)

        let readyManual = try XCTUnwrap(state.beginManualCheck())
        let readyManualEffect = state.finishManualCheck(
            token: readyManual,
            previous: readyEmpty,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertTrue(readyManualEffect.applied)
        XCTAssertEqual(readyManualEffect.announcement, "Checked. Ready to choose an app.")
        XCTAssertEqual(state.transientNotice, .invalidSelection)
        XCTAssertEqual(state.notices(in: .selectionSection), [.invalidSelection])

        // 1. Saved active owner appearing via poll clears invalidSelection silently.
        let activeOwnerPoll = state.applyStatusUpdate(
            previous: readyEmpty,
            latest: savedActive,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(activeOwnerPoll.applied)
        XCTAssertNil(activeOwnerPoll.announcement)
        XCTAssertNil(state.transientNotice)
        XCTAssertTrue(state.notices(in: .selectionSection).isEmpty)

        // 2. Saved disabled owner appearing via poll clears invalidSelection silently.
        seedInvalidSelection(&state)
        let disabledOwnerPoll = state.applyStatusUpdate(
            previous: readyEmpty,
            latest: savedDisabled,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(disabledOwnerPoll.announcement)
        XCTAssertNil(state.transientNotice)
        XCTAssertTrue(state.notices.isEmpty)

        // 3. Auto-refresh seeing .required, .unavailable, or .checking clears invalidSelection silently.
        for blockedSnapshot in [accessRequired, unavailable, checking] {
            seedInvalidSelection(&state)
            let autoToken = try XCTUnwrap(state.beginAutoRefresh())
            let autoEffect = state.finishAutoRefresh(
                token: autoToken,
                previous: readyEmpty,
                latest: blockedSnapshot,
                isPicking: false,
                confirmation: nil
            )
            XCTAssertTrue(autoEffect.applied)
            XCTAssertNil(autoEffect.announcement)
            XCTAssertNil(state.transientNotice)
            XCTAssertTrue(state.notices(in: .selectionSection).isEmpty)
            XCTAssertTrue(state.canOpenEmergencyPass)
        }

        // 4. Manual check seeing .unavailable or a saved owner clears invalidSelection with one announcement.
        seedInvalidSelection(&state)
        let manualUnavailable = try XCTUnwrap(state.beginManualCheck())
        let manualUnavailableEffect = state.finishManualCheck(
            token: manualUnavailable,
            previous: readyEmpty,
            latest: unavailable,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(60)
        )
        XCTAssertTrue(manualUnavailableEffect.applied)
        XCTAssertEqual(manualUnavailableEffect.announcement, "Checked. Protection state unavailable.")
        XCTAssertNil(state.transientNotice)
        XCTAssertEqual(state.checkFeedback, .completed(access: .unavailable, at: checkTime.addingTimeInterval(60)))
        XCTAssertTrue(state.canOpenEmergencyPass)

        seedInvalidSelection(&state)
        let manualOwner = try XCTUnwrap(state.beginManualCheck())
        let manualOwnerEffect = state.finishManualCheck(
            token: manualOwner,
            previous: readyEmpty,
            latest: savedActive,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(120)
        )
        XCTAssertTrue(manualOwnerEffect.applied)
        XCTAssertEqual(manualOwnerEffect.announcement, "Checked. Five-minute usage limit scheduled.")
        XCTAssertNil(state.transientNotice)

        // Control: returning to ready/empty later does not resurrect an already-cleared warning.
        let recoveredPoll = state.applyStatusUpdate(
            previous: savedActive,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(recoveredPoll.announcement)
        XCTAssertNil(state.transientNotice)
        XCTAssertTrue(state.notices.isEmpty)
    }

    func testUnconfirmedMutationSurvivesTransientWarningsAndRechecksUntilSuccessfulSave() throws {
        let owner = UUID()
        let readyEmpty = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )
        let requiredEmpty = InstagramPresetSnapshot(
            access: .required,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Screen Time access required."
        )
        let activeOwner = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let swappedOwner = InstagramPresetSnapshot(
            access: .ready,
            id: UUID(),
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let unavailableOwner = InstagramPresetSnapshot(
            access: .unavailable,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Protection state unavailable."
        )

        // Sequence A: Failed enable survives invalid selection, obsolete invalid-selection clearing,
        // picker interruption, review interruption, and manual rechecks until a save succeeds.
        var enableState = InstagramPresetFeedbackState()
        let failedEnableToken = try XCTUnwrap(enableState.beginMutation(.enable))
        let failedEnableMsg = enableState.finishMutation(token: failedEnableToken, kind: .enable, succeeded: false)
        XCTAssertEqual(failedEnableMsg, enableState.unconfirmedMutationNotice?.message)
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: false))
        XCTAssertNil(enableState.transientNotice)
        XCTAssertTrue(enableState.canOpenEmergencyPass)

        // Invalid app selection adds selection warning without overwriting unconfirmed enable.
        enableState.beginPicking()
        let invalidAnnouncement = enableState.handlePickerDismissed(hasValidSelection: false, status: readyEmpty)
        XCTAssertEqual(invalidAnnouncement, "Choose one app and remove all categories and websites.")
        XCTAssertEqual(enableState.transientNotice, .invalidSelection)
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: false))
        XCTAssertEqual(enableState.notices(in: .selectionSection), [.invalidSelection])
        XCTAssertEqual(enableState.notices(in: .hardcoreSection), [.mutationFailed(.enable, checkedSinceFailure: false)])
        XCTAssertNotEqual(
            enableState.transientNotice?.accessibilityIdentifier,
            enableState.unconfirmedMutationNotice?.accessibilityIdentifier
        )

        // Manual recheck while picker is still allowed keeps invalidSelection and marks failure checked,
        // never replaying a save and emitting one combined announcement.
        let checkWithInvalid = try XCTUnwrap(enableState.beginManualCheck())
        let checkWithInvalidEffect = enableState.finishManualCheck(
            token: checkWithInvalid,
            previous: readyEmpty,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertFalse(enableState.isMutating)
        XCTAssertEqual(enableState.transientNotice, .invalidSelection)
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))
        XCTAssertEqual(
            checkWithInvalidEffect.announcement,
            "Checked. Ready to choose an app. Earlier enable change wasn’t confirmed."
        )

        // Obsolete invalidSelection clears silently on poll without erasing unconfirmed enable.
        let revokePoll = enableState.applyStatusUpdate(
            previous: readyEmpty,
            latest: requiredEmpty,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(revokePoll.announcement)
        XCTAssertNil(enableState.transientNotice)
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))

        // Picker interruption while unconfirmed enable exists keeps both distinct; suppressed dismissal keeps both.
        enableState.beginPicking()
        let pickerInterrupt = enableState.applyStatusUpdate(
            previous: readyEmpty,
            latest: requiredEmpty,
            isPicking: true,
            confirmation: nil
        )
        XCTAssertTrue(pickerInterrupt.shouldClosePicker)
        XCTAssertEqual(
            pickerInterrupt.announcement,
            "App selection closed because Screen Time access or preset status changed. Nothing was saved."
        )
        XCTAssertEqual(enableState.transientNotice, .interrupted(.picker))
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))
        XCTAssertEqual(enableState.notices(in: .selectionSection), [.interrupted(.picker)])
        XCTAssertEqual(enableState.notices(in: .hardcoreSection), [.mutationFailed(.enable, checkedSinceFailure: true)])
        XCTAssertNil(enableState.handlePickerDismissed(hasValidSelection: false, status: readyEmpty))
        XCTAssertEqual(enableState.transientNotice, .interrupted(.picker))
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))

        // Manual recheck clears picker interruption but preserves earlier unconfirmed enable.
        let checkAfterPickerInterrupt = try XCTUnwrap(enableState.beginManualCheck())
        let checkAfterPickerEffect = enableState.finishManualCheck(
            token: checkAfterPickerInterrupt,
            previous: requiredEmpty,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(60)
        )
        XCTAssertFalse(enableState.isMutating)
        XCTAssertNil(enableState.transientNotice)
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))
        XCTAssertEqual(
            checkAfterPickerEffect.announcement,
            "Checked. Ready to choose an app. Earlier enable change wasn’t confirmed."
        )

        // Review interruption coexists distinctly with unconfirmed enable in the Hardcore section.
        let reviewInterruptMsg = enableState.recordReviewInterruption()
        XCTAssertEqual(
            reviewInterruptMsg,
            "Confirmation was interrupted because Screen Time access or preset status changed. Nothing was saved."
        )
        XCTAssertEqual(enableState.transientNotice, .interrupted(.review))
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))
        XCTAssertEqual(
            enableState.notices(in: .hardcoreSection),
            [.mutationFailed(.enable, checkedSinceFailure: true), .interrupted(.review)]
        )
        XCTAssertEqual(enableState.notices(in: .hardcoreSection).map(\.isError), [true, false])
        XCTAssertEqual(
            Set(enableState.notices(in: .hardcoreSection).map(\.accessibilityIdentifier)).count,
            2
        )

        // Manual recheck clears review interruption while preserving unconfirmed enable.
        let checkAfterReviewInterrupt = try XCTUnwrap(enableState.beginManualCheck())
        let checkAfterReviewEffect = enableState.finishManualCheck(
            token: checkAfterReviewInterrupt,
            previous: readyEmpty,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(120)
        )
        XCTAssertNil(enableState.transientNotice)
        XCTAssertEqual(enableState.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))
        XCTAssertEqual(
            checkAfterReviewEffect.announcement,
            "Checked. Ready to choose an app. Earlier enable change wasn’t confirmed."
        )

        // Only a subsequent successful save clears the unconfirmed enable notice.
        let retryEnable = try XCTUnwrap(enableState.beginMutation(.enable))
        XCTAssertNil(enableState.finishMutation(token: retryEnable, kind: .enable, succeeded: true))
        XCTAssertNil(enableState.unconfirmedMutationNotice)
        XCTAssertNil(enableState.transientNotice)
        XCTAssertTrue(enableState.notices.isEmpty)

        // Sequence B: Failed disable followed by live confirmation interruption and recheck
        // never erases the unconfirmed disable and updates its checked state cleanly.
        var disableState = InstagramPresetFeedbackState()
        let failedDisableToken = try XCTUnwrap(disableState.beginMutation(.disable))
        _ = disableState.finishMutation(token: failedDisableToken, kind: .disable, succeeded: false)
        XCTAssertEqual(disableState.unconfirmedMutationNotice, .mutationFailed(.disable, checkedSinceFailure: false))

        let disableReview = try XCTUnwrap(
            InstagramPresetConfirmation.prepareDisable(
                owner: owner,
                latest: activeOwner,
                boundary: boundary
            )
        )
        let pollInterrupt = disableState.applyStatusUpdate(
            previous: activeOwner,
            latest: swappedOwner,
            isPicking: false,
            confirmation: disableReview
        )
        XCTAssertTrue(pollInterrupt.shouldCloseConfirmation)
        XCTAssertEqual(disableState.transientNotice, .interrupted(.review))
        XCTAssertEqual(disableState.unconfirmedMutationNotice, .mutationFailed(.disable, checkedSinceFailure: false))
        XCTAssertEqual(
            disableState.notices(in: .hardcoreSection),
            [.mutationFailed(.disable, checkedSinceFailure: false), .interrupted(.review)]
        )
        XCTAssertTrue(disableState.canOpenEmergencyPass)

        let checkAfterDisableInterrupt = try XCTUnwrap(disableState.beginManualCheck())
        let disableRecheckEffect = disableState.finishManualCheck(
            token: checkAfterDisableInterrupt,
            previous: swappedOwner,
            latest: unavailableOwner,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(180)
        )
        XCTAssertFalse(disableState.isMutating)
        XCTAssertTrue(disableState.canOpenEmergencyPass)
        XCTAssertNil(disableState.transientNotice)
        XCTAssertEqual(disableState.unconfirmedMutationNotice, .mutationFailed(.disable, checkedSinceFailure: true))
        XCTAssertFalse(
            try XCTUnwrap(disableState.unconfirmedMutationNotice?.message)
                .localizedCaseInsensitiveContains("tap Check again")
        )
        XCTAssertEqual(
            disableRecheckEffect.announcement,
            "Checked. Protection state unavailable. Earlier disable change wasn’t confirmed."
        )

        // If a manual check itself interrupts an open review, keep both notices and announce once.
        let checkInterruptingReview = try XCTUnwrap(disableState.beginManualCheck())
        let combinedInterruptEffect = disableState.finishManualCheck(
            token: checkInterruptingReview,
            previous: activeOwner,
            latest: unavailableOwner,
            isPicking: false,
            confirmation: disableReview,
            at: checkTime.addingTimeInterval(240)
        )
        XCTAssertTrue(combinedInterruptEffect.shouldCloseConfirmation)
        XCTAssertEqual(disableState.transientNotice, .interrupted(.review))
        XCTAssertEqual(disableState.unconfirmedMutationNotice, .mutationFailed(.disable, checkedSinceFailure: true))
        XCTAssertEqual(
            combinedInterruptEffect.announcement,
            "Checked. Protection state unavailable. Confirmation was interrupted because Screen Time access or preset status changed. Nothing was saved. Earlier disable change wasn’t confirmed."
        )

        // Successful disable clears both the unconfirmed failure and any active review interruption.
        let retryDisable = try XCTUnwrap(disableState.beginMutation(.disable))
        XCTAssertNil(disableState.finishMutation(token: retryDisable, kind: .disable, succeeded: true))
        XCTAssertNil(disableState.unconfirmedMutationNotice)
        XCTAssertNil(disableState.transientNotice)
        XCTAssertTrue(disableState.notices.isEmpty)
    }

    func testMutationSupersedesAutoRefreshIgnoresStaleResultAndEnforcesLocks() throws {
        let owner = UUID()
        let readyEmpty = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )
        let requiredEmpty = InstagramPresetSnapshot(
            access: .required,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Screen Time access required."
        )
        let activeOwner = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let unavailableOwner = InstagramPresetSnapshot(
            access: .unavailable,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Protection state unavailable."
        )

        // 1. Failed enable superseding an in-flight auto-refresh locks out checks/Pass while running
        //    and ignores stale auto-refresh completion both during and after the mutation.
        var state = InstagramPresetFeedbackState()
        let autoToken1 = try XCTUnwrap(state.beginAutoRefresh())
        XCTAssertEqual(state.activity, .autoRefreshing)
        XCTAssertTrue(state.canStartMutation)
        XCTAssertTrue(state.canOpenEmergencyPass)

        let enableToken = try XCTUnwrap(state.beginMutation(.enable))
        XCTAssertEqual(state.activity, .mutating(.enable))
        XCTAssertTrue(state.isMutating)
        XCTAssertTrue(state.isInteractionDisabled)
        XCTAssertTrue(state.isCheckDisabled)
        XCTAssertFalse(state.canStartAutoRefresh)
        XCTAssertFalse(state.canStartManualCheck)
        XCTAssertFalse(state.canStartMutation)
        XCTAssertFalse(state.canOpenEmergencyPass)
        XCTAssertNil(state.beginAutoRefresh())
        XCTAssertNil(state.beginManualCheck())
        XCTAssertNil(state.beginMutation(.disable))

        // Stale auto-refresh arriving mid-mutation cannot interrupt, announce, or mutate notices.
        let staleDuringEnable = state.finishAutoRefresh(
            token: autoToken1,
            previous: readyEmpty,
            latest: requiredEmpty,
            isPicking: true,
            confirmation: nil
        )
        XCTAssertEqual(staleDuringEnable, .ignored)
        XCTAssertEqual(state.activity, .mutating(.enable))
        XCTAssertNil(state.transientNotice)
        XCTAssertNil(state.unconfirmedMutationNotice)

        let enableFailure = state.finishMutation(token: enableToken, kind: .enable, succeeded: false)
        XCTAssertNotNil(enableFailure)
        XCTAssertEqual(state.activity, .idle)
        XCTAssertTrue(state.canOpenEmergencyPass)
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: false))

        // Same stale auto-refresh arriving after mutation finishes is still ignored.
        let staleAfterEnable = state.finishAutoRefresh(
            token: autoToken1,
            previous: readyEmpty,
            latest: requiredEmpty,
            isPicking: true,
            confirmation: nil
        )
        XCTAssertEqual(staleAfterEnable, .ignored)
        XCTAssertNil(state.transientNotice)
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: false))

        // 2. Successful disable superseding auto-refresh ignores stale result and clears notices cleanly.
        let disableReview = try XCTUnwrap(
            InstagramPresetConfirmation.prepareDisable(
                owner: owner,
                latest: activeOwner,
                boundary: boundary
            )
        )
        let autoToken2 = try XCTUnwrap(state.beginAutoRefresh())
        let disableToken = try XCTUnwrap(state.beginMutation(.disable))
        let staleDuringDisable = state.finishAutoRefresh(
            token: autoToken2,
            previous: activeOwner,
            latest: unavailableOwner,
            isPicking: false,
            confirmation: disableReview
        )
        XCTAssertEqual(staleDuringDisable, .ignored)
        XCTAssertEqual(state.activity, .mutating(.disable))

        XCTAssertNil(state.finishMutation(token: disableToken, kind: .disable, succeeded: true))
        XCTAssertEqual(state.activity, .idle)
        XCTAssertTrue(state.canOpenEmergencyPass)
        XCTAssertTrue(state.notices.isEmpty)

        let staleAfterDisable = state.finishAutoRefresh(
            token: autoToken2,
            previous: activeOwner,
            latest: unavailableOwner,
            isPicking: false,
            confirmation: disableReview
        )
        XCTAssertEqual(staleAfterDisable, .ignored)
        XCTAssertTrue(state.notices.isEmpty)

        // 3. Delete superseding auto-refresh ignores stale result and restores Pass access after completion.
        let autoToken3 = try XCTUnwrap(state.beginAutoRefresh())
        let deleteToken = try XCTUnwrap(state.beginMutation(.delete))
        XCTAssertFalse(state.canOpenEmergencyPass)
        let staleDuringDelete = state.finishAutoRefresh(
            token: autoToken3,
            previous: activeOwner,
            latest: unavailableOwner,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertEqual(staleDuringDelete, .ignored)
        let deleteEffect = state.finishDelete(token: deleteToken, outcome: .unavailable)
        XCTAssertFalse(deleteEffect.opensDeletionGuard)
        XCTAssertTrue(state.canOpenEmergencyPass)
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.delete, checkedSinceFailure: false))
    }

    func testModalDismissalFeedbackFocusAvoidsDuplicateAndStaleAnnouncements() throws {
        let owner = UUID()
        let readyEmpty = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )
        let requiredEmpty = InstagramPresetSnapshot(
            access: .required,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Screen Time access required."
        )
        let savedActive = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )

        // 1. Programmatic picker interruption defers focus until dismissal without duplicate announcement.
        var state = InstagramPresetFeedbackState()
        state.beginPicking()
        let pickerEffect = state.applyStatusUpdate(
            previous: readyEmpty,
            latest: requiredEmpty,
            isPicking: true,
            confirmation: nil
        )
        XCTAssertTrue(pickerEffect.shouldClosePicker)
        let whileClosing = state.resolveDelivery(
            for: pickerEffect,
            closingModal: true,
            modalPresented: false
        )
        XCTAssertEqual(whileClosing, .none)
        XCTAssertTrue(state.hasPendingModalFeedback)

        // Suppressed picker dismissal preserves notice; post-dismiss consumption focuses once only.
        XCTAssertNil(state.handlePickerDismissed(hasValidSelection: false, status: readyEmpty))
        let afterPickerDismiss = state.consumePendingModalFeedback(modalPresented: false)
        XCTAssertEqual(
            afterPickerDismiss,
            .init(focusNotice: .interrupted(.picker), announcement: nil)
        )
        XCTAssertFalse(state.hasPendingModalFeedback)
        XCTAssertEqual(state.consumePendingModalFeedback(modalPresented: false), .none)

        // 2. Staged interruption cleared before modal dismissal never emits stale focus or announcement.
        let disableReview = try XCTUnwrap(
            InstagramPresetConfirmation.prepareDisable(
                owner: owner,
                latest: savedActive,
                boundary: boundary
            )
        )
        let reviewEffect = state.applyStatusUpdate(
            previous: savedActive,
            latest: requiredEmpty,
            isPicking: false,
            confirmation: disableReview
        )
        XCTAssertTrue(reviewEffect.shouldCloseConfirmation)
        XCTAssertEqual(
            state.resolveDelivery(for: reviewEffect, closingModal: true, modalPresented: false),
            .none
        )
        XCTAssertTrue(state.hasPendingModalFeedback)

        // Manual check clears .interrupted(.review) before modal dismissal callback arrives.
        let checkToken = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: checkToken,
            previous: requiredEmpty,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertNil(state.transientNotice)
        XCTAssertEqual(state.consumePendingModalFeedback(modalPresented: false), .none)
        XCTAssertFalse(state.hasPendingModalFeedback)

        // 3. Invalid selection after user dismissal focuses once without duplicate announcement,
        //    and stale focus-generation checks reject cleared or superseded notices.
        state.beginPicking()
        let invalidMsg = state.handlePickerDismissed(hasValidSelection: false, status: readyEmpty)
        XCTAssertEqual(invalidMsg, "Choose one app and remove all categories and websites.")
        let invalidDelivery = state.scheduleNoticeFocus(.invalidSelection, deferUntilModalDismissed: false)
        XCTAssertEqual(invalidDelivery, .init(focusNotice: .invalidSelection, announcement: nil))
        let invalidGen = state.focusRequestGeneration
        XCTAssertTrue(state.canApplyFocus(for: .invalidSelection, generation: invalidGen))

        // Poll making invalidSelection obsolete invalidates pending focus before it can land.
        let obsoletePoll = state.applyStatusUpdate(
            previous: readyEmpty,
            latest: savedActive,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertNil(obsoletePoll.announcement)
        XCTAssertFalse(state.canApplyFocus(for: .invalidSelection, generation: invalidGen))

        // Superseding focus request invalidates an older focus generation even if notice still exists.
        _ = state.recordReviewInterruption()
        let firstReviewDelivery = state.scheduleNoticeFocus(.interrupted(.review), deferUntilModalDismissed: false)
        XCTAssertEqual(firstReviewDelivery, .init(focusNotice: .interrupted(.review), announcement: nil))
        let firstReviewGen = state.focusRequestGeneration
        _ = state.scheduleNoticeFocus(.interrupted(.review), deferUntilModalDismissed: false)
        XCTAssertFalse(state.canApplyFocus(for: .interrupted(.review), generation: firstReviewGen))
        XCTAssertTrue(state.canApplyFocus(for: .interrupted(.review), generation: state.focusRequestGeneration))
    }

    func testConfirmationDuringManualCheckInterruptsWithoutDiscardingOrDoubleSaving() throws {
        let owner = UUID()
        let readyEmpty = InstagramPresetSnapshot(
            access: .ready,
            id: nil,
            disabled: false,
            hasToken: false,
            message: "Ready to choose an app."
        )
        let activeOwner = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )

        var state = InstagramPresetFeedbackState()

        // Seed an earlier unconfirmed enable to confirm it stays preserved too.
        let failedToken = try XCTUnwrap(state.beginMutation(.enable))
        _ = state.finishMutation(token: failedToken, kind: .enable, succeeded: false)
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: false))

        let review = try XCTUnwrap(
            InstagramPresetConfirmation.prepareEnable(
                prior: readyEmpty,
                latest: readyEmpty,
                boundary: boundary,
                encodedSelection: Data([0x01, 0x02])
            )
        )

        // Manual check starts before user taps Confirm on the alert.
        let checkToken1 = try XCTUnwrap(state.beginManualCheck())
        XCTAssertTrue(state.isCheckingManually)

        let decision = state.evaluateConfirmationCommit(
            confirmationID: review.id,
            modalClosing: true,
            modalPresented: false
        )
        XCTAssertEqual(decision, .interruptedByManualCheck(.none))
        XCTAssertFalse(state.isMutating)
        XCTAssertTrue(state.isCheckingManually)
        XCTAssertEqual(state.transientNotice, .interrupted(.review))
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: false))

        // Duplicate tap on the same confirmation ID is strictly ignored (never replays or double-saves).
        XCTAssertEqual(
            state.evaluateConfirmationCommit(
                confirmationID: review.id,
                modalClosing: false,
                modalPresented: false
            ),
            .ignore
        )

        // Alert dismissal delivers focus on .interrupted(.review) once.
        XCTAssertEqual(
            state.consumePendingModalFeedback(modalPresented: false),
            .init(focusNotice: .interrupted(.review), announcement: nil)
        )

        // Finishing the in-flight manual check does NOT immediately wipe the interruption recorded
        // during that check, updates unconfirmed failure to checked, and does not duplicate speech.
        let checkDone1 = state.finishManualCheck(
            token: checkToken1,
            previous: readyEmpty,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil,
            at: checkTime
        )
        XCTAssertTrue(checkDone1.applied)
        XCTAssertEqual(state.transientNotice, .interrupted(.review))
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))
        XCTAssertEqual(
            checkDone1.announcement,
            "Checked. Ready to choose an app. Earlier enable change wasn’t confirmed."
        )

        // A later manual check clears the interruption while keeping the unconfirmed failure.
        let checkToken2 = try XCTUnwrap(state.beginManualCheck())
        _ = state.finishManualCheck(
            token: checkToken2,
            previous: readyEmpty,
            latest: readyEmpty,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(60)
        )
        XCTAssertNil(state.transientNotice)
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.enable, checkedSinceFailure: true))

        // Idle commit proceeds once; duplicate commit of same confirmation ID or while mutating is ignored.
        let disableReview = try XCTUnwrap(
            InstagramPresetConfirmation.prepareDisable(
                owner: owner,
                latest: activeOwner,
                boundary: boundary
            )
        )
        XCTAssertEqual(
            state.evaluateConfirmationCommit(
                confirmationID: disableReview.id,
                modalClosing: false,
                modalPresented: false
            ),
            .proceed
        )
        XCTAssertEqual(
            state.evaluateConfirmationCommit(
                confirmationID: disableReview.id,
                modalClosing: false,
                modalPresented: false
            ),
            .ignore
        )

        let mutationToken = try XCTUnwrap(state.beginMutation(.disable))
        XCTAssertEqual(
            state.evaluateConfirmationCommit(
                confirmationID: UUID(),
                modalClosing: false,
                modalPresented: false
            ),
            .ignore
        )
        XCTAssertNil(state.finishMutation(token: mutationToken, kind: .disable, succeeded: true))
        XCTAssertTrue(state.notices.isEmpty)
    }

    func testFinishDeleteBlockedClearsStaleTransientAndDisabledOnlyAvoidsFailedEnableCertainty() throws {
        // 1. finishDelete(.deletionBlocked) clears stale transient notice while preserving failed enable.
        var blockedState = InstagramPresetFeedbackState()
        let failedEnable1 = try XCTUnwrap(blockedState.beginMutation(.enable))
        _ = blockedState.finishMutation(token: failedEnable1, kind: .enable, succeeded: false)
        _ = blockedState.recordReviewInterruption()
        XCTAssertEqual(
            blockedState.notices(in: .hardcoreSection),
            [.mutationFailed(.enable, checkedSinceFailure: false), .interrupted(.review)]
        )

        let deleteBlockedToken = try XCTUnwrap(blockedState.beginMutation(.delete))
        let blockedEffect = blockedState.finishDelete(
            token: deleteBlockedToken,
            outcome: .deletionBlocked(blockers: [], nextOpportunity: boundary, hasOpenEnded: false)
        )
        XCTAssertTrue(blockedEffect.opensDeletionGuard)
        XCTAssertNil(blockedEffect.announcement)
        XCTAssertNil(blockedState.transientNotice)
        XCTAssertEqual(
            blockedState.unconfirmedMutationNotice,
            .mutationFailed(.enable, checkedSinceFailure: false)
        )
        XCTAssertEqual(
            blockedState.notices(in: .hardcoreSection),
            [.mutationFailed(.enable, checkedSinceFailure: false)]
        )

        // 2. finishDelete(.disabledOnly) after failed enable avoids contradictory "Nothing was saved"
        //    certainty while keeping the unconfirmed enable visible alongside deleteRequiresDisable.
        var disabledOnlyState = InstagramPresetFeedbackState()
        let failedEnable2 = try XCTUnwrap(disabledOnlyState.beginMutation(.enable))
        _ = disabledOnlyState.finishMutation(token: failedEnable2, kind: .enable, succeeded: false)
        XCTAssertFalse(
            try XCTUnwrap(disabledOnlyState.unconfirmedMutationNotice?.message)
                .localizedCaseInsensitiveContains("Nothing was saved")
        )

        let deleteDisabledOnlyToken = try XCTUnwrap(disabledOnlyState.beginMutation(.delete))
        let disabledOnlyEffect = disabledOnlyState.finishDelete(
            token: deleteDisabledOnlyToken,
            outcome: .disabledOnly
        )
        XCTAssertFalse(disabledOnlyEffect.opensDeletionGuard)
        XCTAssertEqual(
            disabledOnlyEffect.announcement,
            "Turn off the Instagram preset first, then delete it once protection has ended."
        )
        XCTAssertEqual(disabledOnlyState.transientNotice, .deleteRequiresDisable)
        XCTAssertEqual(
            disabledOnlyState.unconfirmedMutationNotice,
            .mutationFailed(.enable, checkedSinceFailure: true)
        )
        let retainedMsg = try XCTUnwrap(disabledOnlyState.unconfirmedMutationNotice?.message)
        XCTAssertFalse(retainedMsg.localizedCaseInsensitiveContains("Nothing was saved"))
        XCTAssertFalse(retainedMsg.localizedCaseInsensitiveContains("Couldn’t enable"))
        XCTAssertTrue(retainedMsg.localizedCaseInsensitiveContains("wasn’t confirmed"))
        XCTAssertEqual(
            disabledOnlyState.notices(in: .hardcoreSection),
            [.mutationFailed(.enable, checkedSinceFailure: true), .deleteRequiresDisable]
        )

        // 3. Control: failed disable + finishDelete(.disabledOnly) keeps failed disable intact,
        //    and failed delete + finishDelete(.deletionBlocked) clears both stale notices.
        var disableControl = InstagramPresetFeedbackState()
        let failedDisable = try XCTUnwrap(disableControl.beginMutation(.disable))
        _ = disableControl.finishMutation(token: failedDisable, kind: .disable, succeeded: false)
        let delToken = try XCTUnwrap(disableControl.beginMutation(.delete))
        _ = disableControl.finishDelete(token: delToken, outcome: .disabledOnly)
        XCTAssertEqual(
            disableControl.unconfirmedMutationNotice,
            .mutationFailed(.disable, checkedSinceFailure: false)
        )
        XCTAssertEqual(disableControl.transientNotice, .deleteRequiresDisable)

        var deleteControl = InstagramPresetFeedbackState()
        let failedDelete = try XCTUnwrap(deleteControl.beginMutation(.delete))
        _ = deleteControl.finishDelete(token: failedDelete, outcome: .unavailable)
        _ = deleteControl.recordReviewInterruption()
        let blockedRetry = try XCTUnwrap(deleteControl.beginMutation(.delete))
        _ = deleteControl.finishDelete(
            token: blockedRetry,
            outcome: .deletionBlocked(blockers: [], nextOpportunity: boundary, hasOpenEnded: false)
        )
        XCTAssertNil(deleteControl.unconfirmedMutationNotice)
        XCTAssertNil(deleteControl.transientNotice)
        XCTAssertTrue(deleteControl.notices.isEmpty)
    }

    func testBehindSheetManualAnnouncementSuppressedAndPassAppliedRefreshCoalesces() throws {
        let owner = UUID()
        let activeOwner = InstagramPresetSnapshot(
            access: .ready,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Five-minute usage limit scheduled."
        )
        let passUnavailable = InstagramPresetSnapshot(
            access: .unavailable,
            id: owner,
            disabled: false,
            hasToken: true,
            message: "Emergency Pass active."
        )

        var state = InstagramPresetFeedbackState()

        // Seed an unconfirmed disable to verify it updates cleanly even when behind a sheet.
        let failedDisable = try XCTUnwrap(state.beginMutation(.disable))
        _ = state.finishMutation(token: failedDisable, kind: .disable, succeeded: false)

        // Manual check starts; Emergency Pass remains reachable during manual check.
        let manualToken = try XCTUnwrap(state.beginManualCheck())
        XCTAssertTrue(state.isCheckingManually)
        XCTAssertTrue(state.canOpenEmergencyPass)

        // Pass applied while manual check is in flight coalesces to one follow-up auto-refresh.
        XCTAssertNil(state.requestCoalescedAutoRefresh())
        XCTAssertTrue(state.hasPendingCoalescedAutoRefresh)
        XCTAssertNil(state.requestCoalescedAutoRefresh())
        XCTAssertTrue(state.hasPendingCoalescedAutoRefresh)
        XCTAssertEqual(state.activity, .manualChecking)

        // Manual check finishes while behind Emergency Pass sheet: state updates, announcement suppressed.
        let behindSheetEffect = state.finishManualCheck(
            token: manualToken,
            previous: activeOwner,
            latest: activeOwner,
            isPicking: false,
            confirmation: nil,
            at: checkTime,
            suppressAnnouncement: true
        )
        XCTAssertTrue(behindSheetEffect.applied)
        XCTAssertNil(behindSheetEffect.announcement)
        XCTAssertEqual(
            state.resolveDelivery(for: behindSheetEffect, closingModal: false, modalPresented: true),
            .none
        )
        XCTAssertEqual(state.checkFeedback, .completed(access: .ready, at: checkTime))
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.disable, checkedSinceFailure: true))

        // Duplicate delivery of manual token is ignored and does not trigger anything extra.
        let duplicateManual = state.finishManualCheck(
            token: manualToken,
            previous: activeOwner,
            latest: activeOwner,
            isPicking: false,
            confirmation: nil,
            at: checkTime.addingTimeInterval(2),
            suppressAnnouncement: true
        )
        XCTAssertEqual(duplicateManual, .ignored)

        // Exactly one coalesced auto-refresh launches after manual check finishes.
        let coalescedToken = try XCTUnwrap(state.beginCoalescedAutoRefreshIfNeeded())
        XCTAssertFalse(state.hasPendingCoalescedAutoRefresh)
        XCTAssertNil(state.beginCoalescedAutoRefreshIfNeeded())
        XCTAssertEqual(state.activity, .autoRefreshing)
        XCTAssertTrue(state.canOpenEmergencyPass)

        // Coalesced auto-refresh applies post-Pass status silently and invalidates obsolete checkFeedback.
        let coalescedEffect = state.finishAutoRefresh(
            token: coalescedToken,
            previous: activeOwner,
            latest: passUnavailable,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(coalescedEffect.applied)
        XCTAssertNil(coalescedEffect.announcement)
        XCTAssertEqual(state.activity, .idle)
        XCTAssertEqual(state.checkFeedback, .idle)
        XCTAssertEqual(state.unconfirmedMutationNotice, .mutationFailed(.disable, checkedSinceFailure: true))

        // Control: when idle, Pass-applied refresh starts immediately without deferring.
        let immediateToken = try XCTUnwrap(state.requestCoalescedAutoRefresh())
        XCTAssertFalse(state.hasPendingCoalescedAutoRefresh)
        XCTAssertEqual(state.activity, .autoRefreshing)
        let immediateEffect = state.finishAutoRefresh(
            token: immediateToken,
            previous: passUnavailable,
            latest: passUnavailable,
            isPicking: false,
            confirmation: nil
        )
        XCTAssertTrue(immediateEffect.applied)
        XCTAssertNil(immediateEffect.announcement)
    }
}

extension FlintInstagramPresetFeedbackTests {
    func testDisabledPresetCannotBorrowAnUnrelatedPickerSelection() throws {
        let saved = UUID()
        let missing = InstagramPresetSnapshot(access: .ready, id: saved, disabled: true, hasToken: false)
        let intact = InstagramPresetSnapshot(access: .ready, id: saved, disabled: true, hasToken: true)
        let draft = Data([1])
        XCTAssertFalse(missing.canEnable(hasSelectedApp: true))
        XCTAssertTrue(intact.canEnable(hasSelectedApp: false))
        XCTAssertNil(InstagramPresetConfirmation.prepareEnable(
            prior: missing, latest: missing, boundary: boundary, encodedSelection: draft))
        let review = try XCTUnwrap(InstagramPresetConfirmation.prepareEnable(
            prior: intact, latest: intact, boundary: boundary, encodedSelection: draft))
        XCTAssertFalse(review.canCommit(against: missing, currentBoundary: boundary))
    }

    func testDeleteGuidanceClearsWhenPresetChangesWhilePolling() throws {
        let current = InstagramPresetSnapshot(access: .ready, id: UUID(), hasToken: true)
        for latest in [
            InstagramPresetSnapshot(access: .ready, id: current.id, disabled: true, hasToken: true),
            InstagramPresetSnapshot(access: .ready),
            InstagramPresetSnapshot(access: .ready, id: UUID(), hasToken: true),
            InstagramPresetSnapshot(access: .unavailable)
        ] {
            var state = InstagramPresetFeedbackState()
            let token = try XCTUnwrap(state.beginMutation(.delete))
            _ = state.finishDelete(token: token, outcome: .disabledOnly)
            _ = state.applyStatusUpdate(previous: current, latest: current, isPicking: false, confirmation: nil)
            XCTAssertEqual(state.transientNotice, .deleteRequiresDisable)
            let effect = state.applyStatusUpdate(previous: current, latest: latest, isPicking: false, confirmation: nil)
            XCTAssertNil(state.transientNotice)
            XCTAssertNil(effect.announcement)
        }
    }
}

extension FlintInstagramPresetFeedbackTests {
    @MainActor
    func testCheckRowFitsCompactWidthsAndGrowsForAccessibility() throws {
        for (width, scheme) in [(CGFloat(303), ColorScheme.light), (330, .dark)] {
            for access in [InstagramAccess.required, .unavailable, .ready] {
                let state = InstagramPresetFeedbackState.CheckFeedback.completed(access: access, at: checkTime)
                var standardHeight: CGFloat = 0
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let row = InstagramPresetCheckRow(feedback: state, checkAgain: {})
                        .environment(\.dynamicTypeSize, size)
                        .environment(\.colorScheme, scheme)
                    let measured = UIHostingController(rootView: row)
                        .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                    XCTAssertLessThanOrEqual(measured.width, width + 0.5)
                    XCTAssertGreaterThanOrEqual(measured.height, 44)
                    if size == .large { standardHeight = measured.height }
                    else { XCTAssertGreaterThan(measured.height, standardHeight) }
                    guard access == .required else { continue }
                    let fixture = row.frame(width: width, alignment: .leading)
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: fixture)
                    renderer.scale = 2
                    let image = try XCTUnwrap(renderer.uiImage)
                    let attachment = XCTAttachment(image: image, quality: .original)
                    attachment.name = "Flint-PresetCheck-\(Int(width))-\(scheme)-\(size)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
        }
    }
}
