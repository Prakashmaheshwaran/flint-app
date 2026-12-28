#if DEBUG
import Foundation
import FlintCore

/// DEBUG-only UI fixtures for Easy Session Break Budget simulator verification (`EBB-S01..EBB-S04`).
/// Never runs in release builds, never grants Screen Time, and never claims OS shield enforcement.
enum EasyBreakBudgetPreviewFixture {
    enum Scenario: String, CaseIterable {
        case ready3
        case ready1
        case activeBreak
        case cooldown
        case cooldownShortSession
        case exhausted
        case pomodoroRest
        case pomodoroLongRest
    }

    struct Snapshot {
        let scenario: Scenario
        let session: FlintActiveSession
        let remaining: TimeInterval
        let preview: FlintOrdinaryBreakPreview
        let breakRemaining: TimeInterval
        let isActiveBreak: Bool
        let pomodoroPhase: FlintPomodoroPlan.Phase?
        let phaseRemaining: TimeInterval
    }

    static func load(arguments: [String] = ProcessInfo.processInfo.arguments) -> Snapshot? {
        guard let i = arguments.firstIndex(of: "-FlintUIPreviewEasyBreak"),
              arguments.indices.contains(i + 1),
              let scenario = Scenario(rawValue: arguments[i + 1]) else { return nil }
        return snapshot(for: scenario)
    }

    static func snapshot(for scenario: Scenario, now: Date = Date()) -> Snapshot {
        let baseSession = FlintActiveSession(
            name: "Deep work",
            startedAt: now.addingTimeInterval(-13 * 60),
            endsAt: now.addingTimeInterval(32 * 60),
            breakLevel: .easy,
            monitorName: "preview"
        )
        switch scenario {
        case .ready3:
            return Snapshot(
                scenario: scenario,
                session: baseSession,
                remaining: 32 * 60,
                preview: FlintOrdinaryBreakPreview(
                    kind: .confirm,
                    message: "Confirm up to 5 minutes of access to this session’s targets. 2 breaks will remain after this one.",
                    statusLine: "3 breaks left · 5 min each",
                    remainingBreaks: 3
                ),
                breakRemaining: 0,
                isActiveBreak: false,
                pomodoroPhase: nil,
                phaseRemaining: 0
            )
        case .ready1:
            return Snapshot(
                scenario: scenario,
                session: baseSession,
                remaining: 25 * 60,
                preview: FlintOrdinaryBreakPreview(
                    kind: .confirm,
                    message: "Confirm up to 5 minutes of access to this session’s targets. This is your last break for this session.",
                    statusLine: "1 break left · 5 min",
                    remainingBreaks: 1
                ),
                breakRemaining: 0,
                isActiveBreak: false,
                pomodoroPhase: nil,
                phaseRemaining: 0
            )
        case .activeBreak:
            return Snapshot(
                scenario: scenario,
                session: baseSession,
                remaining: 30 * 60,
                preview: FlintOrdinaryBreakPreview(
                    kind: .activeGrant,
                    message: "A break is already active (272 seconds left)",
                    statusLine: nil,
                    remainingBreaks: 2
                ),
                breakRemaining: 4 * 60 + 32,
                isActiveBreak: true,
                pomodoroPhase: nil,
                phaseRemaining: 0
            )
        case .cooldown:
            return Snapshot(
                scenario: scenario,
                session: baseSession,
                remaining: 28 * 60,
                preview: FlintOrdinaryBreakPreview(
                    kind: .easyCooldown(remaining: 9 * 60 + 42, remainingBreaks: 2),
                    message: "Next break in 09:42 · 2 breaks left",
                    statusLine: "Next break in 09:42 · 2 breaks left",
                    remainingBreaks: 2
                ),
                breakRemaining: 0,
                isActiveBreak: false,
                pomodoroPhase: nil,
                phaseRemaining: 0
            )
        case .cooldownShortSession:
            let shortSession = FlintActiveSession(
                name: "Deep work",
                startedAt: now.addingTimeInterval(-37 * 60),
                endsAt: now.addingTimeInterval(8 * 60),
                breakLevel: .easy,
                monitorName: "preview"
            )
            return Snapshot(
                scenario: scenario,
                session: shortSession,
                remaining: 8 * 60,
                preview: FlintOrdinaryBreakPreview(
                    kind: .easyCooldown(remaining: 9 * 60 + 50, remainingBreaks: 1),
                    message: "Next break in 09:50 · 1 break left",
                    statusLine: "Next break in 09:50 · 1 break left",
                    remainingBreaks: 1
                ),
                breakRemaining: 0,
                isActiveBreak: false,
                pomodoroPhase: nil,
                phaseRemaining: 0
            )
        case .exhausted:
            return Snapshot(
                scenario: scenario,
                session: baseSession,
                remaining: 20 * 60,
                preview: FlintOrdinaryBreakPreview(
                    kind: .easyBudgetExhausted,
                    message: "No breaks left this session",
                    statusLine: "No breaks left this session",
                    remainingBreaks: 0
                ),
                breakRemaining: 0,
                isActiveBreak: false,
                pomodoroPhase: nil,
                phaseRemaining: 0
            )
        case .pomodoroRest:
            let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4)!
            let pomo = FlintActiveSession(
                name: "Pomodoro",
                startedAt: now.addingTimeInterval(-26 * 60),
                endsAt: now.addingTimeInterval(plan.totalDuration - 26 * 60),
                breakLevel: .easy,
                monitorName: "preview",
                pomodoro: plan
            )
            return Snapshot(
                scenario: scenario,
                session: pomo,
                remaining: plan.totalDuration - 26 * 60,
                preview: .unavailable,
                breakRemaining: 0,
                isActiveBreak: false,
                pomodoroPhase: plan.phases.first(where: { $0.kind == .rest }),
                phaseRemaining: 4 * 60
            )
        case .pomodoroLongRest:
            let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 4, longRestMinutes: 15, longRestEvery: 2)!
            let pomo = FlintActiveSession(
                name: "Pomodoro",
                startedAt: now.addingTimeInterval(-56 * 60),
                endsAt: now.addingTimeInterval(plan.totalDuration - 56 * 60),
                breakLevel: .easy,
                monitorName: "preview",
                pomodoro: plan
            )
            return Snapshot(
                scenario: scenario,
                session: pomo,
                remaining: plan.totalDuration - 56 * 60,
                preview: .unavailable,
                breakRemaining: 0,
                isActiveBreak: false,
                pomodoroPhase: plan.phases.first(where: { $0.kind == .longRest }),
                phaseRemaining: 14 * 60
            )
        }
    }
}
#endif
