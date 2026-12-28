import SwiftUI
import UIKit
import XCTest
@testable import FlintCore
@testable import Flint

@MainActor
final class FlintAccessibilityBatch3Tests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    private func makeRule(
        id: String = "cd-1",
        name: String = "Instagram",
        usage: Int = 5,
        cooldown: Int = 25,
        enabled: Bool = true,
        removeAfterCooldown: Bool = false
    ) -> FlintUsageCooldownRule {
        let instant = FlintLedgerInstant(wall: now, monotonic: 100, bootID: "boot-1")
        var rule = FlintUsageCooldownRule(
            id: id,
            name: name,
            selectionData: Data(),
            usageMinutes: usage,
            cooldownMinutes: cooldown,
            enabled: enabled,
            now: instant
        )
        rule.removeAfterCooldown = removeAfterCooldown
        return rule
    }

    private func makeStatus(
        for rule: FlintUsageCooldownRule,
        enabled: Bool? = nil,
        cooling: Bool = false,
        cooldownEnd: Date? = nil,
        removeAfterCooldown: Bool = false,
        needsRepair: Bool = false,
        wakeUnavailable: Bool = false,
        usage: Int? = nil,
        cooldown: Int? = nil
    ) -> FlintUsageCooldownRuleStatus {
        FlintUsageCooldownRuleStatus(
            id: rule.id,
            name: rule.name,
            usageMinutes: usage ?? rule.usageMinutes,
            cooldownMinutes: cooldown ?? rule.cooldownMinutes,
            enabled: enabled ?? rule.enabled,
            cooling: cooling,
            cooldownEnd: cooldownEnd,
            removeAfterCooldown: removeAfterCooldown,
            needsRepair: needsRepair,
            wakeUnavailable: wakeUnavailable,
            message: cooling ? "Locked" : "Tracking"
        )
    }

    // MARK: - SettingsView (A11Y-P1-09 & A11Y-P2-06)

    func testSettingsCheckAccessibilityLabelPrefixesStatusClearly() {
        XCTAssertEqual(
            SettingsAccessibilityHelpers.checkAccessibilityLabel(ok: true, text: "Screen Time access allowed"),
            "OK: Screen Time access allowed"
        )
        XCTAssertEqual(
            SettingsAccessibilityHelpers.checkAccessibilityLabel(ok: false, text: "Screen Time access denied or revoked"),
            "Needs attention: Screen Time access denied or revoked"
        )
    }

    func testSettingsRecheckAnnouncementMatchesVisibleHeadlineAndNeverContradictsAuthState() {
        let until = now.addingTimeInterval(1_800)

        XCTAssertNil(
            SettingsAccessibilityHelpers.recheckAnnouncement(
                recovery: nil,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Unresolved checking state must not post a premature announcement"
        )

        XCTAssertEqual(
            SettingsAccessibilityHelpers.recheckAnnouncement(
                recovery: .enforcing,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Protection is healthy"
        )

        XCTAssertEqual(
            SettingsAccessibilityHelpers.recheckAnnouncement(
                recovery: .enforcing,
                evidenceHealthy: false,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Protection needs attention"
        )

        // Even if evidenceHealthy were mistakenly true while Screen Time is off,
        // the announcement must never claim protection is healthy.
        let denied = SettingsAccessibilityHelpers.recheckAnnouncement(
            recovery: .enforcing,
            evidenceHealthy: true,
            allowsScreenTime: false,
            authorizationCopy: "Screen Time access denied or revoked"
        )
        XCTAssertEqual(denied, "Protection needs attention. Screen Time access denied or revoked.")
        XCTAssertFalse(denied?.contains("healthy") == true)

        XCTAssertEqual(
            SettingsAccessibilityHelpers.recheckAnnouncement(
                recovery: .paused(until),
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Protection paused for recovery"
        )

        XCTAssertEqual(
            SettingsAccessibilityHelpers.recheckAnnouncement(
                recovery: .paused(until),
                evidenceHealthy: false,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Recovery active · Needs attention"
        )

        XCTAssertEqual(
            SettingsAccessibilityHelpers.recheckAnnouncement(
                recovery: .applying,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Recovery needs to finish"
        )

        XCTAssertEqual(
            SettingsAccessibilityHelpers.recheckAnnouncement(
                recovery: .unavailable,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Protection state unavailable"
        )
    }

    func testSettingsOpenSettingsLinkAndHeaderAdaptWithoutOverflowAt375ptAX5() {
        XCTAssertEqual(SettingsAccessibilityHelpers.openSettingsCornerRadius(accessibilitySize: false), 22)
        XCTAssertEqual(SettingsAccessibilityHelpers.openSettingsCornerRadius(accessibilitySize: true), 18)
        XCTAssertEqual(
            SettingsAccessibilityHelpers.openSettingsCornerRadius(accessibilitySize: true),
            GhostButtonStyle.cornerRadius(for: 44, accessibilitySize: true)
        )

        let url = URL(string: "app-settings:")!
        let openSettingsLink = SettingsOpenSettingsLink(url: url)
        for width: CGFloat in [240, 311, 343] {
            let regular = measure(openSettingsLink, width: width, size: .large)
            let ax5 = measure(openSettingsLink, width: width, size: .accessibility5)
            XCTAssertGreaterThanOrEqual(regular.height, 44)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(regular.width, width + 0.5)
            XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
        }

        let header = SettingsYouHeader()
        for width: CGFloat in [311, 343] {
            let regular = measure(header, width: width, size: .large)
            let ax5 = measure(header, width: width, size: .accessibility5)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(regular.width, width + 0.5)
            XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
        }
    }

    func testSettingsRecheckAnnouncementGateHandlesSupersededRefreshAndOffScreenCancellation() {
        let enforcingStatus = FlintEmergencyPassStatus(
            pass: FlintPassStatus(eligibility: .available, recoveryRemaining: 0),
            nextAvailableAt: nil,
            recoveryUntil: nil,
            recovery: nil,
            timeUncertain: false
        )
        let recoveryUntil = now.addingTimeInterval(1_800)
        let recoveringStatus = FlintEmergencyPassStatus(
            pass: FlintPassStatus(eligibility: .coolingDown(remaining: 7 * 86_400), recoveryRemaining: 1_800),
            nextAvailableAt: nil,
            recoveryUntil: recoveryUntil,
            recovery: nil,
            timeUncertain: false
        )

        // Automatic refresh without manual recheck never announces.
        var autoGate = SettingsRecheckAnnouncementGate()
        autoGate.appear()
        var autoRefresh = EmergencyPassRefreshState()
        let autoReq = autoRefresh.beginRefresh()
        let autoApplied = autoRefresh.finishRefresh(enforcingStatus, id: autoReq)
        XCTAssertNil(
            autoGate.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: autoApplied,
                isCheckInProgress: autoRefresh.isCheckInProgress,
                isTaskCancelled: false,
                recovery: autoRefresh.recovery(at: now),
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            )
        )

        // Order A: concurrent refresh() supersedes recheckProtection() during await displayStatus(),
        // recheck finishes first (applied == false), winning refresh finishes second and announces once.
        var gateA = SettingsRecheckAnnouncementGate()
        gateA.appear()
        var stateA = EmergencyPassRefreshState()
        XCTAssertTrue(stateA.beginRecheck())
        gateA.markManualRecheckStarted()
        let recheckReqA = stateA.beginRefresh()
        let winningReqA = stateA.beginRefresh()

        let staleAppliedA = stateA.finishRefresh(enforcingStatus, id: recheckReqA)
        XCTAssertFalse(staleAppliedA)
        stateA.finishRecheck()
        XCTAssertTrue(stateA.isCheckInProgress)
        XCTAssertNil(
            gateA.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: true,
                isCheckInProgress: stateA.isCheckInProgress,
                isTaskCancelled: false,
                recovery: stateA.recovery(at: now),
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Must wait until the superseding refresh settles"
        )
        XCTAssertTrue(gateA.pendingRecheckAnnouncement)

        let winningAppliedA = stateA.finishRefresh(recoveringStatus, id: winningReqA)
        XCTAssertTrue(winningAppliedA)
        XCTAssertFalse(stateA.isCheckInProgress)
        XCTAssertEqual(
            gateA.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: winningAppliedA,
                isCheckInProgress: stateA.isCheckInProgress,
                isTaskCancelled: false,
                recovery: stateA.recovery(at: now),
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Protection paused for recovery"
        )
        XCTAssertFalse(gateA.pendingRecheckAnnouncement)
        // Subsequent refresh must not double-announce.
        XCTAssertNil(
            gateA.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: true,
                isCheckInProgress: false,
                isTaskCancelled: false,
                recovery: stateA.recovery(at: now),
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            )
        )

        // Order B: superseding refresh() finishes while isRechecking is still true,
        // then recheck finishes and announces once with the winning refresh's status.
        var gateB = SettingsRecheckAnnouncementGate()
        gateB.appear()
        var stateB = EmergencyPassRefreshState()
        XCTAssertTrue(stateB.beginRecheck())
        gateB.markManualRecheckStarted()
        let recheckReqB = stateB.beginRefresh()
        let winningReqB = stateB.beginRefresh()

        let winningAppliedB = stateB.finishRefresh(recoveringStatus, id: winningReqB)
        XCTAssertTrue(winningAppliedB)
        XCTAssertTrue(stateB.isCheckInProgress)
        XCTAssertNil(
            gateB.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: winningAppliedB,
                isCheckInProgress: stateB.isCheckInProgress,
                isTaskCancelled: false,
                recovery: stateB.recovery(at: now),
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            )
        )

        let staleAppliedB = stateB.finishRefresh(enforcingStatus, id: recheckReqB)
        XCTAssertFalse(staleAppliedB)
        stateB.finishRecheck()
        XCTAssertFalse(stateB.isCheckInProgress)
        XCTAssertEqual(
            gateB.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: true,
                isCheckInProgress: stateB.isCheckInProgress,
                isTaskCancelled: false,
                recovery: stateB.recovery(at: now),
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            ),
            "Protection paused for recovery"
        )

        // Cancelled task or stale refresh completion never announces.
        var gateCancel = SettingsRecheckAnnouncementGate()
        gateCancel.appear()
        gateCancel.markManualRecheckStarted()
        XCTAssertNil(
            gateCancel.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: true,
                isCheckInProgress: false,
                isTaskCancelled: true,
                recovery: .enforcing,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            )
        )
        XCTAssertNil(
            gateCancel.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: false,
                isCheckInProgress: false,
                isTaskCancelled: false,
                recovery: .enforcing,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            )
        )

        // Disappearing cancels pending announcement so off-screen or later re-appear never posts stale VO.
        gateCancel.disappear()
        XCTAssertFalse(gateCancel.isVisible)
        XCTAssertFalse(gateCancel.pendingRecheckAnnouncement)
        XCTAssertNil(
            gateCancel.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: true,
                isCheckInProgress: false,
                isTaskCancelled: false,
                recovery: .enforcing,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            )
        )
        gateCancel.appear()
        XCTAssertNil(
            gateCancel.consumeAnnouncementIfReady(
                canAnnounceFromThisCompletion: true,
                isCheckInProgress: false,
                isTaskCancelled: false,
                recovery: .enforcing,
                evidenceHealthy: true,
                allowsScreenTime: true,
                authorizationCopy: "Screen Time access allowed"
            )
        )
    }

    // MARK: - UsageCooldownsView (A11Y-P1-10)

    func testUsageCooldownToggleHintAccuratelyReflectsVisibleActionState() {
        let until = now.addingTimeInterval(900)
        let rule = makeRule(id: "cd-1", name: "Instagram", enabled: true)
        let queuedRule = makeRule(id: "cd-2", name: "X", enabled: true, removeAfterCooldown: true)

        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
                locksToggle: false,
                tone: .metering,
                showsDisableAfterCooldown: false,
                queuedForRemoval: false
            ),
            ""
        )
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
                locksToggle: false,
                tone: .active,
                showsDisableAfterCooldown: true,
                queuedForRemoval: false
            ),
            ""
        )

        // Actively cooling under enforcing gate uses "Locked while cooldown is active..."
        let activeStatus = makeStatus(for: rule, cooling: true, cooldownEnd: until)
        let activeState = FlintUsageCooldownRowState.resolve(rule: rule, status: activeStatus, liveGate: .enforcing)
        XCTAssertEqual(activeState.tone, .active)
        let visibleActionHint = UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
            locksToggle: FlintUsageCooldownRowState.locksToggle(rule: rule, status: activeStatus),
            tone: activeState.tone,
            showsDisableAfterCooldown: FlintUsageCooldownRowState.showsDisableAfterCooldown(
                rule: rule,
                status: activeStatus,
                liveGate: .enforcing
            ),
            queuedForRemoval: false
        )
        XCTAssertEqual(
            visibleActionHint,
            "Locked while cooldown is active. Use Disable after cooldown ends below."
        )

        let activeQueuedStatus = makeStatus(for: queuedRule, cooling: true, cooldownEnd: until, removeAfterCooldown: true)
        let activeQueuedState = FlintUsageCooldownRowState.resolve(rule: queuedRule, status: activeQueuedStatus, liveGate: .enforcing)
        XCTAssertEqual(activeQueuedState.tone, .active)
        let queuedHint = UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
            locksToggle: FlintUsageCooldownRowState.locksToggle(rule: queuedRule, status: activeQueuedStatus),
            tone: activeQueuedState.tone,
            showsDisableAfterCooldown: FlintUsageCooldownRowState.showsDisableAfterCooldown(
                rule: queuedRule,
                status: activeQueuedStatus,
                liveGate: .enforcing
            ),
            queuedForRemoval: true
        )
        XCTAssertEqual(
            queuedHint,
            "Locked while cooldown is active. Set to disable after cooldown ends."
        )
        XCTAssertFalse(
            queuedHint.contains("below"),
            "Must not direct VoiceOver to a hidden button when removal is already queued"
        )

        // Degraded repair/wakeUnavailable states must NOT claim "cooldown is active"
        for degradedStatus in [
            makeStatus(for: rule, cooling: true, cooldownEnd: until, wakeUnavailable: true),
            makeStatus(for: rule, cooling: true, cooldownEnd: until, needsRepair: true)
        ] {
            let rowState = FlintUsageCooldownRowState.resolve(rule: rule, status: degradedStatus, liveGate: .enforcing)
            XCTAssertEqual(rowState.tone, .issue)
            let showsDisable = FlintUsageCooldownRowState.showsDisableAfterCooldown(
                rule: rule,
                status: degradedStatus,
                liveGate: .enforcing
            )
            XCTAssertTrue(showsDisable)
            let hint = UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
                locksToggle: FlintUsageCooldownRowState.locksToggle(rule: rule, status: degradedStatus),
                tone: rowState.tone,
                showsDisableAfterCooldown: showsDisable,
                queuedForRemoval: false
            )
            XCTAssertEqual(
                hint,
                "Locked while cooldown timer is running. Use Disable after cooldown ends below."
            )
            XCTAssertFalse(hint.localizedCaseInsensitiveContains("cooldown is active"))
        }

        // Degraded repair/wakeUnavailable with removal already queued must not say "active" or "below"
        let degradedQueuedStatus = makeStatus(
            for: queuedRule,
            cooling: true,
            cooldownEnd: until,
            removeAfterCooldown: true,
            wakeUnavailable: true
        )
        let degradedQueuedState = FlintUsageCooldownRowState.resolve(rule: queuedRule, status: degradedQueuedStatus, liveGate: .enforcing)
        XCTAssertEqual(degradedQueuedState.tone, .issue)
        let degradedQueuedHint = UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
            locksToggle: FlintUsageCooldownRowState.locksToggle(rule: queuedRule, status: degradedQueuedStatus),
            tone: degradedQueuedState.tone,
            showsDisableAfterCooldown: FlintUsageCooldownRowState.showsDisableAfterCooldown(
                rule: queuedRule,
                status: degradedQueuedStatus,
                liveGate: .enforcing
            ),
            queuedForRemoval: true
        )
        XCTAssertEqual(
            degradedQueuedHint,
            "Locked while a cooldown timer may still be running. Set to disable after cooldown ends."
        )
        XCTAssertFalse(degradedQueuedHint.localizedCaseInsensitiveContains("cooldown is active"))
        XCTAssertFalse(degradedQueuedHint.contains("below"))

        // Non-enforcing liveGates (including queuedForRemoval) must never say "cooldown is active" or "below"
        for gate in [
            FlintLiveProtectionGate.pausedUnauthorized,
            .suspendedRecovery(until: until),
            .unavailable
        ] {
            let unqueuedState = FlintUsageCooldownRowState.resolve(rule: rule, status: activeStatus, liveGate: gate)
            XCTAssertNotEqual(unqueuedState.tone, .active)
            let unqueuedHint = UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
                locksToggle: FlintUsageCooldownRowState.locksToggle(rule: rule, status: activeStatus),
                tone: unqueuedState.tone,
                showsDisableAfterCooldown: FlintUsageCooldownRowState.showsDisableAfterCooldown(
                    rule: rule,
                    status: activeStatus,
                    liveGate: gate
                ),
                queuedForRemoval: false
            )
            XCTAssertEqual(unqueuedHint, "Locked while a cooldown timer may still be running.")
            XCTAssertFalse(unqueuedHint.localizedCaseInsensitiveContains("cooldown is active"))
            XCTAssertFalse(unqueuedHint.contains("below"))

            let queuedGateState = FlintUsageCooldownRowState.resolve(rule: queuedRule, status: activeQueuedStatus, liveGate: gate)
            XCTAssertNotEqual(queuedGateState.tone, .active)
            let queuedGateHint = UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
                locksToggle: FlintUsageCooldownRowState.locksToggle(rule: queuedRule, status: activeQueuedStatus),
                tone: queuedGateState.tone,
                showsDisableAfterCooldown: FlintUsageCooldownRowState.showsDisableAfterCooldown(
                    rule: queuedRule,
                    status: activeQueuedStatus,
                    liveGate: gate
                ),
                queuedForRemoval: true
            )
            XCTAssertEqual(
                queuedGateHint,
                "Locked while a cooldown timer may still be running. Set to disable after cooldown ends."
            )
            XCTAssertFalse(queuedGateHint.localizedCaseInsensitiveContains("cooldown is active"))
            XCTAssertFalse(queuedGateHint.contains("below"))
        }

        // Unvalidated status (cooling == true but cooldownEnd == nil) uses conservative non-active phrasing
        let unvalidatedStatus = makeStatus(for: rule, cooling: true, cooldownEnd: nil)
        let unvalidatedState = FlintUsageCooldownRowState.resolve(rule: rule, status: unvalidatedStatus, liveGate: .enforcing)
        XCTAssertNotEqual(unvalidatedState.tone, .active)
        let conservativeLockHint = UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
            locksToggle: FlintUsageCooldownRowState.locksToggle(rule: rule, status: unvalidatedStatus),
            tone: unvalidatedState.tone,
            showsDisableAfterCooldown: FlintUsageCooldownRowState.showsDisableAfterCooldown(
                rule: rule,
                status: unvalidatedStatus,
                liveGate: .enforcing
            ),
            queuedForRemoval: false
        )
        XCTAssertEqual(
            conservativeLockHint,
            "Locked while a cooldown timer may still be running."
        )
        XCTAssertFalse(conservativeLockHint.localizedCaseInsensitiveContains("cooldown is active"))
        XCTAssertFalse(
            conservativeLockHint.contains("below"),
            "Must not direct VoiceOver to a hidden button when Disable after cooldown ends is not shown"
        )
    }

    func testUsageCooldownCheckAgainAnnouncementMatchesVisibleStateWithoutContradiction() {
        let until = now.addingTimeInterval(900)
        let r1 = makeRule(id: "cd-1", name: "Instagram", enabled: true)
        let r2 = makeRule(id: "cd-2", name: "X", enabled: true)
        let rOff = makeRule(id: "cd-3", name: "News", enabled: false)

        let healthyCapacity = FlintUsageCooldownRegistration.CapacityReport(
            limit: 20, unrelatedCount: 1, steadyOwnedCount: 3,
            singleTransitionPeak: 4, simultaneousAllRulesPeak: 5, currentUnionCount: 4
        )
        let tightCapacity = FlintUsageCooldownRegistration.CapacityReport(
            limit: 20, unrelatedCount: 18, steadyOwnedCount: 3,
            singleTransitionPeak: 4, simultaneousAllRulesPeak: 5, currentUnionCount: 21
        )

        // Read failure takes top priority
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: true,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1],
                statuses: [:],
                capacity: nil
            ),
            "Couldn’t read saved usage cooldowns. Try again."
        )

        // Explicit error takes precedence over gate/rules
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: "  Couldn’t save right now.  ",
                liveGate: .enforcing,
                rules: [r1],
                statuses: [:],
                capacity: healthyCapacity
            ),
            "Couldn’t save right now."
        )

        // Non-enforcing liveGate matches visible banner sentence verbatim
        for gate in [
            FlintLiveProtectionGate.pausedUnauthorized,
            .suspendedRecovery(until: until),
            .unavailable
        ] {
            XCTAssertEqual(
                UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                    readFailed: false,
                    errorMessage: "   ",
                    liveGate: gate,
                    rules: [r1],
                    statuses: [r1.id: makeStatus(for: r1, cooling: true, cooldownEnd: until)],
                    capacity: healthyCapacity
                ),
                gate.statusSentence
            )
        }

        // Empty list with healthy vs tight capacity
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [],
                statuses: [:],
                capacity: healthyCapacity
            ),
            "Checked usage cooldowns. No usage cooldowns set."
        )
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [],
                statuses: [:],
                capacity: tightCapacity
            ),
            "Checked usage cooldowns. No usage cooldowns set. iOS may not be able to run every timer."
        )
        let transitionTightCapacity = FlintUsageCooldownRegistration.CapacityReport(
            limit: 20, unrelatedCount: 19, steadyOwnedCount: 0,
            singleTransitionPeak: 2, simultaneousAllRulesPeak: 2, currentUnionCount: 19
        )
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [],
                statuses: [:],
                capacity: transitionTightCapacity
            ),
            "Checked usage cooldowns. No usage cooldowns set. iOS may not be able to run every timer."
        )

        // Issues (singular / plural / with capacity warning)
        let repairStatus = makeStatus(for: r1, needsRepair: true)
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1],
                statuses: [r1.id: repairStatus],
                capacity: healthyCapacity
            ),
            "Usage cooldowns checked. 1 cooldown needs attention."
        )
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1, r2],
                statuses: [r1.id: repairStatus], // r2 missing status -> also .issue
                capacity: tightCapacity
            ),
            "Usage cooldowns checked. 2 cooldowns need attention. iOS may not be able to run every timer."
        )

        // Capacity warning without row issues
        let metering1 = makeStatus(for: r1)
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1],
                statuses: [r1.id: metering1],
                capacity: tightCapacity
            ),
            "Usage cooldowns checked. iOS may not be able to run every timer."
        )

        // Active cooling (singular / plural)
        let cooling1 = makeStatus(for: r1, cooling: true, cooldownEnd: until)
        let cooling2 = makeStatus(for: r2, cooling: true, cooldownEnd: until)
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1],
                statuses: [r1.id: cooling1],
                capacity: healthyCapacity
            ),
            "Usage cooldowns checked. 1 cooldown is active."
        )
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1, r2],
                statuses: [r1.id: cooling1, r2.id: cooling2],
                capacity: healthyCapacity
            ),
            "Usage cooldowns checked. 2 cooldowns are active."
        )

        // Tracking usage (singular / plural)
        let metering2 = makeStatus(for: r2)
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1],
                statuses: [r1.id: metering1],
                capacity: healthyCapacity
            ),
            "Usage cooldowns checked. 1 cooldown is tracking usage."
        )
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [r1, r2],
                statuses: [r1.id: metering1, r2.id: metering2],
                capacity: healthyCapacity
            ),
            "Usage cooldowns checked. 2 cooldowns are tracking usage."
        )

        // Disabled rule with stale cooling status must still report All cooldowns are off
        let staleOffCooling = makeStatus(for: rOff, enabled: true, cooling: true, cooldownEnd: until)
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: false,
                errorMessage: nil,
                liveGate: .enforcing,
                rules: [rOff],
                statuses: [rOff.id: staleOffCooling],
                capacity: healthyCapacity
            ),
            "Usage cooldowns checked. All cooldowns are off."
        )
    }

    func testUsageCooldownEditorErrorAndPickerAccessibilityHelpers() {
        XCTAssertNil(UsageCooldownAccessibilityHelpers.editorErrorAnnouncement(nil))
        XCTAssertNil(UsageCooldownAccessibilityHelpers.editorErrorAnnouncement(""))
        XCTAssertNil(UsageCooldownAccessibilityHelpers.editorErrorAnnouncement("   \n  "))
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.editorErrorAnnouncement("  Choose at least one app.  "),
            "Choose at least one app."
        )

        // Repeated identical failures always produce distinct announcement events while visible.
        var errorState = UsageCooldownEditorErrorState()
        let first = errorState.recordError("Couldn’t save right now.", isVisible: true)
        let repeated = errorState.recordError("Couldn’t save right now.", isVisible: true)
        XCTAssertNotNil(first)
        XCTAssertNotNil(repeated)
        XCTAssertNotEqual(first, repeated)
        XCTAssertEqual(first?.message, "Couldn’t save right now.")
        XCTAssertEqual(repeated?.message, "Couldn’t save right now.")
        XCTAssertEqual(errorState.errorMessage, "Couldn’t save right now.")

        // Blank or off-screen errors do not produce announcements.
        XCTAssertNil(errorState.recordError("   ", isVisible: true))
        XCTAssertNil(errorState.recordError("Couldn’t delete right now.", isVisible: false))
        XCTAssertEqual(errorState.errorMessage, "Couldn’t delete right now.")

        errorState.clear()
        XCTAssertNil(errorState.errorMessage)
        let afterClear = errorState.recordError("Couldn’t save right now.", isVisible: true)
        XCTAssertNotNil(afterClear)
        XCTAssertGreaterThan(afterClear?.nonce ?? 0, repeated?.nonce ?? 0)

        // Picker hint is gated on editsLocked.
        XCTAssertEqual(
            UsageCooldownAccessibilityHelpers.pickerAccessibilityHint(editsLocked: false),
            "Opens Apple’s picker"
        )
        let lockedPickerHint = UsageCooldownAccessibilityHelpers.pickerAccessibilityHint(editsLocked: true)
        XCTAssertEqual(lockedPickerHint, "Edits are locked.")
        XCTAssertFalse(lockedPickerHint.localizedCaseInsensitiveContains("Opens Apple"))

        XCTAssertFalse(UsageCooldownAccessibilityHelpers.stacksIconBesideTextVertically(for: .large))
        XCTAssertFalse(UsageCooldownAccessibilityHelpers.stacksIconBesideTextVertically(for: .xxxLarge))
        XCTAssertTrue(UsageCooldownAccessibilityHelpers.stacksIconBesideTextVertically(for: .accessibility1))
        XCTAssertTrue(UsageCooldownAccessibilityHelpers.stacksIconBesideTextVertically(for: .accessibility5))
    }

    func testUsageCooldownsViewModelCheckAgainInvokesReconcileAndCompletion() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-a11y-batch3-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var marker: Date?
        let fixedNow = self.now
        let clock = FlintClock(
            now: { fixedNow },
            monotonic: { 100 },
            bootSessionID: { "boot-1" },
            calendar: { Calendar(identifier: .gregorian) }
        )
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: { marker },
            setInitializedMarker: { marker = $0 },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )
        _ = try? ledger.read().get()

        let env = FlintUsageEngineEnvironment(
            ledger: { ledger },
            clock: clock,
            wait: { _ in },
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { [] },
            hasMonitorEvent: { _, _ in false },
            ensureMonitor: { _, _ in true },
            stopMonitors: { _ in },
            applyShield: { _, _ in true },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        let controller = FlintUsageCooldownController(environment: env)
        let reconcileRan = XCTestExpectation(description: "reconcile action ran")
        let finished = XCTestExpectation(description: "checkAgain completion ran")

        let vm = UsageCooldownsViewModel(
            controller: controller,
            reconcileAction: { reconcileRan.fulfill() }
        )
        XCTAssertFalse(vm.readFailed)

        var capturedOutcome: UsageCooldownsViewModel.CheckAgainOutcome?
        vm.checkAgain { outcome in
            capturedOutcome = outcome
            finished.fulfill()
        }

        await fulfillment(of: [reconcileRan, finished], timeout: 3)
        XCTAssertFalse(vm.busy)
        XCTAssertFalse(vm.readFailed)
        XCTAssertEqual(capturedOutcome?.readFailed, false)
        XCTAssertNil(capturedOutcome?.errorMessage)
    }

    func testUsageCooldownsViewModelReadFailedRecoveryClearsErrorAndReconciles() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-a11y-batch3-recover-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var marker: Date?
        let fixedNow = self.now
        let clock = FlintClock(
            now: { fixedNow },
            monotonic: { 100 },
            bootSessionID: { "boot-1" },
            calendar: { Calendar(identifier: .gregorian) }
        )
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: { marker },
            setInitializedMarker: { marker = $0 },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )
        _ = try? ledger.read().get()

        final class Box: @unchecked Sendable {
            var ledger: FlintProtectionLedger?
            var reconcileCount = 0
        }
        let box = Box()

        let env = FlintUsageEngineEnvironment(
            ledger: { box.ledger },
            clock: clock,
            wait: { _ in },
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { [] },
            hasMonitorEvent: { _, _ in false },
            ensureMonitor: { _, _ in true },
            stopMonitors: { _ in },
            applyShield: { _, _ in true },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        let controller = FlintUsageCooldownController(environment: env)
        let reconcileRan = XCTestExpectation(description: "reconcile ran after readFailed recovered")
        let recoveredFinished = XCTestExpectation(description: "recovered checkAgain finished")

        let vm = UsageCooldownsViewModel(
            controller: controller,
            reconcileAction: {
                box.reconcileCount += 1
                reconcileRan.fulfill()
            }
        )
        XCTAssertTrue(vm.readFailed)

        // While still unreadable: clears stale errorMessage and returns readFailed without reconciling.
        vm.errorMessage = "Stale previous error"
        var stillFailedOutcome: UsageCooldownsViewModel.CheckAgainOutcome?
        vm.checkAgain { outcome in
            stillFailedOutcome = outcome
        }
        XCTAssertNil(vm.errorMessage)
        XCTAssertTrue(vm.readFailed)
        XCTAssertEqual(box.reconcileCount, 0)
        XCTAssertEqual(stillFailedOutcome?.readFailed, true)
        XCTAssertNil(stillFailedOutcome?.errorMessage)

        // When storage recovers: clears stale errorMessage AND continues to reconcile.
        box.ledger = ledger
        vm.errorMessage = "Stale error before recovery"
        var recoveredOutcome: UsageCooldownsViewModel.CheckAgainOutcome?
        vm.checkAgain { outcome in
            recoveredOutcome = outcome
            recoveredFinished.fulfill()
        }
        XCTAssertNil(vm.errorMessage)

        await fulfillment(of: [reconcileRan, recoveredFinished], timeout: 3)
        XCTAssertEqual(box.reconcileCount, 1)
        XCTAssertFalse(vm.busy)
        XCTAssertFalse(vm.readFailed)
        XCTAssertEqual(recoveredOutcome?.readFailed, false)
        XCTAssertNil(recoveredOutcome?.errorMessage)
    }

    func testUsageCooldownsViewModelCheckAgainIsolatesConcurrentMutationErrorAndSupportsCancellation() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-a11y-batch3-race-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var marker: Date?
        let fixedNow = self.now
        let clock = FlintClock(
            now: { fixedNow },
            monotonic: { 100 },
            bootSessionID: { "boot-1" },
            calendar: { Calendar(identifier: .gregorian) }
        )
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: { marker },
            setInitializedMarker: { marker = $0 },
            migrate: { $0.importLegacyPass(.absent, at: $1) }
        )
        _ = try? ledger.read().get()

        let env = FlintUsageEngineEnvironment(
            ledger: { ledger },
            clock: clock,
            wait: { _ in },
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { [] },
            hasMonitorEvent: { _, _ in false },
            ensureMonitor: { _, _ in true },
            stopMonitors: { _ in },
            applyShield: { _, _ in true },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        let controller = FlintUsageCooldownController(environment: env)

        // 1. Concurrent mutation error while busy does not leak into CheckAgainOutcome.
        let enteredReconcile = XCTestExpectation(description: "reconcile entered")
        let releaseReconcile = DispatchSemaphore(value: 0)
        let finished = XCTestExpectation(description: "checkAgain completed after concurrent mutation")

        let vm = UsageCooldownsViewModel(
            controller: controller,
            reconcileAction: {
                enteredReconcile.fulfill()
                releaseReconcile.wait()
            }
        )

        var outcome: UsageCooldownsViewModel.CheckAgainOutcome?
        vm.checkAgain { result in
            outcome = result
            finished.fulfill()
        }
        XCTAssertTrue(vm.busy)
        await fulfillment(of: [enteredReconcile], timeout: 2)

        // Trigger a concurrent failing mutation while checkAgain is busy.
        let missingRule = makeRule(id: "missing-rule")
        let deleteResult = vm.delete(missingRule)
        if case .success = deleteResult {
            XCTFail("Deleting a nonexistent rule should fail")
        }
        XCTAssertNotNil(vm.errorMessage)

        releaseReconcile.signal()
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertFalse(vm.busy)
        XCTAssertNotNil(vm.errorMessage, "Concurrent mutation error stays visible in UI")
        XCTAssertNil(outcome?.errorMessage, "checkAgain outcome must stay isolated from concurrent mutation error")

        // 2. Cancelling checkAgain (e.g. onDisappear) suppresses completion and resets busy.
        let enteredSecond = XCTestExpectation(description: "second reconcile entered")
        let releaseSecond = DispatchSemaphore(value: 0)
        let exitedSecond = XCTestExpectation(description: "second reconcile exited")
        let vmCancel = UsageCooldownsViewModel(
            controller: controller,
            reconcileAction: {
                enteredSecond.fulfill()
                releaseSecond.wait()
                exitedSecond.fulfill()
            }
        )
        var cancelledCallbackCalled = false
        vmCancel.checkAgain { _ in
            cancelledCallbackCalled = true
        }
        XCTAssertTrue(vmCancel.busy)
        await fulfillment(of: [enteredSecond], timeout: 2)

        vmCancel.cancelCheckAgain()
        XCTAssertFalse(vmCancel.busy)
        releaseSecond.signal()
        await fulfillment(of: [exitedSecond], timeout: 2)

        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(cancelledCallbackCalled, "Cancelled checkAgain must never fire off-screen completion")
    }
}
