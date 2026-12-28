import XCTest
import SwiftUI
import UIKit
@testable import Flint
@testable import FlintCore

/// SwiftUI view-hosting, zero-I/O cooldown ticking (`EBB-U13d`), VoiceOver spoken formatting
/// (`EBB-S03`), and 375pt Light/Dark Default & AX5 layout tests for Easy Session Break Budget.
@MainActor
final class FlintEasyBreakBudgetUITests: XCTestCase {

    func testEBBU13d_SessionViewModelZeroIO1HzCooldownTickingAndSingleRefreshAtZero() {
        var fakeMono: TimeInterval = 1_000
        var previewCalls = 0
        let session = FlintActiveSession(
            name: "Deep work",
            startedAt: Date().addingTimeInterval(-600),
            endsAt: Date().addingTimeInterval(2_400),
            breakLevel: .easy,
            monitorName: "test-session"
        )
        let vm = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { FlintOrdinaryBreakStatus() },
            breakPreview: {
                previewCalls += 1
                if previewCalls == 1 {
                    return FlintOrdinaryBreakPreview(
                        kind: .easyCooldown(remaining: 10, remainingBreaks: 2),
                        message: "Next break in 00:10 · 2 breaks left",
                        statusLine: "Next break in 00:10 · 2 breaks left",
                        remainingBreaks: 2
                    )
                }
                return FlintOrdinaryBreakPreview(
                    kind: .confirm,
                    message: "Confirm up to 5 minutes of access to this session’s targets. 1 break will remain after this one.",
                    statusLine: "2 breaks left · 5 min each",
                    remainingBreaks: 2
                )
            }
        )
        vm.monotonicNow = { fakeMono }
        vm.refreshBreakStatus()
        XCTAssertEqual(previewCalls, 1)
        XCTAssertEqual(vm.breakCooldownRemaining, 10, accuracy: 0.01)
        XCTAssertEqual(vm.breakCooldownStatusLine, "Next break in 00:10 · 2 breaks left")

        // 9 intermediate 1 Hz ticks -> ZERO storage/preview I/O!
        for step in 1...9 {
            fakeMono += 1
            vm.tick()
            XCTAssertEqual(previewCalls, 1, "Tick \(step) must not invoke storage/preview I/O")
            XCTAssertEqual(vm.breakCooldownRemaining, TimeInterval(10 - step), accuracy: 0.01)
        }

        // 10th tick transitions to 0 -> triggers exactly ONE refreshBreakStatus()!
        fakeMono += 1
        vm.tick()
        XCTAssertEqual(previewCalls, 2)
        XCTAssertEqual(vm.breakCooldownRemaining, 0, accuracy: 0.01)
        XCTAssertNil(vm.breakCooldownStatusLine)
        XCTAssertEqual(vm.breakPreview.kind, .confirm)
        XCTAssertEqual(vm.breakPreview.statusLine, "2 breaks left · 5 min each")
    }

    func testEBBS02_ShortSessionSuppressionAndUntimedNonSuppression() {
        // Finite session with 8 min remaining and 10 min cooldown -> suppressed copy.
        let shortFixture = EasyBreakBudgetPreviewFixture.snapshot(for: .cooldownShortSession)
        let vmShort = SessionViewModel(initialSession: shortFixture.session, observeLifecycle: false)
        vmShort.applyEasyBreakBudgetFixture(shortFixture)
        XCTAssertTrue(vmShort.isBreakCooldownSuppressedBySessionEnd)
        XCTAssertEqual(vmShort.breakCooldownStatusLine, "No more breaks before this session ends")

        // Untimed session (`endsAt == nil`) -> NEVER suppressed!
        let untimed = FlintActiveSession(
            name: "Open focus",
            startedAt: Date().addingTimeInterval(-600),
            endsAt: nil,
            breakLevel: .easy,
            monitorName: "preview"
        )
        let vmUntimed = SessionViewModel(initialSession: untimed, observeLifecycle: false)
        vmUntimed.applyEasyBreakBudgetFixture(EasyBreakBudgetPreviewFixture.Snapshot(
            scenario: .cooldown,
            session: untimed,
            remaining: 0,
            preview: FlintOrdinaryBreakPreview(
                kind: .easyCooldown(remaining: 582, remainingBreaks: 1),
                message: "Next break in 09:42 · 1 break left",
                statusLine: "Next break in 09:42 · 1 break left",
                remainingBreaks: 1
            ),
            breakRemaining: 0,
            isActiveBreak: false,
            pomodoroPhase: nil,
            phaseRemaining: 0
        ))
        XCTAssertFalse(vmUntimed.isBreakCooldownSuppressedBySessionEnd)
        XCTAssertEqual(vmUntimed.breakCooldownStatusLine, "Next break in 09:42 · 1 break left")
    }

    func testEBBS03_SpokenDurationGrammarForSubMinuteSingularAndPlural() {
        XCTAssertEqual(SessionView.spoken(0), "less than 1 minute")
        XCTAssertEqual(SessionView.spoken(42), "less than 1 minute")
        XCTAssertEqual(SessionView.spoken(59), "less than 1 minute")
        XCTAssertEqual(SessionView.spoken(60), "1 minute")
        XCTAssertEqual(SessionView.spoken(65), "1 minute")
        XCTAssertEqual(SessionView.spoken(582), "9 minutes")
        XCTAssertEqual(SessionView.spoken(3_600), "1 hour")
        XCTAssertEqual(SessionView.spoken(3_665), "1 hour 1 minute")
        XCTAssertEqual(SessionView.spoken(7_320), "2 hours 2 minutes")
    }

    func testEBBB2_CooldownAccessibilityLabelAndBreakButtonAccessibilityHint() {
        // Short-session suppression: VoiceOver label must match visible copy & XCUITest contract (no trailing period).
        let shortSnap = EasyBreakBudgetPreviewFixture.snapshot(for: .cooldownShortSession)
        let vmShort = SessionViewModel(initialSession: shortSnap.session, observeLifecycle: false)
        vmShort.applyEasyBreakBudgetFixture(shortSnap)
        let shortView = SessionView(vm: vmShort, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
        XCTAssertEqual(shortView.cooldownAccessibilityLabel, "No more breaks before this session ends")
        XCTAssertEqual(shortView.cooldownAccessibilityLabel, vmShort.breakCooldownStatusLine)

        // Normal cooldown (2 breaks left, 582s -> 9 minutes).
        let cooldownSnap = EasyBreakBudgetPreviewFixture.snapshot(for: .cooldown)
        let vmCooldown = SessionViewModel(initialSession: cooldownSnap.session, observeLifecycle: false)
        vmCooldown.applyEasyBreakBudgetFixture(cooldownSnap)
        let cooldownView = SessionView(vm: vmCooldown, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
        XCTAssertEqual(
            cooldownView.cooldownAccessibilityLabel,
            "Next break available in 9 minutes. 2 breaks left this session."
        )

        // Sub-minute singular cooldown (1 break left, 42s -> "less than 1 minute").
        let subMinuteSnap = EasyBreakBudgetPreviewFixture.Snapshot(
            scenario: .cooldown,
            session: cooldownSnap.session,
            remaining: 25 * 60,
            preview: FlintOrdinaryBreakPreview(
                kind: .easyCooldown(remaining: 42, remainingBreaks: 1),
                message: "Next break in 00:42 · 1 break left",
                statusLine: "Next break in 00:42 · 1 break left",
                remainingBreaks: 1
            ),
            breakRemaining: 0,
            isActiveBreak: false,
            pomodoroPhase: nil,
            phaseRemaining: 0
        )
        let vmSub = SessionViewModel(initialSession: subMinuteSnap.session, observeLifecycle: false)
        vmSub.applyEasyBreakBudgetFixture(subMinuteSnap)
        let subView = SessionView(vm: vmSub, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
        XCTAssertEqual(
            subView.cooldownAccessibilityLabel,
            "Next break available in less than 1 minute. 1 break left this session."
        )

        // breakButtonAccessibilityHint: ready3, ready1, whole-category suffix, and Harder wait fallback.
        let ready3Snap = EasyBreakBudgetPreviewFixture.snapshot(for: .ready3)
        let vmReady3 = SessionViewModel(initialSession: ready3Snap.session, observeLifecycle: false)
        vmReady3.applyEasyBreakBudgetFixture(ready3Snap)
        let ready3View = SessionView(vm: vmReady3, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
        XCTAssertEqual(
            ready3View.breakButtonAccessibilityHint,
            "Up to 5 minutes of access. 3 breaks left this session."
        )

        let ready1Snap = EasyBreakBudgetPreviewFixture.snapshot(for: .ready1)
        let vmReady1 = SessionViewModel(initialSession: ready1Snap.session, observeLifecycle: false)
        vmReady1.applyEasyBreakBudgetFixture(ready1Snap)
        let ready1View = SessionView(vm: vmReady1, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
        XCTAssertEqual(
            ready1View.breakButtonAccessibilityHint,
            "Up to 5 minutes of access. 1 break left this session."
        )

        let catSnap = EasyBreakBudgetPreviewFixture.Snapshot(
            scenario: .ready3,
            session: ready3Snap.session,
            remaining: 25 * 60,
            preview: FlintOrdinaryBreakPreview(
                kind: .confirm,
                message: "Confirm up to 5 minutes of access to this session’s targets. 1 break will remain after this one. Selected categories are released as whole categories.",
                statusLine: "2 breaks left · 5 min each",
                remainingBreaks: 2
            ),
            breakRemaining: 0,
            isActiveBreak: false,
            pomodoroPhase: nil,
            phaseRemaining: 0
        )
        let vmCat = SessionViewModel(initialSession: catSnap.session, observeLifecycle: false)
        vmCat.applyEasyBreakBudgetFixture(catSnap)
        let catView = SessionView(vm: vmCat, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
        XCTAssertEqual(
            catView.breakButtonAccessibilityHint,
            "Up to 5 minutes of access. 2 breaks left this session. Selected categories are released as whole categories."
        )

        let waitSnap = EasyBreakBudgetPreviewFixture.Snapshot(
            scenario: .ready3,
            session: ready3Snap.session,
            remaining: 25 * 60,
            preview: FlintOrdinaryBreakPreview(
                kind: .wait,
                message: "Wait 1 minute, then confirm up to 5 minutes of access.",
                statusLine: nil,
                remainingBreaks: 2
            ),
            breakRemaining: 0,
            isActiveBreak: false,
            pomodoroPhase: nil,
            phaseRemaining: 0
        )
        let vmWait = SessionViewModel(initialSession: waitSnap.session, observeLifecycle: false)
        vmWait.applyEasyBreakBudgetFixture(waitSnap)
        let waitView = SessionView(vm: vmWait, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
        XCTAssertEqual(
            waitView.breakButtonAccessibilityHint,
            "Wait 1 minute, then confirm up to 5 minutes of access."
        )
    }

    func testEBBP2_DefaultMonotonicClockMatchesFlintClockSystem() {
        let vm = SessionViewModel(initialSession: nil, observeLifecycle: false)
        let vmMono = vm.monotonicNow()
        let coreMono = FlintClock.system.monotonic()
        XCTAssertTrue(vmMono.isFinite && vmMono >= 0)
        XCTAssertEqual(vmMono, coreMono, accuracy: 1.0)
    }

    func testEBBP2_PomodoroRestToFocusTransitionTriggersSingleBreakRefreshWithZeroSteadyIO() {
        let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
        let startWall = Date(timeIntervalSince1970: 1_800_000_000)
        let startMono: TimeInterval = 5_000
        var wall = startWall.addingTimeInterval(26 * 60) // Inside Round 1 planned rest [25m, 30m)
        var mono: TimeInterval = startMono + 26 * 60
        var previewCalls = 0
        let fakeClock = FlintClock(
            now: { wall },
            monotonic: { mono },
            bootSessionID: { "boot-pomo" },
            calendar: {
                var c = Calendar(identifier: .gregorian)
                c.timeZone = TimeZone(identifier: "UTC")!
                return c
            }
        )
        let pomo = FlintActiveSession(
            name: "Pomodoro",
            startedAt: startWall,
            endsAt: startWall.addingTimeInterval(plan.totalDuration),
            breakLevel: .easy,
            monitorName: "test-pomo",
            monotonicStart: startMono,
            bootSessionID: "boot-pomo",
            plannedDuration: plan.totalDuration,
            pomodoro: plan
        )
        let vm = SessionViewModel(
            initialSession: pomo,
            observeLifecycle: false,
            breakStatus: { FlintOrdinaryBreakStatus() },
            breakPreview: {
                previewCalls += 1
                // During rest return .unavailable; once back in focus return ready .confirm.
                if mono < startMono + 30 * 60 {
                    return .unavailable
                }
                return FlintOrdinaryBreakPreview(
                    kind: .confirm,
                    message: "Confirm up to 5 minutes of access to this session’s targets. 2 breaks will remain after this one.",
                    statusLine: "3 breaks left · 5 min each",
                    remainingBreaks: 3
                )
            }
        )
        vm.sessionClock = fakeClock
        vm.monotonicNow = { mono }

        // Initial tick enters rest (nil -> .rest) and refreshes once.
        vm.tick()
        XCTAssertTrue(vm.isInPomodoroRest)
        XCTAssertEqual(vm.breakPreview, .unavailable)
        XCTAssertEqual(previewCalls, 1)

        // Steady ticks inside rest -> ZERO storage/preview I/O!
        for _ in 1...4 {
            wall.addTimeInterval(1)
            mono += 1
            vm.tick()
            XCTAssertTrue(vm.isInPomodoroRest)
            XCTAssertEqual(previewCalls, 1)
        }

        // Cross into Round 2 focus (t = 30m 05s) -> transitions .rest -> .focus and refreshes ONCE!
        wall = startWall.addingTimeInterval(30 * 60 + 5)
        mono = startMono + 30 * 60 + 5
        vm.tick()
        XCTAssertFalse(vm.isInPomodoroRest)
        XCTAssertEqual(previewCalls, 2)
        XCTAssertEqual(vm.breakPreview.kind, .confirm)
        XCTAssertEqual(vm.breakPreview.statusLine, "3 breaks left · 5 min each")

        // Steady ticks inside focus -> ZERO storage/preview I/O!
        for _ in 1...4 {
            wall.addTimeInterval(1)
            mono += 1
            vm.tick()
            XCTAssertFalse(vm.isInPomodoroRest)
            XCTAssertEqual(previewCalls, 2)
        }
    }

    func testEBBP2_LocalCooldownClearedOnEmergencyPassAndSessionExpiry() {
        let startWall = Date(timeIntervalSince1970: 1_800_000_000)
        var wall = startWall.addingTimeInterval(60)
        var mono: TimeInterval = 2_060
        let fakeClock = FlintClock(
            now: { wall },
            monotonic: { mono },
            bootSessionID: { "boot-exp" },
            calendar: { Calendar(identifier: .gregorian) }
        )
        let session = FlintActiveSession(
            name: "Deep work",
            startedAt: startWall,
            endsAt: startWall.addingTimeInterval(300),
            breakLevel: .easy,
            monitorName: "test-expiry",
            monotonicStart: 2_000,
            bootSessionID: "boot-exp",
            plannedDuration: 300
        )
        let cooldownPreview = FlintOrdinaryBreakPreview(
            kind: .easyCooldown(remaining: 200, remainingBreaks: 2),
            message: "Next break in 03:20 · 2 breaks left",
            statusLine: "Next break in 03:20 · 2 breaks left",
            remainingBreaks: 2
        )

        // (a) Emergency Pass clears local cooldown fields immediately.
        let vmPass = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { FlintOrdinaryBreakStatus() },
            breakPreview: { cooldownPreview }
        )
        vmPass.monotonicNow = { mono }
        vmPass.refreshBreakStatus()
        XCTAssertEqual(vmPass.breakCooldownRemaining, 200, accuracy: 0.01)
        XCTAssertEqual(vmPass.breakCooldownRemainingCount, 2)
        vmPass.emergencyPassDidApply()
        XCTAssertEqual(vmPass.breakCooldownRemaining, 0, accuracy: 0.001)
        XCTAssertNil(vmPass.breakCooldownRemainingCount)
        XCTAssertNil(vmPass.breakCooldownStatusLine)

        // (b) Logical session expiry in tick() clears local cooldown fields immediately.
        let vmExpiry = SessionViewModel(
            initialSession: session,
            observeLifecycle: false,
            breakStatus: { FlintOrdinaryBreakStatus() },
            breakPreview: { cooldownPreview }
        )
        vmExpiry.sessionClock = fakeClock
        vmExpiry.monotonicNow = { mono }
        vmExpiry.refreshBreakStatus()
        XCTAssertEqual(vmExpiry.breakCooldownRemaining, 200, accuracy: 0.01)
        XCTAssertEqual(vmExpiry.breakCooldownRemainingCount, 2)

        wall = startWall.addingTimeInterval(305)
        mono = 2_305
        vmExpiry.tick()
        XCTAssertNil(vmExpiry.active)
        XCTAssertEqual(vmExpiry.breakCooldownRemaining, 0, accuracy: 0.001)
        XCTAssertNil(vmExpiry.breakCooldownRemainingCount)
        XCTAssertNil(vmExpiry.breakCooldownStatusLine)
    }

    func testEBBP2_VoiceOverTransitionAnnouncementGating() {
        // Reopening SessionView mid-break (before hydration or unchanged ID) never re-announces.
        XCTAssertNil(SessionView.breakTransitionAnnouncement(
            previousID: nil, newID: "g1", hydrated: false,
            resumingBreak: false, recoveryGate: .enforcing, hasActiveSession: true
        ))
        XCTAssertNil(SessionView.breakTransitionAnnouncement(
            previousID: "g1", newID: "g1", hydrated: true,
            resumingBreak: false, recoveryGate: .enforcing, hasActiveSession: true
        ))

        // Live break start after hydration announces once.
        XCTAssertEqual(
            SessionView.breakTransitionAnnouncement(
                previousID: nil, newID: "g1", hydrated: true,
                resumingBreak: false, recoveryGate: .enforcing, hasActiveSession: true
            ),
            "5-minute break started"
        )

        // Live break end while session active & enforcing announces protection restored.
        XCTAssertEqual(
            SessionView.breakTransitionAnnouncement(
                previousID: "g1", newID: nil, hydrated: true,
                resumingBreak: false, recoveryGate: .enforcing, hasActiveSession: true
            ),
            "Break ended. Protection is back."
        )

        // Clearing ordinaryBreak during Emergency Pass recovery (suspended or session ended) suppresses announcement!
        XCTAssertNil(SessionView.breakTransitionAnnouncement(
            previousID: "g1", newID: nil, hydrated: true,
            resumingBreak: false, recoveryGate: .suspended(until: Date().addingTimeInterval(300)),
            hasActiveSession: true
        ))
        XCTAssertNil(SessionView.breakTransitionAnnouncement(
            previousID: "g1", newID: nil, hydrated: true,
            resumingBreak: false, recoveryGate: .enforcing, hasActiveSession: false
        ))
        XCTAssertNil(SessionView.resumeCompletionAnnouncement(
            restoring: false, ordinaryBreakID: nil,
            recoveryGate: .suspended(until: Date().addingTimeInterval(300)), hasActiveSession: true
        ))

        // Completing delayed resume while session active & enforcing announces once.
        XCTAssertEqual(
            SessionView.resumeCompletionAnnouncement(
                restoring: false, ordinaryBreakID: nil,
                recoveryGate: .enforcing, hasActiveSession: true
            ),
            "Break ended. Protection is back."
        )
    }

    func testEBBS01AndS04_AllFixturesFit375ptLightDarkDefaultAndAX5() {
        for scenario in EasyBreakBudgetPreviewFixture.Scenario.allCases {
            let snap = EasyBreakBudgetPreviewFixture.snapshot(for: scenario)
            for scheme in [ColorScheme.light, .dark] {
                for size in [DynamicTypeSize.large, .accessibility5] {
                    let vm = SessionViewModel(initialSession: snap.session, observeLifecycle: false)
                    vm.applyEasyBreakBudgetFixture(snap)
                    if scenario == .pomodoroRest || scenario == .pomodoroLongRest {
                        XCTAssertTrue(vm.isInPomodoroRest)
                    }
                    let view = SessionView(vm: vm, auth: AuthorizationModel(), readRecoveryGate: { .enforcing })
                        .environment(\.colorScheme, scheme)
                        .environment(\.dynamicTypeSize, size)
                    let host = UIHostingController(rootView: view)
                    host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
                    host.view.setNeedsLayout()
                    host.view.layoutIfNeeded()
                    let fitting = host.sizeThatFits(in: CGSize(width: 375, height: 812))
                    XCTAssertLessThanOrEqual(fitting.width, 375.5, "Horizontal overflow in \(scenario) \(scheme) \(size)")
                    XCTAssertGreaterThan(fitting.height, 0, "Zero height in \(scenario) \(scheme) \(size)")
                }
            }
        }
    }
}
