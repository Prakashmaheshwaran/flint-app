//
//  FlintNfcSessionStarter.swift
//  Flint NFC — S2 session-start bridge (iOS/Swift production port)
//
//  The single bridge from a validated NFC trigger to `FlintSessionController.startBlockNow`.
//  Mirrors the existing `FlintShortcutsRunner` pattern (resolve -> prepare -> start) but start-only:
//  no stop, disable or delete capability exists on this type.

import Foundation
#if canImport(FamilyControls)
import FamilyControls
#endif

/// What the platform session start path reports back (mirror of Android `NfcStartResult`).
public enum FlintNfcStartResult {
    case started
    case refused(String)
}

/// The only NFC -> session-engine operation. Start-only by construction of this type.
public protocol FlintNfcSessionStartPort: AnyObject {
    func start(groupId: String, alias: String, durationMinutes: Int, breakLevel: FlintNfcBreakLevel) -> FlintNfcStartResult
}

/// Bridge a validated NFC registration to the existing focus-session engine. Resolves the target
/// group id to its `FamilyActivitySelection` with **no fallback** to the current/last selection, and
/// refuses when the mapping is missing, ambiguous or has an empty selection.
public final class FlintNfcSessionStarter: FlintNfcSessionStartPort {

    private let controller: FlintSessionController

    public init(controller: FlintSessionController = FlintSessionController()) {
        self.controller = controller
    }

    /// Maps a session-engine refusal to one short, specific, user-facing sentence.
    public static func refusalMessage(for error: FlintSessionError) -> String {
        switch error {
        case .appGroupUnavailable:
            return "Flint's shared storage is unavailable, so the session couldn't start."
        case .notAuthorized:
            return "Screen Time access isn't allowed for Flint, so the session couldn't start."
        case .emptySelection:
            return "No apps or websites are selected, so nothing was started."
        case let .tooManyTokens(_, cap):
            return "Too many items are selected. Choose up to \(cap) items or use a category instead."
        case let .durationTooShort(minimumMinutes):
            return "This session is too short. Choose at least \(minimumMinutes) \(minimumMinutes == 1 ? "minute" : "minutes")."
        case let .durationTooLong(maximumMinutes):
            let hours = maximumMinutes / 60
            let minutes = maximumMinutes % 60
            if minutes == 0 {
                return "This session is too long. Choose up to \(hours) \(hours == 1 ? "hour" : "hours")."
            }
            return "This session is too long. Choose up to \(hours)h \(minutes)m."
        case let .armingFailed(reason):
            return "iOS couldn't schedule the session to end (\(reason)), so nothing was started."
        case .needsFiniteEnd:
            return "Harder and Hardcore sessions need an end time. Choose how long it should run."
        case let .capacityUnavailable(runningName, until):
            return "\"\(runningName)\" is already running\(Self.untilSuffix(until)). Flint runs one session at a time."
        case let .replacementDenied(until, guardOffPending):
            if guardOffPending {
                return "App deletion protection is switching off when the current block ends\(Self.untilSuffix(until)). Keep it on in Flint or wait for the block to end."
            }
            return "The running Hardcore session can't be replaced by a weaker one\(Self.untilSuffix(until))."
        case let .replacementWaiting(remaining):
            return "The running session is Harder. Wait \(FlintSessionError.minutesText(remaining)) and try again to replace it."
        case .protectionStateUnavailable:
            return "Flint couldn't read its protection state, so nothing was changed."
        case .resumeProtectionFirst:
            return "Resume protection in Flint before starting a session."
        case .focusCycleRequired:
            return "Turn this Focus off and on again, then try starting the session."
        case .confirmInFlint:
            return "The wait is over. Open Flint to confirm replacing the running session."
        case .needsConfirmation:
            return "Confirm this session in Flint before it can start."
        case .conflictingStartRequest:
            return "This start request conflicts with an earlier one. Try again with a new request."
        case .staleStartRevision:
            return "Protection changed while confirming. Review it and try again."
        case let .startAlreadyEnded(_, outcome):
            return "This request's session already ended (\(Self.outcomeText(outcome))), so it wasn't started again."
        }
    }

    public func start(groupId: String, alias: String, durationMinutes: Int, breakLevel: FlintNfcBreakLevel) -> FlintNfcStartResult {
        switch FlintNfcTargetResolver.resolve(groups: currentGroups(), targetGroupId: groupId) {
        case .deleted:
            return .refused("This tag points to a selection that no longer exists. Reassign or remove it.")
        case .ambiguous:
            return .refused("Two selections share an identifier, so this tag can't run safely. Delete the duplicate.")
        case .single(let group):
            if group.itemCount == 0 { return .refused("This tag's selection has no apps.") }
            do {
                _ = try controller.startBlockNow(
                    selection: group.selection,
                    duration: TimeInterval(durationMinutes) * 60,
                    breakLevel: Self.sessionBreakLevel(of: breakLevel),
                    name: alias,
                    source: .manual,
                    origin: .automation)
                return .started
            } catch is CancellationError {
                return .refused("Cancelled before the session started.")
            } catch let error as FlintSessionError {
                return .refused(Self.refusalMessage(for: error))
            } catch {
                return .refused("Couldn't start the session. Nothing was changed.")
            }
        }
    }

    private func currentGroups() -> [FlintAppGroup] { FlintGroupStore()?.loadAppGroups() ?? [] }

    private static func sessionBreakLevel(of level: FlintNfcBreakLevel) -> BreakLevel {
        switch level {
        case .easy: return .easy
        case .harder: return .harder
        }
    }

    private static func untilSuffix(_ date: Date?) -> String {
        guard let date else { return "" }
        return " until \(date.formatted(date: .omitted, time: .shortened))"
    }

    private static func outcomeText(_ outcome: FlintAcceptedStartResult.Outcome) -> String {
        switch outcome {
        case .running:
            return "running"
        case .completed:
            return "completed"
        case .stopped:
            return "stopped"
        case .superseded:
            return "replaced"
        case .failedToApply:
            return "failed to apply"
        case .unconfirmed:
            return "unconfirmed"
        }
    }
}
