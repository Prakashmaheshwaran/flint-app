import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import FlintCore

/// Shared read helper that distinguishes missing/empty saved app groups from an unreadable store.
enum FlintSavedGroupReader {
    /// Returns `nil` when the App Group container is unavailable or stored group data cannot be decoded.
    /// Returns `[]` only when the store is readable and no groups are saved yet.
    /// Reads through `FlintGroupStore` so the shared rule index takes precedence over legacy defaults.
    static func loadIfAvailable(store: FlintGroupStore? = FlintGroupStore()) -> [FlintAppGroup]? {
        store?.loadAppGroupsIfAvailable()
    }

    /// Distinguishes an explicit missing group, an empty last selection, and unreadable storage.
    enum SelectionLookup {
        case found(FamilyActivitySelection)
        case missingExplicitGroup
        case noSelection
        case unavailable
    }

    static func resolveSelection(
        appGroupID: String?,
        store: FlintGroupStore? = FlintGroupStore(),
        loadGroups: (() -> [FlintAppGroup]?)? = nil,
        loadLastSelection: (() -> FamilyActivitySelection?)? = nil
    ) -> SelectionLookup {
        if let id = appGroupID {
            let groups = loadGroups.map { $0() } ?? loadIfAvailable(store: store)
            guard let groups else { return .unavailable }
            guard let group = groups.first(where: { $0.id == id }) else {
                return .missingExplicitGroup
            }
            return .found(group.selection)
        }
        if let loadLastSelection {
            guard let selection = loadLastSelection() else { return .noSelection }
            return .found(selection)
        }
        guard let store else { return .unavailable }
        guard let selection = store.loadSelection() else { return .noSelection }
        return .found(selection)
    }
}

/// Bridges Flint's iOS Focus Filter (`FlintFocusFilter` / `SetFocusFilterIntent`) to the real
/// blocking engine. The intent's `perform()` is the only caller on device; this type owns the
/// "turn a `FlintSessionRequest` into a running block, then tear it down again" glue so the intent
/// stays a thin shell over `FlintSessionController`.
///
/// One-directional by design (see `FlintFocusFilterConfig`): a Focus turning **on** starts a
/// block; turning it **off** asks to end *the block this filter owns* — identified by its origin,
/// so the filter never disturbs a manual "Block Now" or a hand-started session.
struct FocusFilterController {
    /// The session name this filter gives its blocks (older builds identified them by it).
    static let sessionName = FlintSessionController.legacyFocusFilterName
    /// The Focus filter's owner id on the sessions it starts (ADR-012 §3 ownership).
    static let ownerID = FlintSessionController.focusFilterOwnerID
    static let startRoute = "focus-filter.activation"

    private let controller: FlintSessionController
    private let selectionLookup: ((String?) -> FlintSavedGroupReader.SelectionLookup)?
    private let selectionCount: (FamilyActivitySelection) -> Int
    private let prepareRecovery: (String) -> Result<Void, FlintEmergencyPassError>
    private let acknowledgeOff: (String) -> Result<Void, FlintEmergencyPassError>

    init(controller: FlintSessionController = FlintSessionController(),
         selectionResolver: ((String?) -> FamilyActivitySelection?)? = nil,
         selectionLookup: ((String?) -> FlintSavedGroupReader.SelectionLookup)? = nil,
         selectionCount: @escaping (FamilyActivitySelection) -> Int = {
             $0.applicationTokens.count + $0.categoryTokens.count + $0.webDomainTokens.count
         },
         prepareRecovery: @escaping (String) -> Result<Void, FlintEmergencyPassError> = {
             FlintEmergencyPassController().prepareForNewSession(focusOwnerID: $0)
         }, acknowledgeOff: @escaping (String) -> Result<Void, FlintEmergencyPassError> = {
             FlintEmergencyPassController().acknowledgeFocusOff(ownerID: $0)
         }) {
        self.controller = controller
        if let selectionLookup {
            self.selectionLookup = selectionLookup
        } else if let selectionResolver {
            self.selectionLookup = { id in
                if let selection = selectionResolver(id) { return .found(selection) }
                return id == nil ? .noSelection : .missingExplicitGroup
            }
        } else {
            self.selectionLookup = nil
        }
        self.selectionCount = selectionCount
        self.prepareRecovery = prepareRecovery
        self.acknowledgeOff = acknowledgeOff
    }

    /// Start the block described by `request` beside — never over — a running session: iOS Flint
    /// runs one session at a time, so a Focus turning on while another session runs starts
    /// nothing (ADR-012 §3, "A Focus toggle is not authority over another session"). Idempotent
    /// when its own block already runs. A refusal is recorded for Settings, never silent.
    @discardableResult
    func activate(_ request: FlintSessionRequest) -> Bool {
        controller.withTransition { activateLocked(request) } ?? false
    }

    private func activateLocked(_ request: FlintSessionRequest) -> Bool {
        // Validate duration before recovery/token creation so negative, over-max, or zero
        // Harder/Hardcore lengths are rejected explicitly rather than clamped or reaching arithmetic.
        if request.durationMinutes < 0 || request.durationMinutes > FlintShortcutsRunner.maxSessionMinutes {
            FlintSessionHealth.recordRefusal(
                action: .start,
                name: Self.sessionName,
                reason: "Block duration must be between 0 and \(FlintShortcutsRunner.maxSessionMinutes) minutes. Update the Focus filter in Settings → Focus."
            )
            return false
        }
        if request.durationMinutes == 0 && request.breakLevel != .easy {
            FlintSessionHealth.recordRefusal(
                action: .start,
                name: Self.sessionName,
                reason: "\(request.breakLevel.rawValue.capitalized) Focus blocks need a set duration. Set Minutes in Settings → Focus."
            )
            return false
        }

        let selection: FamilyActivitySelection
        switch resolveSelection(for: request.appGroupID) {
        case let .found(resolved) where selectionCount(resolved) > 0:
            selection = resolved
        case .found, .noSelection:
            FlintSessionHealth.recordRefusal(action: .start, name: Self.sessionName, reason: "Nothing is selected to block.")
            return false
        case .missingExplicitGroup:
            FlintSessionHealth.recordRefusal(
                action: .start,
                name: Self.sessionName,
                reason: "The chosen app group is no longer available. Pick another group in Settings → Focus."
            )
            return false
        case .unavailable:
            FlintSessionHealth.recordRefusal(
                action: .start,
                name: Self.sessionName,
                reason: "Flint couldn’t read your saved app groups, so no block started. Open Flint to check."
            )
            return false
        }

        // Check after input/selection validation so rejected requests never checkpoint the ledger
        // or replay recovery effects, and before idempotent success so a committed pass cannot be
        // resurrected by a still-on Focus filter.
        if case let .failure(error) = prepareRecovery(Self.ownerID) {
            FlintSessionHealth.recordRefusal(action: .start, name: Self.sessionName, reason: error.localizedDescription)
            return false
        }

        do {
            let token = try controller.prepareStartToken(selection: selection, duration: request.duration,
                breakLevel: request.breakLevel, name: Self.sessionName, source: .focusFilter,
                origin: .focusFilter, ownerID: Self.ownerID, replacing: false,
                route: Self.startRoute, untilDeactivation: true)
            _ = try controller.startBlockNow(
                selection: selection,
                duration: request.duration,   // 0 = while the Focus is on (Easy only)
                breakLevel: request.breakLevel,
                name: Self.sessionName,
                source: .focusFilter,
                origin: .focusFilter,
                ownerID: Self.ownerID,
                requestID: token.operationID,
                expectedRevision: token.expectedRevision,
                replacing: false,
                // The tier was chosen — with its disclosure — in the Focus filter's settings;
                // that choice is the confirmation of its rights (ADR-012 §2).
                confirmed: true,
                typingChallenge: request.breakLevel == .harder && FlintTypingChallengePreference.isEnabled
            )
            return true
        } catch let FlintSessionError.capacityUnavailable(_, until) {
            let reason: String
            #if canImport(AppIntents)
            reason = FlintShortcutsError.sessionAlreadyRunning(until: until).errorDescription
                ?? "A focus session is already running. Flint runs one session at a time."
            #else
            if let until {
                reason = "A focus session is already running until \(until.formatted(date: .omitted, time: .shortened)). Flint runs one session at a time."
            } else {
                reason = "A focus session is already running. Flint runs one session at a time."
            }
            #endif
            FlintSessionHealth.recordRefusal(
                action: .start,
                name: Self.sessionName,
                reason: reason
            )
            return false
        } catch {
            FlintSessionHealth.recordRefusal(
                action: .start,
                name: Self.sessionName,
                reason: (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            )
            return false
        }
    }

    /// The Focus turned off: an owner-ended stop request for the block this filter owns, under
    /// the block's tier (ADR-012 §1, PC-08). Easy follows the Focus off; Harder starts its
    /// persisted wait (finish ending it in Flint after the wait); a finite Hardcore block keeps
    /// running until its end. Blocks from an older build keep their old Focus-off exit (§12).
    func deactivate() {
        _ = controller.withTransition {
            guard case .success = acknowledgeOff(Self.ownerID) else {
                FlintSessionHealth.recordRefusal(action: .stop, name: Self.sessionName,
                    reason: "Focus turned off, but Flint couldn’t save its recovery state. Open Flint to check.")
                return
            }
            controller.deactivateStartRoute(Self.startRoute)
            deactivateLocked()
        }
    }

    private func deactivateLocked() {
        let outcome = controller.requestStop(route: .focusFilterOff, confirmed: true)
        let reason: String
        switch outcome {
        case .stopped, .notApplicable:
            return
        case let .waiting(remaining):
            reason = "Focus turned off, but this is a Harder block: a \(Self.minutes(remaining)) wait started. Finish ending it in Flint."
        case .readyToConfirm, .needsConfirmation:
            reason = "Focus turned off. The wait is over — open Flint to end this Harder block."
        case let .denied(_, until):
            reason = "Focus turned off, but this Hardcore block keeps running\(until.map { " until \($0.formatted(date: .omitted, time: .shortened))" } ?? "")."
        case .unavailable:
            reason = "Focus turned off, but Flint couldn’t read its protection state, so nothing changed."
        }
        FlintSessionHealth.recordRefusal(action: .stop, name: Self.sessionName, reason: reason)
    }

    private static func minutes(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return minutes == 1 ? "1-minute" : "\(minutes)-minute"
    }

    // MARK: Selection resolution

    /// Saved preset by id -> that exact group only (never silently falls back to last selection).
    /// Nil id -> the user's last Start focus selection.
    private func resolveSelection(for appGroupID: String?) -> FlintSavedGroupReader.SelectionLookup {
        if let selectionLookup { return selectionLookup(appGroupID) }
        return FlintSavedGroupReader.resolveSelection(appGroupID: appGroupID)
    }
}
#endif
