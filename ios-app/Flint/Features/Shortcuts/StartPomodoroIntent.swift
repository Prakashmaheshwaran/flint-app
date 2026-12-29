#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import AppIntents
import FamilyControls
import FlintCore

/// A whole Pomodoro focus/rest chain: one commitment spanning every focus round and the planned
/// rests between them (F01). Existing shortcuts keep their meaning: the focus parameter is the
/// same non-optional value, and leaving Rounds empty runs one plain focus round exactly as the
/// legacy intent did. Setting 2–8 rounds starts the chain; an empty rest uses the saved cadence.
/// A chain outside the plan bounds is refused with its limits.
struct StartPomodoroIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Pomodoro"
    static var description = IntentDescription("Start a Pomodoro over your blocked apps. Set 2–8 rounds for a chain of focus rounds with planned rests between them, all one commitment; leave Rounds empty for a single focus round.")
    static var openAppWhenRun = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Focus minutes", description: "1–1439 for a single round, or 5–120 in steps of 5 for a multi-round chain.", default: 25)
    var focusMinutes: Int

    @Parameter(title: "Rest minutes", description: "1–60. Leave empty for your saved cadence.")
    var restMinutes: Int?

    @Parameter(title: "Rounds", description: "2–8 starts a focus/rest chain. Leave empty (or 1) for a single focus round.")
    var rounds: Int?

    @Parameter(title: "Long rest minutes", description: "Optional 5–60 rest, at least the normal rest. Leave empty for none.")
    var longRestMinutes: Int?

    @Parameter(title: "Long rest every", description: "Optional: place the long rest every 2–7 rounds. Set both long-rest values or neither.")
    var longRestEvery: Int?

    @Parameter(title: "App Group", description: "A saved group to block. Leave empty to reuse your last selection.")
    var appGroup: FlintAppGroupEntity?

    @Parameter(title: "Retry key", description: "Reuse this value to avoid duplicate starts when retrying. Leave empty for normal use.")
    var requestID: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Pomodoro focus for \(\.$focusMinutes) minutes") {
            \.$rounds
            \.$restMinutes
            \.$longRestMinutes
            \.$longRestEvery
            \.$appGroup
            \.$requestID
        }
    }

    enum ValidatedInput: Equatable {
        case chain(FlintPomodoroPlan)
        case singleRound(FlintPomodoroConfig)
    }

    /// Pure validation reused by `perform()` and unit tests: rejects non-positive or out-of-range
    /// focus minutes, explicit non-positive/out-of-range rounds (while preserving omitted rounds as
    /// 1), out-of-range rest inputs, and unpaired/out-of-range long-rest inputs before any
    /// arithmetic or single-round fallback.
    static func validateInput(
        focusMinutes: Int,
        restMinutes: Int?,
        rounds: Int?,
        longRestMinutes: Int?,
        longRestEvery: Int?,
        saved: FlintPomodoroConfig
    ) throws -> ValidatedInput {
        guard focusMinutes > 0, focusMinutes <= FlintShortcutsRunner.maxSessionMinutes else {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        let resolvedRounds = rounds ?? 1
        guard (1...FlintPomodoroPlan.roundsRange.upperBound).contains(resolvedRounds) else {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if (longRestMinutes != nil) != (longRestEvery != nil) {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if let restMinutes, !FlintPomodoroPlan.restRange.contains(restMinutes) {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if let longRestMinutes, !FlintPomodoroPlan.longRestRange.contains(longRestMinutes) {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if let longRestEvery, !(2...(FlintPomodoroPlan.roundsRange.upperBound - 1)).contains(longRestEvery) {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if resolvedRounds == 1 {
            guard longRestMinutes == nil, longRestEvery == nil else {
                throw FlintShortcutsError.invalidPomodoroPlan
            }
            let effectiveRest = restMinutes
                ?? (FlintPomodoroPlan.restRange.contains(saved.breakMinutes)
                    ? saved.breakMinutes
                    : FlintPomodoroConfig.standard.breakMinutes)
            let config = FlintPomodoroConfig(
                focusMinutes: focusMinutes,
                breakMinutes: effectiveRest,
                rounds: 1,
                longRestMinutes: nil,
                longRestEvery: nil
            )
            return .singleRound(config)
        }
        let config = FlintPomodoroConfig(
            focusMinutes: focusMinutes,
            breakMinutes: restMinutes ?? saved.breakMinutes,
            rounds: resolvedRounds,
            longRestMinutes: longRestMinutes,
            longRestEvery: longRestEvery
        )
        guard let plan = FlintPomodoroPlan(config: config) else {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        return .chain(plan)
    }

    static func prepareValidated(
        focusMinutes: Int,
        restMinutes: Int?,
        rounds: Int?,
        longRestMinutes: Int?,
        longRestEvery: Int?,
        appGroupID: String?,
        requestID: String?,
        saved: FlintPomodoroConfig = FlintPomodoroConfig.load(),
        controller: FlintSessionController = FlintSessionController(),
        selectionResolver: ((FlintSessionRequest) -> FamilyActivitySelection?)? = nil,
        pinStorageState: () -> FlintPINStorageState = { FlintGroupStore()?.pinStorageState() ?? .unavailable }
    ) throws -> (ValidatedInput, FlintShortcutsRunner.PreparedStart) {
        let validated = try validateInput(
            focusMinutes: focusMinutes,
            restMinutes: restMinutes,
            rounds: rounds,
            longRestMinutes: longRestMinutes,
            longRestEvery: longRestEvery,
            saved: saved
        )
        let level = BreakLevel.easy
        switch validated {
        case let .chain(plan):
            let prepared = try FlintShortcutsRunner.prepare(
                FlintShortcutsRunner.pomodoroRequest(plan, appGroupID: appGroupID, breakLevel: level),
                source: .pomodoro, requestID: requestID, pomodoro: plan,
                controller: controller, selectionResolver: selectionResolver,
                pinStorageState: pinStorageState)
            return (validated, prepared)
        case let .singleRound(config):
            let request = FlintShortcutsRunner.pomodoroRoundRequest(config, appGroupID: appGroupID, breakLevel: level)
            let prepared = try FlintShortcutsRunner.prepare(
                request, source: .pomodoro, requestID: requestID,
                controller: controller, selectionResolver: selectionResolver,
                pinStorageState: pinStorageState)
            return (validated, prepared)
        }
    }

    static let replayEndedDialog = "This request already ended. It wasn’t started again."

    static func singleRoundDialog(focusMinutes: Int, replaying: Bool) -> String {
        if replaying { return "This request’s focus session is already running." }
        return "Focus session started for \(FlintShortcutsRunner.durationText(minutes: focusMinutes))."
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (validated, prepared) = try Self.prepareValidated(
            focusMinutes: focusMinutes,
            restMinutes: restMinutes,
            rounds: rounds,
            longRestMinutes: longRestMinutes,
            longRestEvery: longRestEvery,
            appGroupID: appGroup?.id,
            requestID: requestID
        )
        do {
            switch validated {
            case let .chain(plan):
                _ = try await startConfirmingIfNeeded(
                    { try FlintShortcutsRunner.start(prepared, confirmed: $0, replacementConfirmed: $1) },
                    minutes: plan.totalMinutes, replaying: prepared.replaying)
                if prepared.replaying {
                    return .result(dialog: "This Pomodoro chain is already running.")
                }
                return .result(dialog: "Pomodoro started: \(plan.rounds) rounds of \(plan.focusMinutes) minutes with \(Self.restText(plan)) rests. \(plan.totalMinutes) minutes in all.")
            case let .singleRound(config):
                _ = try await startConfirmingIfNeeded(
                    { try FlintShortcutsRunner.start(prepared, confirmed: $0, replacementConfirmed: $1) },
                    minutes: config.focusMinutes, replaying: prepared.replaying)
                return .result(dialog: "\(Self.singleRoundDialog(focusMinutes: config.focusMinutes, replaying: prepared.replaying))")
            }
        } catch FlintSessionError.startAlreadyEnded(_, _) {
            return .result(dialog: "\(Self.replayEndedDialog)")
        }
    }

    private static func restText(_ plan: FlintPomodoroPlan) -> String {
        guard let long = plan.longRestMinutes, let every = plan.longRestEvery else {
            return "\(plan.restMinutes)-minute"
        }
        return "\(plan.restMinutes)-minute (a \(long)-minute rest every \(every) rounds)"
    }
}
#endif
