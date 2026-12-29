#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import AppIntents
import Foundation
import FamilyControls
import FlintCore

extension AppIntent {
    /// Ask the user to confirm a start that needs it (a Hardcore start, or replacing the running
    /// session — ADR-012 §2), with the custom dialog where iOS supports one. Throws if declined.
    func confirmFlintStart(_ dialog: IntentDialog) async throws {
        if #available(iOS 18.0, *) {
            try await requestConfirmation(actionName: .start, dialog: dialog)
        } else {
            try await requestConfirmation()
        }
    }

    /// Ask the user to confirm stopping an Easy focus session from Shortcuts. Throws if declined.
    func confirmFlintStop(_ dialog: IntentDialog) async throws {
        if #available(iOS 18.0, *) {
            try await requestConfirmation(
                actionName: .custom(
                    acceptLabel: "End Session",
                    acceptAlternatives: ["Stop Session", "End"],
                    denyLabel: "Keep Blocking",
                    denyAlternatives: ["Cancel", "Keep Running"],
                    destructive: true
                ),
                dialog: dialog
            )
        } else {
            try await requestConfirmation()
        }
    }

    /// Start `request`, checking replacement denial/waiting before prompting and showing one
    /// confirmation dialog when Hardcore start and/or running-session replacement needs approval.
    func startConfirmingIfNeeded(
        _ start: (_ confirmed: Bool, _ replacementConfirmed: Bool) throws -> FlintActiveSession,
        minutes: Int, replaying: Bool = false
    ) async throws -> FlintActiveSession {
        try await FlintShortcutsRunner.runConfirmingIfNeeded(
            minutes: minutes,
            replaying: replaying,
            confirm: { try await confirmFlintStart($0) },
            start: start
        )
    }
}

/// User-facing failures the Shortcuts/Siri intents can hit *before* the OS ever applies a shield.
/// `FlintSessionController` raises its own `FlintSessionError` (empty selection, token cap) once a
/// selection is in hand; these cover what happens earlier — nothing picked yet, or nothing running
/// to stop. App Intents surfaces `errorDescription` to the user as spoken/printed text.
enum FlintShortcutsError: Error, LocalizedError, Equatable {
    case noSelectionAvailable
    case missingAppGroup
    case invalidDuration(breakLevel: BreakLevel)
    case noActiveSession
    case appLockRequired
    case appLockRequiredToStart
    case hardcoreLocked(until: Date?)
    /// Harder: a wait started (or is still running) before the session can be ended.
    case waitRunning(remaining: TimeInterval)
    /// Harder: the wait has passed; the final confirmation happens in Flint (ADR-012 §2).
    case confirmInFlint
    case stateUnavailable
    /// A Pomodoro chain or single-round input outside valid bounds.
    case invalidPomodoroPlan
    /// Lock-screen-safe capacity refusal (never speaks active tier, end time, or custom names).
    case sessionAlreadyRunning

    var errorDescription: String? {
        switch self {
        case .noSelectionAvailable:
            return "Open Flint and choose the apps or websites to block first. Shortcuts reuses your saved selection."
        case .missingAppGroup:
            return "The chosen app group is no longer available. Choose another group in Shortcuts."
        case let .invalidDuration(breakLevel):
            if breakLevel == .easy {
                return "Duration must be 0 (until stopped) or between 1 and \(FlintShortcutsRunner.maxSessionMinutes) minutes."
            }
            return "\(breakLevel.rawValue.capitalized) sessions require between 1 and \(FlintShortcutsRunner.maxSessionMinutes) minutes."
        case .noActiveSession:
            return "No focus session is running right now."
        case .appLockRequired:
            return "Flint is locked with a PIN. Open Flint to unlock and end this session."
        case .appLockRequiredToStart:
            return "Flint is locked with a PIN. Open Flint and unlock it to change your running session."
        case let .hardcoreLocked(until):
            if let until {
                return "This is a Hardcore session and can’t be stopped early. It ends at \(FlintShortcutsRunner.clockText(until)), or use the Emergency Pass in Flint."
            }
            return "This is a Hardcore session and can’t be stopped early. It ends on its own, or use the Emergency Pass in Flint."
        case let .waitRunning(remaining):
            let minutes = max(1, Int((remaining / 60).rounded(.up)))
            return "This is a Harder session, so it didn’t end yet: a \(minutes)-minute wait is running. After it, open Flint to end the session."
        case .confirmInFlint:
            return "The wait is over, but a Harder session only ends after you confirm in Flint. Open Flint to end it."
        case .stateUnavailable:
            return "Flint couldn’t read its protection state, so nothing was changed. Open Flint to check."
        case .invalidPomodoroPlan:
            return "That Pomodoro plan isn’t valid. Use 1–8 rounds, 5–120 focus minutes in steps of 5 for chains (1–1439 for 1 round), and 1–60 rest minutes (with both long-rest fields set or empty)."
        case .sessionAlreadyRunning:
            return "A focus session is already running. Open Flint to manage it before starting another one."
        }
    }
}

/// The thin seam between the App Intents (Shortcuts / Siri) and `FlintCore`. The intents stay
/// declarative; all the "resolve a selection, then drive `FlintSessionController`" logic lives here
/// so Start Session, Start Pomodoro, and the Focus Filter (I-FOCUSFILTER, later) share one path.
///
/// Resolution mirrors `FlintSessionRequest`'s contract: a non-nil `appGroupID` blocks that saved
/// group's selection; nil falls back to the user's current/last selection in the App Group.
enum FlintShortcutsRunner {
    /// Longest timed session accepted by `FlintSessionAutoClearPlan` (23h 59m = 1,439 min).
    /// Checked before any minute-to-second multiplication so `Int.max` never reaches arithmetic.
    static let maxSessionMinutes: Int = Int(FlintSessionAutoClearPlan.maximumDuration / 60)

    struct PreparedStart {
        let request: FlintSessionRequest
        let selection: FamilyActivitySelection
        let source: FlintSessionSource
        let token: FlintSessionStartToken
        let replaying: Bool
        /// Whether this prepared start is permitted to replace a running session.
        /// Shortcuts default to start-only (`false`) so they never weaken or bypass PIN-locked sessions.
        let replacing: Bool
        /// The frozen Pomodoro plan, when this start is a whole chain (F01).
        var pomodoro: FlintPomodoroPlan? = nil
    }

    private static func guardActiveSessionPIN(
        controller: FlintSessionController,
        replaying: Bool,
        pinStorageState: () -> FlintPINStorageState
    ) throws {
        guard !replaying else { return }
        switch controller.activeSessionState() {
        case .idle:
            return
        case .unavailable:
            throw FlintShortcutsError.stateUnavailable
        case .running:
            switch pinStorageState() {
            case .unavailable:
                throw FlintShortcutsError.stateUnavailable
            case .set:
                throw FlintShortcutsError.appLockRequiredToStart
            case .notSet:
                return
            }
        }
    }

    /// Validates duration inputs before any arithmetic, token creation, or controller side effect.
    static func validateSessionRequest(_ request: FlintSessionRequest, source: FlintSessionSource = .shortcut) throws {
        if source == .pomodoro {
            guard request.durationMinutes > 0, request.durationMinutes <= maxSessionMinutes else {
                throw FlintShortcutsError.invalidPomodoroPlan
            }
            return
        }
        if request.durationMinutes < 0 || request.durationMinutes > maxSessionMinutes {
            throw FlintShortcutsError.invalidDuration(breakLevel: request.breakLevel)
        }
        if request.durationMinutes == 0 && request.breakLevel != .easy {
            throw FlintShortcutsError.invalidDuration(breakLevel: request.breakLevel)
        }
    }

    /// The selection a request refers to, distinguishing missing explicit group from unavailable storage.
    static func resolveSelectionResult(for request: FlintSessionRequest) -> FlintSavedGroupReader.SelectionLookup {
        FlintSavedGroupReader.resolveSelection(appGroupID: request.appGroupID)
    }

    /// The selection a request refers to, or nil if there's nothing saved to block.
    static func resolveSelection(for request: FlintSessionRequest) -> FamilyActivitySelection? {
        if case let .found(selection) = resolveSelectionResult(for: request) { return selection }
        return nil
    }

    /// Start a block from a portable `FlintSessionRequest`. Validates duration and resolves selection
    /// before preparing any start token. Defaults to start-only (`replacing: false`) and fails closed
    /// when a session is running behind App Lock PIN or unreadable PIN storage.
    static func prepare(_ request: FlintSessionRequest, source: FlintSessionSource = .shortcut,
                        requestID: String? = nil, pomodoro: FlintPomodoroPlan? = nil,
                        replacing: Bool = false,
                        controller: FlintSessionController = FlintSessionController(),
                        selectionResolver: ((FlintSessionRequest) -> FamilyActivitySelection?)? = nil,
                        pinStorageState: () -> FlintPINStorageState = { FlintGroupStore()?.pinStorageState() ?? .unavailable }) throws -> PreparedStart {
        try validateSessionRequest(request, source: source)
        let isReplayingExisting = requestID.flatMap { $0.isEmpty ? nil : controller.acceptedStartResult($0) } != nil
        try guardActiveSessionPIN(controller: controller, replaying: isReplayingExisting, pinStorageState: pinStorageState)
        let selection: FamilyActivitySelection
        if let selectionResolver {
            guard let resolved = selectionResolver(request) else {
                throw request.appGroupID == nil ? FlintShortcutsError.noSelectionAvailable : FlintShortcutsError.missingAppGroup
            }
            selection = resolved
        } else {
            switch resolveSelectionResult(for: request) {
            case let .found(resolved): selection = resolved
            case .missingExplicitGroup: throw FlintShortcutsError.missingAppGroup
            case .noSelection: throw FlintShortcutsError.noSelectionAvailable
            case .unavailable: throw FlintShortcutsError.stateUnavailable
            }
        }
        let token = try controller.prepareStartToken(selection: selection, duration: request.duration,
            breakLevel: request.breakLevel, name: request.name, source: source, origin: .shortcut,
            replacing: replacing,
            route: source == .pomodoro ? "shortcut.pomodoro" : "shortcut.session", operationID: requestID,
            pomodoro: pomodoro)
        return PreparedStart(request: request, selection: selection, source: source, token: token,
            replaying: controller.acceptedStartResult(token.operationID) != nil, replacing: replacing, pomodoro: pomodoro)
    }

    static let easyStopConfirmationText = "End your running focus session now? Your apps will unblock unless another rule covers them."

    static func clockText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func durationText(minutes: Int) -> String {
        minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    static func confirmationDialogText(for reason: FlintSessionConfirmationReason, minutes: Int) -> String {
        let duration = durationText(minutes: minutes)
        switch reason {
        case .hardcoreStart:
            return "Start a \(duration) Hardcore block? You can’t end it early. It ends on its own, or with your Emergency Pass in Flint."
        case .replaceRunning, .replaceAfterHarderWait:
            if minutes == 0 {
                return "Replace your running session with an open-ended block?"
            }
            return "Replace your running session with this \(duration) block?"
        case .hardcoreReplacing, .hardcoreReplacingAfterHarderWait:
            return "Replace your running session with a \(duration) Hardcore block? You can’t end a Hardcore block early. It ends on its own, or with your Emergency Pass in Flint."
        }
    }

    /// Evaluates replacement denial/waiting/`confirmInFlint` BEFORE prompting (SC-P1-04) and
    /// shows ONE combined dialog when a Hardcore shortcut replaces a running session (SC-P1-03),
    /// while passing strictly scoped `(confirmed, replacementConfirmed)` flags on commit.
    static func runConfirmingIfNeeded(
        minutes: Int,
        replaying: Bool = false,
        confirm: (IntentDialog) async throws -> Void,
        start: (_ confirmed: Bool, _ replacementConfirmed: Bool) throws -> FlintActiveSession
    ) async throws -> FlintActiveSession {
        func mapPrivacySafe<T>(_ body: () throws -> T) throws -> T {
            do {
                return try body()
            } catch FlintSessionError.capacityUnavailable {
                throw FlintShortcutsError.sessionAlreadyRunning
            }
        }
        if replaying { return try mapPrivacySafe { try start(true, true) } }
        do {
            return try mapPrivacySafe { try start(false, false) }
        } catch let FlintSessionError.needsConfirmation(reason) {
            let text = confirmationDialogText(for: reason, minutes: minutes)
            try await confirm(IntentDialog("\(text)"))
            switch reason {
            case .hardcoreStart:
                return try mapPrivacySafe { try start(true, false) }
            case .replaceRunning, .replaceAfterHarderWait:
                return try mapPrivacySafe { try start(false, true) }
            case .hardcoreReplacing, .hardcoreReplacingAfterHarderWait:
                return try mapPrivacySafe { try start(true, true) }
            }
        }
    }

    @discardableResult
    static func start(_ prepared: PreparedStart, confirmed: Bool = false,
                      replacementConfirmed: Bool? = nil,
                      controller: FlintSessionController = FlintSessionController(),
                      pinStorageState: () -> FlintPINStorageState = { FlintGroupStore()?.pinStorageState() ?? .unavailable }) throws -> FlintActiveSession {
        try guardActiveSessionPIN(controller: controller, replaying: prepared.replaying, pinStorageState: pinStorageState)
        do {
            return try controller.startBlockNow(selection: prepared.selection, duration: prepared.request.duration,
                breakLevel: prepared.request.breakLevel, name: prepared.request.name, source: prepared.source,
                origin: .shortcut, requestID: prepared.token.operationID,
                expectedRevision: prepared.token.expectedRevision,
                replacing: prepared.replacing,
                confirmed: confirmed,
                replacementConfirmed: replacementConfirmed,
                pomodoro: prepared.pomodoro,
                typingChallenge: prepared.request.breakLevel == .harder && FlintTypingChallengePreference.isEnabled)
        } catch FlintSessionError.capacityUnavailable {
            throw FlintShortcutsError.sessionAlreadyRunning
        }
    }

    @discardableResult
    static func start(_ request: FlintSessionRequest, source: FlintSessionSource = .shortcut,
                      confirmed: Bool = false, requestID: String? = nil,
                      replacing: Bool = false,
                      controller: FlintSessionController = FlintSessionController(),
                      selectionResolver: ((FlintSessionRequest) -> FamilyActivitySelection?)? = nil,
                      pinStorageState: () -> FlintPINStorageState = { FlintGroupStore()?.pinStorageState() ?? .unavailable }) throws -> FlintActiveSession {
        let prepared = try prepare(request, source: source, requestID: requestID,
            replacing: replacing,
            controller: controller, selectionResolver: selectionResolver,
            pinStorageState: pinStorageState)
        return try start(prepared, confirmed: confirmed, controller: controller, pinStorageState: pinStorageState)
    }

    /// Start a whole Pomodoro chain: one parent commitment spanning every round and its planned
    /// rests, with the plan frozen at acceptance (design §1/§2). The parent's duration is the
    /// plan's total, never a single round.
    @discardableResult
    static func startPomodoro(
        plan: FlintPomodoroPlan,
        appGroupID: String?,
        breakLevel: BreakLevel,
        confirmed: Bool = false,
        requestID: String? = nil,
        controller: FlintSessionController = FlintSessionController(),
        selectionResolver: ((FlintSessionRequest) -> FamilyActivitySelection?)? = nil
    ) throws -> FlintActiveSession {
        let request = pomodoroRequest(plan, appGroupID: appGroupID, breakLevel: breakLevel)
        let prepared = try prepare(request, source: .pomodoro, requestID: requestID, pomodoro: plan,
            controller: controller, selectionResolver: selectionResolver)
        return try start(prepared, confirmed: confirmed, controller: controller)
    }

    /// A saved cadence starts its whole chain when it forms a valid plan; a single-round cadence
    /// keeps the legacy one-round behavior and an out-of-bounds chain or extreme input is refused
    /// before any arithmetic or side effect.
    @discardableResult
    static func startPomodoro(
        _ config: FlintPomodoroConfig,
        appGroupID: String?,
        breakLevel: BreakLevel,
        confirmed: Bool = false,
        requestID: String? = nil,
        controller: FlintSessionController = FlintSessionController(),
        selectionResolver: ((FlintSessionRequest) -> FamilyActivitySelection?)? = nil
    ) throws -> FlintActiveSession {
        guard config.focusMinutes > 0,
              config.focusMinutes <= maxSessionMinutes,
              (1...FlintPomodoroPlan.roundsRange.upperBound).contains(config.rounds) else {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if (config.longRestMinutes != nil) != (config.longRestEvery != nil) {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if let longRestMinutes = config.longRestMinutes,
           !FlintPomodoroPlan.longRestRange.contains(longRestMinutes) {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if let longRestEvery = config.longRestEvery,
           !(2...(FlintPomodoroPlan.roundsRange.upperBound - 1)).contains(longRestEvery) {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        if config.rounds == 1 {
            guard config.longRestMinutes == nil,
                  config.longRestEvery == nil,
                  FlintPomodoroPlan.restRange.contains(config.breakMinutes) else {
                throw FlintShortcutsError.invalidPomodoroPlan
            }
            let request = pomodoroRoundRequest(config, appGroupID: appGroupID, breakLevel: breakLevel)
            return try start(request, source: .pomodoro, confirmed: confirmed, requestID: requestID,
                controller: controller, selectionResolver: selectionResolver)
        }
        guard let plan = FlintPomodoroPlan(config: config) else {
            throw FlintShortcutsError.invalidPomodoroPlan
        }
        return try startPomodoro(plan: plan, appGroupID: appGroupID, breakLevel: breakLevel,
            confirmed: confirmed, requestID: requestID, controller: controller,
            selectionResolver: selectionResolver)
    }

    /// The portable request a whole chain starts: the parent's duration is the plan's total.
    static func pomodoroRequest(_ plan: FlintPomodoroPlan, appGroupID: String?,
                               breakLevel: BreakLevel) -> FlintSessionRequest {
        FlintSessionRequest(
            appGroupID: appGroupID,
            durationMinutes: Int(plan.totalDuration / 60),
            breakLevel: breakLevel,
            name: "Pomodoro"
        )
    }

    /// The legacy one-round request: a single focus session of `focusMinutes` without clamping,
    /// so non-positive or extreme lengths are preserved and rejected by validation.
    static func pomodoroRoundRequest(_ config: FlintPomodoroConfig, appGroupID: String?,
                                    breakLevel: BreakLevel) -> FlintSessionRequest {
        FlintSessionRequest(
            appGroupID: appGroupID,
            durationMinutes: config.focusMinutes,
            breakLevel: breakLevel,
            name: "Pomodoro"
        )
    }

    /// Stop the running session through the same tier rules as the app (ADR-012 §2, PC-07):
    /// fails closed when App Lock PIN storage is `.unavailable` or `.set`, prompts before
    /// stopping an active Easy session, starts/resumes a Harder wait (never completing from
    /// Shortcuts), and refuses Hardcore with its end time and Emergency Pass guidance.
    @discardableResult
    static func stopActiveSession(
        controller: FlintSessionController = FlintSessionController(),
        pinStorageState: () -> FlintPINStorageState = { FlintGroupStore()?.pinStorageState() ?? .unavailable },
        confirm: (IntentDialog) async throws -> Void
    ) async throws -> FlintSessionStopOutcome {
        func requireUnlockedPIN() throws {
            switch pinStorageState() {
            case .unavailable:
                throw FlintShortcutsError.stateUnavailable
            case .set:
                throw FlintShortcutsError.appLockRequired
            case .notSet:
                break
            }
        }
        try requireUnlockedPIN()
        func mapOutcome(_ outcome: FlintSessionStopOutcome) throws -> FlintSessionStopOutcome {
            switch outcome {
            case .stopped:
                return .stopped
            case let .waiting(remaining):
                throw FlintShortcutsError.waitRunning(remaining: remaining)
            case .readyToConfirm, .needsConfirmation:
                throw FlintShortcutsError.confirmInFlint
            case let .denied(_, until):
                throw FlintShortcutsError.hardcoreLocked(until: until)
            case .notApplicable:
                throw FlintShortcutsError.noActiveSession
            case .unavailable:
                throw FlintShortcutsError.stateUnavailable
            }
        }
        let initial = controller.requestStop(route: .shortcutStop, confirmed: false)
        switch initial {
        case .needsConfirmation:
            try await confirm(IntentDialog("\(easyStopConfirmationText)"))
            try requireUnlockedPIN()
            return try mapOutcome(controller.requestStop(route: .shortcutStop, confirmed: true))
        default:
            return try mapOutcome(initial)
        }
    }
}
#endif
