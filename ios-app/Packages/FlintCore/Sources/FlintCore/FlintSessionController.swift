import CryptoKit
import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import ManagedSettings
import DeviceActivity

/// Why a session start requires explicit user confirmation before committing (ADR-012 §2, P1-5).
public enum FlintSessionConfirmationReason: Equatable, Sendable {
    case hardcoreStart
    case replaceRunning(runningName: String?)
    case hardcoreReplacing(runningName: String?)
    case replaceAfterHarderWait(runningName: String?)
    case hardcoreReplacingAfterHarderWait(runningName: String?)
}

/// Non-mutating snapshot of whether an unexpired session is currently active.
public enum FlintSessionActiveState: Equatable, Sendable {
    case idle
    case running
    case unavailable
}

public enum FlintSessionError: Error, LocalizedError, Equatable {
    case appGroupUnavailable
    case notAuthorized
    case emptySelection
    /// An Allow List session must name the apps to keep available. An empty allow list would
    /// shield everything Screen Time can shield, including Flint's own recovery reachability
    /// (ADR-012 §7, PC-53), so it is refused before anything is written.
    case emptyAllowList
    case tooManyTokens(count: Int, cap: Int)
    case durationTooShort(minimumMinutes: Int)
    case durationTooLong(maximumMinutes: Int)
    /// iOS refused the auto-clear registration, so the session could not end on its own.
    case armingFailed(reason: String)
    /// Harder and Hardcore need a set end time; only Easy may run "until I stop" (ADR-012 §1).
    case needsFiniteEnd
    /// Another session is running and this request didn't ask to replace it; iOS Flint runs one
    /// session at a time, so nothing changed (ADR-012 §3 `capacity_unavailable`).
    case capacityUnavailable(runningName: String, until: Date?)
    /// The running session is Hardcore and the request would weaken it; nothing changed.
    case replacementDenied(until: Date?, guardOffPending: Bool = false)
    /// The running session is Harder: a wait before replacing it is running. Ask again once it
    /// has passed to confirm.
    case replacementWaiting(remaining: TimeInterval)
    /// Protection state couldn't be read, so no weakening is allowed (ADR-012 §8).
    case protectionStateUnavailable
    case resumeProtectionFirst
    case focusCycleRequired
    /// A Harder wait has passed, but a background request (Shortcut, Focus) never completes it:
    /// the final confirmation happens in Flint (ADR-012 §2).
    case confirmInFlint
    /// The request needs the user's explicit confirmation first (a Hardcore start, replacing
    /// the running session, or both together).
    case needsConfirmation(FlintSessionConfirmationReason)
    case conflictingStartRequest
    case staleStartRevision
    /// A successful request's terminal result; it must never create another occurrence.
    case startAlreadyEnded(sessionID: String, outcome: FlintAcceptedStartResult.Outcome)

    public var errorDescription: String? {
        switch self {
        case .appGroupUnavailable: return "Flint's shared storage is unavailable (App Group misconfigured)."
        case .notAuthorized: return "Allow Screen Time access for Flint first — without it iOS won't block anything."
        case .emptySelection: return "Pick at least one app or website to block first."
        case .emptyAllowList: return FlintSelectionIssue.emptyAllowList.message
        case let .tooManyTokens(count, cap): return "Too many items selected (\(count)). The system limit is \(cap) — use a category instead."
        case let .durationTooShort(minimum): return "Sessions need to be at least \(minimum) \(minimum == 1 ? "minute" : "minutes")."
        case let .durationTooLong(maximum): return "Sessions can run for up to \(maximum / 60) hours \(maximum % 60) minutes."
        case .armingFailed:
            return "iOS wouldn't schedule this session's end, so it wasn't started. Try again, or remove "
                + "a schedule or limit to free a slot."
        case .needsFiniteEnd:
            return "Harder and Hardcore sessions need an end time. Choose how long it should run."
        case let .capacityUnavailable(running, until):
            return "“\(running)” is already running\(Self.untilText(until)). Flint runs one session at a time."
        case let .replacementDenied(until, true):
            return "App deletion protection is switching off when this block ends\(Self.untilText(until)). "
                + "To start a replacement now, turn Restrict app deletion during Hardcore back on in Flint → You, "
                + "or start one after this block ends. An available Emergency Pass also releases the guard."
        case let .replacementDenied(until, false):
            return "The running Hardcore session can't be replaced by a weaker one\(Self.untilText(until)). "
                + "It ends on its own, or you can use the Emergency Pass in Flint."
        case let .replacementWaiting(remaining):
            if remaining <= 0 || !remaining.isFinite {
                return "Wait finished. Ask again in Flint to replace the running session."
            }
            return "The running session is Harder. Wait \(Self.minutesText(remaining)), then ask again to replace it."
        case .protectionStateUnavailable:
            return "Flint couldn't read its protection state, so nothing was changed. Open Flint to check."
        case .resumeProtectionFirst:
            return "Resume protection first. Emergency Pass recovery is active; open Flint to resume protection now."
        case .focusCycleRequired:
            return "Turn this Focus off and on again before starting another Focus session."
        case .confirmInFlint:
            return "The wait is over, but the running session is Harder: open Flint to confirm the change."
        case .needsConfirmation:
            return "Confirm this in Flint first."
        case .conflictingStartRequest:
            return "This start request was already used with different settings. Make a new request."
        case .staleStartRevision:
            return "Protection changed while you were confirming. Review it and try again."
        case .startAlreadyEnded:
            return "This request's focus session already ended. It wasn't started again."
        }
    }

    static func untilText(_ date: Date?) -> String {
        guard let date else { return "" }
        return " until \(date.formatted(date: .omitted, time: .shortened))"
    }

    static func minutesText(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}

/// How a session's start request arrived (ADR-012 §11 `originRoute`). The route never changes
/// tier rights; it decides only who owns the session for an owner-ended stop.
public enum FlintSessionOrigin: String, Codable, Equatable, Sendable {
    case appUI = "app_ui"
    case shortcut
    case focusFilter = "focus_filter"
    case automation
}

/// What a stop request did (ADR-012 §2 stop row).
public enum FlintSessionStopOutcome: Equatable, Sendable {
    case stopped
    /// Harder: a persisted wait is running; `remaining` seconds until it can be confirmed.
    case waiting(remaining: TimeInterval)
    /// Harder: the wait has passed; ask again with `confirmed: true` to stop.
    case readyToConfirm
    /// Easy: the stop needs the user's explicit confirmation (`confirmed: true`).
    case needsConfirmation
    /// Not allowed now (Hardcore before its end); the pass is the only exit.
    case denied(FlintDenialReason, until: Date?)
    /// Nothing is running, or the session isn't owned by the requester.
    case notApplicable
    /// Protection state couldn't be read; nothing changed.
    case unavailable
}

/// Opaque target identities a selection blocks, so replacement dominance can be decided.
public struct FlintSessionTargets: Equatable {
    public var applications: Set<AnyHashable>
    public var categories: Set<AnyHashable>
    public var webDomains: Set<AnyHashable>

    public init(applications: Set<AnyHashable> = [], categories: Set<AnyHashable> = [], webDomains: Set<AnyHashable> = []) {
        self.applications = applications
        self.categories = categories
        self.webDomains = webDomains
    }
}

// MARK: - Seams

/// Token counts the start path validates before any OS write. Opaque tokens themselves only
/// ever reach the shield seam.
public struct FlintSelectionCounts: Equatable, Sendable {
    public var applications: Int
    public var categories: Int
    public var webDomains: Int

    public init(applications: Int = 0, categories: Int = 0, webDomains: Int = 0) {
        self.applications = applications
        self.categories = categories
        self.webDomains = webDomains
    }

    public var total: Int { applications + categories + webDomains }
}

/// The session's `ManagedSettingsStore` ("flint"): shields and Safari settings only.
public protocol FlintSessionShielding: AnyObject {
    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts
    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets
    /// A digest of the selection's tokens that is stable across launches (token encodings are);
    /// identifies a target set without storing tokens.
    func fingerprint(of selection: FamilyActivitySelection) -> String
    func applyBlockList(_ selection: FamilyActivitySelection) throws
    /// Applies an Allow List shield: everything Screen Time can shield except the selection's
    /// applications. A shield adapter that cannot write an allow list must throw rather than
    /// fall back to a block list, so an allow-list session never starts on a weaker shield.
    func applyAllowList(_ selection: FamilyActivitySelection) throws
    /// Releases session-owned settings. Removal denial belongs to the derived guard adapter.
    func clear()
    /// True when the session-owned store still holds restrictions. Before the first session
    /// generation exists, this contradicts an absent record, so it is not idle proof (R-20).
    func retainsAppliedSettings() -> Bool
}

public extension FlintSessionShielding {
    /// Fail closed: an adapter without an allow-list writer (a test double, or a platform seam
    /// that can't express one) refuses instead of leaving a block-list shield in place.
    func applyAllowList(_ selection: FamilyActivitySelection) throws {
        throw FlintSessionError.protectionStateUnavailable
    }
}

/// `DeviceActivityCenter` for the session's one-shot auto-clear.
public protocol FlintSessionActivityRegistering: AnyObject {
    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws
    func stopMonitoring(_ names: [String])
    /// Names iOS currently holds — a real observation, not Flint's own bookkeeping.
    func registeredActivityNames() -> Set<String>
}

/// The App Group state a session reads and writes.
public protocol FlintSessionStateStoring: AnyObject {
    func loadActiveSession() -> FlintActiveSession?
    /// True when a session record is stored, even one that doesn't decode — so an unreadable
    /// record is never mistaken for "no session" (ADR-012 §8).
    func hasActiveSessionRecord() -> Bool
    func saveActiveSession(_ session: FlintActiveSession)
    func clearActiveSession()
    /// The picker's last selection (Today's default for the next start).
    func saveSelection(_ selection: FamilyActivitySelection)
    func loadSelection() -> FamilyActivitySelection?
    /// The running session's own frozen targets, keyed by session id, so editing the picker or a
    /// saved group never changes what an already-running session blocks.
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String)
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection?
    func clearSessionSelection()
    /// The session ID the stored target snapshot belongs to; nil when none is stored or it
    /// doesn't decode.
    func sessionSelectionOwner() -> String?
    /// Positive evidence the shared state was read, not an empty locked or unavailable
    /// container. A readable suite still needs the latest generation's tombstone to prove idle.
    func isProtectionStateReadable() -> Bool
}

public extension FlintSessionStateStoring {
    func isProtectionStateReadable() -> Bool { true }
    func sessionSelectionOwner() -> String? { nil }
}

extension FlintSessionStateStoring {
    func persistProjection(_ session: FlintActiveSession, selection: FamilyActivitySelection?) -> Bool {
        if let group = self as? FlintGroupStore, group.defaults.usesRuleIndex {
            guard group.commitProjection(session, selection: selection) else { return false }
        } else {
            if let selection { saveSessionSelection(selection, sessionID: session.id) }
            saveActiveSession(session)
        }
        guard loadActiveSession() == session else { return false }
        return selection.map { loadSessionSelection(sessionID: session.id) == $0 } ?? true
    }

    func retireProjection() -> Bool {
        if let group = self as? FlintGroupStore, group.defaults.usesRuleIndex {
            guard group.commitProjection(nil, selection: nil) else { return false }
        } else {
            clearActiveSession()
            clearSessionSelection()
        }
        return !hasActiveSessionRecord() && sessionSelectionOwner() == nil
    }
}

extension FlintGroupStore: FlintSessionStateStoring {
    private struct SessionSelection: Codable {
        let sessionID: String
        let selection: FamilyActivitySelection
    }

    /// Use the same suite and durable projection as the session record.
    private static let sessionSelectionKey = "flint.activeSession.selection"

    fileprivate func commitProjection(_ session: FlintActiveSession?, selection: FamilyActivitySelection?) -> Bool {
        var values: [String: Any] = [:]
        do {
            if let session {
                values["flint.activeSession"] = try JSONEncoder().encode(session)
                if let selection {
                    values[Self.sessionSelectionKey] = try JSONEncoder().encode(
                        SessionSelection(sessionID: session.id, selection: selection))
                }
            } else {
                values["flint.activeSession"] = "cleared-v1"
                values[Self.sessionSelectionKey] = "cleared-v1"
            }
        } catch { return false }
        return defaults.commitRuleValues(values)
    }

    public func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        guard let data = try? JSONEncoder().encode(SessionSelection(sessionID: sessionID, selection: selection)) else { return }
        defaults.storeSessionProjection(data, key: Self.sessionSelectionKey)
    }

    public func clearSessionSelection() {
        defaults.storeSessionProjection(nil, key: Self.sessionSelectionKey)
    }

    public func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? {
        guard let data = defaults.ruleObject(Self.sessionSelectionKey) as? Data,
              let saved = try? JSONDecoder().decode(SessionSelection.self, from: data),
              saved.sessionID == sessionID else { return nil }
        return saved.selection
    }

    public func sessionSelectionOwner() -> String? {
        guard let data = defaults.ruleObject(Self.sessionSelectionKey) as? Data,
              let saved = try? JSONDecoder().decode(SessionSelection.self, from: data) else { return nil }
        return saved.sessionID
    }
}

/// Everything `FlintSessionController` touches outside its own logic.
public struct FlintSessionEnvironment {
    /// nil means the App Group is unavailable.
    public var store: () -> FlintSessionStateStoring?
    public var shield: FlintSessionShielding
    /// Safari writes use the same "flint" owner; shield.clear() releases them on every end.
    public var webRestrictions: FlintSessionWebRestricting
    public var registrar: FlintSessionActivityRegistering
    public var isAuthorized: () -> Bool
    public var clock: FlintClock
    public var shortSessionStrategy: FlintSessionAutoClearPlan.ShortSessionStrategy
    /// Where `FlintSessionHealth` persists.
    public var healthDefaults: () -> UserDefaults?
    /// The cross-process protection ledger (Harder waits; ADR-012 §8). nil = unavailable.
    public var ledger: () -> FlintProtectionLedger?
    /// Re-publishes the shared status projection after a committed change (lanes K/H read it).
    public var publishStatus: () -> Void
    /// The cross-process session-transition lock (R-20). nil = no App Group container, where
    /// only the process-local lock applies (and no shared record can be read anyway).
    public var transitionLock: () -> FlintSessionTransitionLock?
    var requiresTransitionLock = false
    /// How long a monitor callback waits for that lock. Longer than an app-side wait: a skipped
    /// end leaves the block on until the host next reconciles, so the extension waits out
    /// another process's short transition rather than give up.
    public var monitorLockTimeout: TimeInterval
    /// Blocks the calling thread for the given seconds: the monitor waits out an end callback
    /// that arrived up to `FlintTimeIntegrity.endSlack` early.
    public var wait: (TimeInterval) -> Void
    /// Live paths drain accepted pass work before any ordinary session transition.
    public var reconcileEmergencyPass: () -> Bool
    public var prepareNewSession: (String?) -> Result<Void, FlintEmergencyPassError>
    public var recoveryGate: () -> FlintPassRecoveryGate
    /// Fault seam for interrupted acceptance; the committed installing generation survives.
    public var afterStartCommit: () throws -> Void
    public var afterStartApplied: () throws -> Void
    public var reconcileOrdinaryBreaks: () -> Void
    public var captureRemovalGuard: () -> Bool
    public var removalGuardOffPending: () -> Bool
    public var reconcileRemovalGuard: () -> Void

    public init(
        store: @escaping () -> FlintSessionStateStoring?,
        shield: FlintSessionShielding,
        webRestrictions: FlintSessionWebRestricting,
        registrar: FlintSessionActivityRegistering,
        isAuthorized: @escaping () -> Bool,
        clock: FlintClock,
        shortSessionStrategy: FlintSessionAutoClearPlan.ShortSessionStrategy = FlintSessionAutoClearPlan.shortSessionStrategy,
        healthDefaults: @escaping () -> UserDefaults?,
        ledger: @escaping () -> FlintProtectionLedger? = { nil },
        publishStatus: @escaping () -> Void = {},
        transitionLock: @escaping () -> FlintSessionTransitionLock? = { nil },
        monitorLockTimeout: TimeInterval = 6,
        wait: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        reconcileEmergencyPass: @escaping () -> Bool = { true },
        prepareNewSession: @escaping (String?) -> Result<Void, FlintEmergencyPassError> = { _ in .success(()) },
        recoveryGate: @escaping () -> FlintPassRecoveryGate = { .enforcing },
        afterStartCommit: @escaping () throws -> Void = {},
        afterStartApplied: @escaping () throws -> Void = {},
        reconcileOrdinaryBreaks: @escaping () -> Void = {},
        captureRemovalGuard: (() -> Bool)? = nil,
        removalGuardOffPending: (() -> Bool)? = nil,
        reconcileRemovalGuard: @escaping () -> Void = { FlintRemovalGuardReconciler.reconcile() }
    ) {
        self.store = store
        self.shield = shield
        self.webRestrictions = webRestrictions
        self.registrar = registrar
        self.isAuthorized = isAuthorized
        self.clock = clock
        self.shortSessionStrategy = shortSessionStrategy
        self.healthDefaults = healthDefaults
        self.ledger = ledger
        self.publishStatus = publishStatus
        self.transitionLock = transitionLock
        self.monitorLockTimeout = monitorLockTimeout
        self.wait = wait
        self.reconcileEmergencyPass = reconcileEmergencyPass
        self.prepareNewSession = prepareNewSession
        self.recoveryGate = recoveryGate
        self.afterStartCommit = afterStartCommit
        self.afterStartApplied = afterStartApplied
        self.reconcileOrdinaryBreaks = reconcileOrdinaryBreaks
        self.captureRemovalGuard = captureRemovalGuard ?? { FlintRemovalGuardSettings.capture() }
        self.removalGuardOffPending = removalGuardOffPending ?? {
            guard case let .value(value, _) = FlintRemovalGuardPreference.Store()?.load() else { return false }
            return value.deferredOffUntil != nil
        }
        self.reconcileRemovalGuard = reconcileRemovalGuard
    }

    public static var live: FlintSessionEnvironment {
        var environment = FlintSessionEnvironment(
            store: { FlintGroupStore() },
            shield: LiveSessionShield(),
            webRestrictions: FlintSessionWebRestrictionAdapter(
                writer: FlintManagedWebRestrictionWriter(), read: FlintWebRestrictions.readForEnforcement,
                recoveryGate: { FlintPassRecoveryGate.read() }, clock: .system
            ),
            registrar: LiveSessionRegistrar(),
            isAuthorized: { AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime },
            clock: .system,
            healthDefaults: { .flintGroup },
            ledger: { FlintProtectionLedger.appGroup() },
            publishStatus: { FlintProtectionStatus.publishAfterCommit() },
            transitionLock: { FlintSessionTransitionLock.appGroup() },
            reconcileEmergencyPass: { FlintEmergencyPassController.prepareForPolicyMutation() },
            prepareNewSession: { FlintEmergencyPassController().prepareForNewSession(focusOwnerID: $0) },
            recoveryGate: { FlintPassRecoveryGate.read() },
            reconcileOrdinaryBreaks: { FlintOrdinaryBreaks.policyDidChange() }
        )
        environment.requiresTransitionLock = true
        return environment
    }
}

/// What the monitor extension saw for a session activity.
public enum FlintSessionMonitorEvent: Equatable, Sendable {
    case intervalDidStart
    case intervalWillEndWarning
    case intervalDidEnd
}

/// What `reconcile()` found and did.
public struct FlintSessionReconcileReport: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case noSession
        case finishedExpired
        case running
    }

    public var outcome: Outcome
    /// The auto-clear was re-registered (time-zone change or iOS no longer held it).
    public var rearmed = false
    /// Re-registration was needed but iOS refused it (or the re-registration limit was hit).
    public var rearmFailed = false
    /// A session is recorded as running but Screen Time authorization is not approved.
    public var notAuthorized = false
    /// Another process held the session-transition lock: nothing was checked or changed; the
    /// next reconcile repeats it.
    public var transitionBusy = false
    /// A session record is stored but can't be read: its shield is kept, nothing is released.
    public var recordUnreadable = false
    public var recoveryApplying = false
    public var suspendedUntil: Date?
    public var timeVerdict: FlintTimeIntegrity.Verdict = .unverifiable
}

// MARK: - Controller

/// Orchestrates a "Block Now" session end-to-end: validate, register the `DeviceActivity`
/// auto-clear that ends the session while Flint is closed, apply shields, persist the
/// `FlintActiveSession`.
///
/// Ordering is the safety property: the auto-clear is registered **before** anything changes,
/// so if iOS refuses it (or Screen Time isn't authorized) no shield is applied and no session
/// is persisted — the UI can never show a block that has no out-of-app end. The new session is
/// then persisted before the previous registration is stopped and before the shield is written,
/// so the monitor extension (another process) always finds a record matching whatever shield
/// and registration exist. Each registration gets a unique activity name, so a late callback
/// for a replaced session can't end the new one.
public final class FlintSessionController {

    /// Prefix of every session activity name; also the exact name older builds registered.
    public static let monitorName = "flint.session"
    /// Prefix of every planned Pomodoro rest carrier (F01): `flint.pomo.<parentToken>.<restIndex>`.
    /// Deliberately outside `isSessionActivity`, so a rest carrier is never mistaken for the
    /// parent's own end registration.
    public static let pomodoroCarrierPrefix = "flint.pomo."

    /// Re-registrations allowed per session after its start (time-zone changes, an end iOS
    /// delivered early, a registration iOS dropped). Each one briefly holds an extra slot in the
    /// shared DeviceActivity pool, so a device that keeps misfiring can't drain it.
    public static let maximumRearms = 3
    /// Re-registrations after forward clock jumps, bounded separately from misfires.
    public static let maximumClockChangeRearms = 8

    /// Serializes start/stop/reconcile within a process: the UI, App Intents and the Focus
    /// filter can all reach the session at once. Across processes (host vs. the monitor
    /// extension) every transition also holds `FlintSessionTransitionLock` and reads the record
    /// inside it, so an old registration's callback can't clear a replacement (R-20).
    private static let lock = NSRecursiveLock()
    private static var transitionDepth = 0

    /// Take the cross-process transition lock for the outermost transition in this process (the
    /// caller holds `Self.lock`). nil = another process holds it past the timeout: the caller
    /// changes nothing.
    private func beginTransition(timeout: TimeInterval? = nil) -> FlintSessionTransitionLock.Hold? {
        if Self.transitionDepth > 0 { Self.transitionDepth += 1; return .nested }
        guard let lock = env.transitionLock() else {
            guard !env.requiresTransitionLock else {
                FlintStorageDiagnostics.note("Session transition lock unavailable"); return nil
            }
            Self.transitionDepth += 1
            return .nested
        }
        guard let hold = lock.acquire(timeout: timeout) else { return nil }
        Self.transitionDepth += 1
        return hold
    }

    private func endTransition(_ hold: FlintSessionTransitionLock.Hold) {
        Self.transitionDepth -= 1
        hold.end()
    }

    /// Run `body` as one session transition: the in-process lock plus the cross-process
    /// `FlintSessionTransitionLock`, re-entrant within this process — so other authorities (the
    /// Emergency Pass, rule edits) can hold the transition around their own read-decide-persist
    /// and still call into this controller. nil = another process held it past the timeout and
    /// `body` didn't run. Lock order: this transition, then any ledger transaction.
    public func withTransition<T>(timeout: TimeInterval? = nil, _ body: () throws -> T) rethrows -> T? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let transition = beginTransition(timeout: timeout) else { return nil }
        defer { endTransition(transition) }
        return try body()
    }

    /// Called only before start or mutable pass-scope preparation. Unrelated policy
    /// transitions must not install a session as a side effect of taking the shared lock.
    /// A start preview may therefore finish applying an already-accepted pending session.
    public func prepareAcceptedInstallationForScope() {
        guard env.transitionLock() != nil else { return }
        _ = withTransition {
            let now = FlintLedgerInstant(clock: env.clock)
            if now.bootID == nil {
                guard let ledger = env.ledger(), case let .success(state) = ledger.peek(),
                      state.hasSettledPass(at: now) else { return }
            }
            persistence.drainAcceptedInstallation()
            // Crash recovery re-registers a chain's parent end; its rest carriers come back here
            // too, so a recovered chain never runs without its disclosed rests. Resolve any
            // lagging projection against authority first so `clockRearmCount` matches canonical.
            if let store = env.store(), let raw = store.loadActiveSession(), let plan = raw.pomodoro {
                let session: FlintActiveSession
                if let ledger = env.ledger() {
                    guard case let .success(state) = ledger.peek() else { return }
                    if let authority = state.sessionAuthority {
                        if authority.latest != nil {
                            guard !authority.provesIdle,
                                  let observed = authority.observedSession(matching: raw, clock: env.clock) else { return }
                            session = observed
                        } else {
                            session = raw
                        }
                    } else if state.sessionAuthorityVersion != nil {
                        return
                    } else {
                        session = raw
                    }
                } else {
                    session = raw
                }
                guard session.naturalEndObservedAt == nil, !isOver(session) else { return }
                repairPomodoroCarriers(session, plan: plan, in: store, now: env.clock.now(), wallMoved: false)
            }
        }
    }

    /// Whether the session's commitment is over by its logical (monotonic-governed) time.
    private func isOver(_ session: FlintActiveSession) -> Bool {
        session.isLogicallyExpired(clock: env.clock)
    }

    private let env: FlintSessionEnvironment
    private var persistence: FlintSessionPersistence { FlintSessionPersistence(environment: env) }

    public init(environment: FlintSessionEnvironment = .live) {
        self.env = environment
    }

    public var activeSession: FlintActiveSession? {
        guard let session = env.store()?.loadActiveSession(), session.naturalEndObservedAt == nil else { return nil }
        return session
    }

    /// Non-mutating check of whether an unexpired session is currently running.
    /// Fails closed to `.unavailable` if storage or protection state cannot be read.
    public func activeSessionState() -> FlintSessionActiveState {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let store = env.store() else { return .unavailable }
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { return .unavailable }
        guard let session = resolved.session else { return .idle }
        return isOver(session) ? .idle : .running
    }

    public var sessionRevision: UInt64? {
        withTransition { env.store().flatMap { persistence.authority(in: $0)?.revision } } ?? nil
    }

    public func acceptedStartResult(_ operationID: String) -> FlintAcceptedStartResult? {
        guard let ledger = env.ledger(), case let .success(state) = ledger.peek() else { return nil }
        return state.sessionAuthority?.acceptedStart(operationID)
    }

    /// Capture and persist identity/revision before a caller presents confirmation. A caller
    /// with an explicit operation ID keeps terminal replay; routes without one use the bounded
    /// fingerprint window or the Focus activation window.
    public func prepareStartToken(selection: FamilyActivitySelection, duration: TimeInterval,
        breakLevel: BreakLevel, name: String = "Focus", source: FlintSessionSource = .manual,
        origin: FlintSessionOrigin, ownerID: String? = nil, replacing: Bool = true,
        route: String, operationID: String? = nil, untilDeactivation: Bool = false,
        pomodoro: FlintPomodoroPlan? = nil,
        allowList: Bool = false) throws -> FlintSessionStartToken {
        guard let token = try withTransition({ () throws -> FlintSessionStartToken in
            prepareAcceptedInstallationForScope()
            try validateStartGate(origin: origin, ownerID: ownerID)
            guard let store = env.store() else { throw FlintSessionError.appGroupUnavailable }
            let resolved = persistence.resolve(in: store)
            guard resolved.available else { throw FlintSessionError.protectionStateUnavailable }
            if let session = resolved.session, isOver(session),
               !end(session, route: .completed, at: env.clock.now(), in: store) {
                throw FlintSessionError.protectionStateUnavailable
            }
            guard let authority = persistence.authority(in: store), env.ledger() != nil else {
                throw FlintSessionError.protectionStateUnavailable
            }
            let fingerprint = startFingerprint(selection: allowList ? Self.applicationOnly(selection) : selection,
                duration: duration, breakLevel: breakLevel,
                name: name, source: source, origin: origin, ownerID: ownerID, replacing: replacing,
                pomodoro: pomodoro, allowList: allowList)
            if let operationID, !operationID.isEmpty {
                if let old = authority.acceptedStart(operationID), old.fingerprint != fingerprint {
                    throw FlintSessionError.conflictingStartRequest
                }
                return FlintSessionStartToken(operationID: operationID,
                    expectedRevision: authority.acceptedStart(operationID)?.expectedRevision ?? authority.revision)
            }
            guard let ledger = env.ledger() else { throw FlintSessionError.protectionStateUnavailable }
            return try ledger.transaction { state in
                guard var value = state.sessionAuthority, value.isValid else { throw FlintSessionAuthorityError.generationMismatch }
                let token = value.requestToken(route: route, fingerprint: fingerprint,
                    at: FlintLedgerInstant(clock: env.clock), untilDeactivation: untilDeactivation)
                state.sessionAuthority = value
                return token
            }.get()
        }) else { throw FlintSessionError.protectionStateUnavailable }
        return token
    }

    public func deactivateStartRoute(_ route: String) {
        _ = withTransition {
            _ = env.ledger()?.transaction { state in state.sessionAuthority?.deactivate(route: route) }
        }
    }

    private func startFingerprint(selection: FamilyActivitySelection, duration: TimeInterval,
        breakLevel: BreakLevel, name: String, source: FlintSessionSource,
        origin: FlintSessionOrigin, ownerID: String?, replacing: Bool,
        pomodoro: FlintPomodoroPlan? = nil, allowList: Bool = false) -> String {
        FlintSessionStartParameters(duration: duration, tier: breakLevel,
            selection: env.shield.fingerprint(of: selection), name: name, source: source,
            origin: origin.rawValue, ownerID: ownerID, replacing: replacing,
            pomodoro: pomodoro,
            mode: allowList ? FlintSessionStartParameters.allowListMode : nil).fingerprint
    }

    private func validateStartGate(origin: FlintSessionOrigin, ownerID: String?) throws {
        let focusOwner = origin == .focusFilter ? ownerID ?? Self.focusFilterOwnerID : nil
        if case let .failure(error) = env.prepareNewSession(focusOwner) {
            switch error {
            case .resumeProtectionFirst: throw FlintSessionError.resumeProtectionFirst
            case .focusCycleRequired: throw FlintSessionError.focusCycleRequired
            default: throw FlintSessionError.protectionStateUnavailable
            }
        }
        switch env.recoveryGate() {
        case .enforcing: break
        case .suspended: throw FlintSessionError.resumeProtectionFirst
        case .unavailable: throw FlintSessionError.protectionStateUnavailable
        }
    }

    /// True for `flint.session` and every `flint.session.<token>` registration.
    public static func isSessionActivity(_ name: String) -> Bool {
        name == monitorName || name.hasPrefix(monitorName + ".")
    }

    /// True for a planned Pomodoro rest carrier (`flint.pomo.<token>.<restIndex>`).
    public static func isPomodoroCarrier(_ name: String) -> Bool {
        name.hasPrefix(pomodoroCarrierPrefix) && pomodoroToken(of: name) != nil
    }

    /// The chain token a rest carrier carries. A rest carrier only affects the parent whose
    /// token it carries; everything else must be treated as stale.
    static func pomodoroToken(of name: String) -> String? {
        guard name.hasPrefix(pomodoroCarrierPrefix) else { return nil }
        let rest = name.dropFirst(pomodoroCarrierPrefix.count)
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        let token = rest[rest.startIndex..<dot]
        let index = rest[rest.index(after: dot)...]
        guard !token.isEmpty, !index.isEmpty, index.allSatisfy(\.isNumber) else { return nil }
        return String(token)
    }

    /// The parent's stable chain token, derived from its immutable session id. It deliberately
    /// does not follow the parent's `monitorName`: a re-armed parent end (time-zone change,
    /// premature end, dropped registration) gets a new name, and its already-registered rest
    /// carriers must keep reconciling the same chain instead of turning stale.
    static func pomodoroChainToken(for session: FlintActiveSession) -> String {
        SHA256.hash(data: Data(session.id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func pomodoroCarrierName(sessionToken: String, restIndex: Int) -> String {
        "\(pomodoroCarrierPrefix)\(sessionToken).\(restIndex)"
    }

    /// Every rest carrier the parent's frozen plan registers.
    static func pomodoroCarrierNames(for session: FlintActiveSession) -> [String] {
        guard let plan = session.pomodoro else { return [] }
        return pomodoroCarrierNames(chainToken: pomodoroChainToken(for: session), plan: plan)
    }

    static func pomodoroCarrierNames(chainToken token: String, plan: FlintPomodoroPlan) -> [String] {
        plan.rests.map { pomodoroCarrierName(sessionToken: token, restIndex: $0.index) }
    }

    /// A rest carrier's registration: the rest's own wall span. A rest under DeviceActivity's
    /// 15-minute floor is padded to 15 minutes with `warningTime` landing on the logical rest end
    /// (the §4 deadline adapter), so the shield returns at the rest's real end.
    ///
    /// A rest always uses `.endWarning`, whatever strategy ordinary sessions use: padding a short
    /// rest without a warning would silently lengthen a disclosed planned rest to 15 minutes.
    static func pomodoroCarrierPlan(rest: FlintPomodoroPlan.Rest, start: Date, calendar: Calendar) -> FlintSessionAutoClearPlan {
        FlintSessionAutoClearPlan.make(start: start.addingTimeInterval(rest.start),
                                       end: start.addingTimeInterval(rest.end),
                                       calendar: calendar, strategy: .endWarning)
    }

    static func makeMonitorName() -> String {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        return "\(monitorName).\(token)"
    }

    // MARK: Pomodoro phase enforcement

    /// Stop everything one start attempt registered: the parent end and every rest carrier it
    /// pre-registered. Used by every failure exit after a registration (design §4).
    private func stopStartAttempt(monitorName: String, restCarriers: [String]) {
        env.registrar.stopMonitoring([monitorName] + restCarriers)
    }

    /// Stop the parent's own end registration and all of its planned rest carriers.
    private func stopSessionRegistrations(_ session: FlintActiveSession, also: [String] = []) {
        env.registrar.stopMonitoring([session.monitorName] + Self.pomodoroCarrierNames(for: session) + also)
    }

    /// Write the session store to match the parent's current phase: a planned rest clears the
    /// whole session store (its Safari restrictions live there too) and focus reapplies the
    /// session's frozen selection. Callers hold the transition lock.
    private func writePhaseShield(_ session: FlintActiveSession, in store: FlintSessionStateStoring?) {
        guard let store, let selection = sessionSelection(for: session, in: store) else {
            // Without the frozen targets focus could never be restored after a rest, so a rest is
            // not started at all (fail-closed: the shield stays as it is).
            if session.isInPomodoroRest(clock: env.clock) {
                FlintSessionHealth.update(in: env.healthDefaults()) {
                    $0.lastArmFailure = .init(sessionName: session.name,
                        reason: "pomodoro_rest_without_targets", at: env.clock.now())
                }
            }
            return
        }
        if session.isInPomodoroRest(clock: env.clock) {
            env.shield.clear()
            return
        }
        try? Self.applyShield(selection, for: session, shield: env.shield)
        var current = session
        if session.pomodoro != nil, session.endsAt != nil,
           !env.registrar.registeredActivityNames().contains(session.monitorName) {
            // A rest cleared this cause's Safari keys, and restoring them needs a dependable end:
            // repair the parent's end registration first, as host reconcile would (design §4).
            _ = rearm(session, in: store, now: env.clock.now(), reason: .repair)
            if let updated = store.loadActiveSession(), updated.id == session.id { current = updated }
        }
        if current.endsAt == nil || env.registrar.registeredActivityNames().contains(current.monitorName) {
            env.webRestrictions.reconcile(current, clock: env.clock)
        }
    }

    /// Report the planned-rest boundaries the chain has crossed, once each. The marker lives on
    /// the session record under the transition lock, so a duplicate callback from the monitor or
    /// the host cannot emit the same rest twice (design §7).
    ///
    /// A terminal transition passes `persist: false`: it reports every boundary the chain crossed
    /// up to its logical end (all of them for a finished chain) just before its terminal event,
    /// and the record it would mark is about to be retired.
    private func observePlannedRests(_ session: FlintActiveSession, plan: FlintPomodoroPlan,
                                     in store: FlintSessionStateStoring?, now: Date, persist: Bool = true) {
        guard let position = session.pomodoroPhase(clock: env.clock) else { return }
        let current = position.phase?.index ?? plan.phases.count
        let emitted = session.pomodoroObservedPhase ?? 0
        guard current > emitted else { return }
        let start = session.startedAt
        let confidence: FlintEventTimeConfidence? = session.remainingCheckpoint?.timeUncertain == true
            ? FlintEventTimeConfidence.uncertain(reason: "time_uncertain") : nil
        // ADR-012 §11 origin: the monitor extension observes host-dead boundaries; the host
        // observes them while reconciling.
        let origin = Bundle.main.bundleURL.pathExtension == "appex" ? "monitor" : "startup_reconciliation"
        // Entering phase `index` starts the rest at `index` (if it is one) and ends the rest at
        // `index - 1` (if that was one). Both boundaries are recorded against the logical wall
        // equivalent, so a late observation is inferred rather than silently placed at "now".
        for index in (emitted + 1)...current {
            if let rest = plan.rests.first(where: { $0.phaseIndex == index }) {
                let boundary = start.addingTimeInterval(rest.start)
                FlintSessionLifecycle.didObservePlannedRest(session, index: rest.index, kind: .started,
                    logicalAt: boundary, breakEnd: start.addingTimeInterval(rest.end), origin: origin, observedAt: now,
                    inferred: now.timeIntervalSince(boundary) > Self.plannedRestInferenceWindow,
                    timeConfidence: confidence)
            }
            if let rest = plan.rests.first(where: { $0.phaseIndex == index - 1 }) {
                let boundary = start.addingTimeInterval(rest.end)
                FlintSessionLifecycle.didObservePlannedRest(session, index: rest.index, kind: .ended,
                    logicalAt: boundary, breakEnd: nil, origin: origin, observedAt: now,
                    inferred: now.timeIntervalSince(boundary) > Self.plannedRestInferenceWindow,
                    timeConfidence: confidence)
            }
        }
        guard persist else { return }
        let updated = session.observingPomodoroPhase(current)
        // The marker and its ledger checkpoint move together, or not at all.
        guard let store, store.loadActiveSession() == session else { return }
        if let ledger = env.ledger() {
            guard case .success = ledger.transaction({ state in
                guard var authority = state.sessionAuthority else {
                    throw FlintSessionAuthorityError.generationMismatch
                }
                try authority.checkpoint(updated)
                state.sessionAuthority = authority
            }) else { return }
        }
        store.saveActiveSession(updated)
    }

    /// How late a rest boundary observation may be and still count as observed rather than
    /// inferred (design §7: "more than about 2 s after the boundary").
    static let plannedRestInferenceWindow: TimeInterval = 2

    /// Derive the phase and make the shield match it, then report crossed rest boundaries.
    private func reconcilePomodoroPhase(_ session: FlintActiveSession, in store: FlintSessionStateStoring?, now: Date) {
        guard let plan = session.pomodoro else { return }
        writePhaseShield(session, in: store)
        // The shield write may have re-armed the parent (a new monitor name): observe against
        // the record as it now stands so the marker persists.
        let current = store?.loadActiveSession().flatMap { $0.id == session.id ? $0 : nil } ?? session
        observePlannedRests(current, plan: plan, in: store, now: now)
    }

    /// A planned-rest carrier callback. Its name is only a wake-up: the logical phase decides,
    /// so an early callback during focus never releases the shield, and a late one can only
    /// delay a rest (fail-closed). A carrier whose token is not the current parent's is stale
    /// and is stopped without touching anything else (design §4).
    public func handlePomodoroCarrier(_ event: FlintSessionMonitorEvent, activity: String) {
        guard Self.isPomodoroCarrier(activity) else { return }
        Self.lock.lock(); defer { Self.lock.unlock() }
        // Busy past the monitor timeout: change nothing. Unlike a session end, a dropped rest-end
        // wake-up leaves the rest open until the carrier's next callback or a host reconcile
        // (documented limit in docs/architecture/pomodoro-chain.md §4).
        guard let transition = beginTransition(timeout: env.monitorLockTimeout) else { return }
        defer { endTransition(transition) }
        defer { env.reconcileOrdinaryBreaks() }
        defer { env.reconcileRemovalGuard() }
        defer { env.publishStatus() }
        guard env.reconcileEmergencyPass(), env.recoveryGate().permitsApplication else {
            _ = finishNaturalEndWithoutOutcome()
            return
        }
        let store = env.store()
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { return }
        guard let session = resolved.session else {
            env.registrar.stopMonitoring([activity])
            return
        }
        let now = env.clock.now()
        if Self.pomodoroToken(of: activity) != Self.pomodoroChainToken(for: session) {
            // Not this chain's carrier: retire it. Its wake-up still reconciles the current
            // parent's phase, which is derived from logical time alone and is idempotent.
            env.registrar.stopMonitoring([activity])
            if session.pomodoro != nil, !isOver(session) { reconcilePomodoroPhase(session, in: store, now: now) }
            return
        }
        if isOver(session) {
            // The chain's end, observed through a rest carrier: classify it exactly like the
            // parent's own end callback, so a late observation is never an on-time completion.
            handleMonitorEvent(.intervalWillEndWarning, activity: session.monitorName)
            return
        }
        reconcilePomodoroPhase(session, in: store, now: now)
    }

    // MARK: Start

    /// Start an immediate block. `duration <= 0` means open-ended (until manually stopped),
    /// which only Easy may use (ADR-012 §1).
    ///
    /// `allowList: true` starts an Allow List session instead: everything Screen Time can shield
    /// stays blocked except the selection's applications. Its exceptions are applications only —
    /// category and website picks are dropped before validation, and an allow list that names no
    /// application is refused before anything is written (ADR-012 §7, PC-53). Tier rights,
    /// confirmation, waits and replacement arbitration are the block list's, unchanged.
    ///
    /// While another session runs: `replacing: false` (an additive start, e.g. a Focus turning on)
    /// is refused with `capacityUnavailable` — iOS Flint runs one session at a time; with
    /// `replacing: true` the replacement is decided by ADR-012 §2/§3 against the running
    /// session's tier: a dominating replacement is allowed; a weaker one is allowed for Easy,
    /// waits for Harder (the wait persists; ask again after it to replace), and is denied for
    /// Hardcore. A replacement without the running session's own frozen targets can't prove
    /// dominance and counts as weakening. `confirmed` is the user's explicit confirmation of the
    /// new rights (a Hardcore start needs it, including via automation — §2); a background
    /// origin never completes a Harder wait (`confirmInFlint`).
    @discardableResult
    public func startBlockNow(
        selection: FamilyActivitySelection,
        duration: TimeInterval,
        breakLevel: BreakLevel,
        name: String = "Focus",
        source: FlintSessionSource = .manual,
        origin: FlintSessionOrigin,
        ownerID: String? = nil,
        requestID: String? = nil,
        expectedRevision: UInt64? = nil,
        replacing: Bool = true,
        confirmed: Bool = false,
        replacementConfirmed: Bool? = nil,
        pomodoro: FlintPomodoroPlan? = nil,
        allowList: Bool = false,
        typingChallenge: Bool = false
    ) throws -> FlintActiveSession {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let transition = beginTransition() else { throw FlintSessionError.protectionStateUnavailable }
        defer { endTransition(transition) }

        prepareAcceptedInstallationForScope()
        // This precedes even the idempotent request return: a pass-ended request must not
        // appear protected or recreate its occurrence under the global exception.
        try validateStartGate(origin: origin, ownerID: ownerID)

        guard let store = env.store() else { throw FlintSessionError.appGroupUnavailable }
        guard env.isAuthorized() else { throw FlintSessionError.notAuthorized }
        // A Pomodoro chain commits its whole frozen plan (design §1/§2): the parent's duration,
        // its fingerprint and its rest carriers all derive from it, never from the caller.
        let committedDuration = pomodoro?.totalDuration ?? duration
        guard committedDuration.isFinite else { throw FlintSessionError.protectionStateUnavailable }

        // An Allow List session's exceptions are individually picked applications; category and
        // website picks cannot be expressed as exceptions, so they are dropped before anything
        // is measured or written.
        let sessionTargets = allowList ? Self.applicationOnly(selection) : selection
        if allowList {
            switch FlintSelectionValidation.issue(for: sessionTargets, context: .allowList) {
            case .emptyAllowList?: throw FlintSessionError.emptyAllowList
            case let .tooManyTokens(count, cap)?: throw FlintSessionError.tooManyTokens(count: count, cap: cap)
            case .emptySelection?, nil: break
            }
        } else {
            let counts = env.shield.counts(of: sessionTargets)
            guard counts.total > 0 else { throw FlintSessionError.emptySelection }
            if counts.applications > FlintShieldLimits.tokenCap {
                throw FlintSessionError.tooManyTokens(count: counts.applications, cap: FlintShieldLimits.tokenCap)
            }
            if counts.webDomains > FlintShieldLimits.tokenCap {
                throw FlintSessionError.tooManyTokens(count: counts.webDomains, cap: FlintShieldLimits.tokenCap)
            }
        }
        if committedDuration > 0 {
            switch FlintSessionAutoClearPlan.issue(forDuration: committedDuration, strategy: env.shortSessionStrategy) {
            case .tooShort?:
                let floor = env.shortSessionStrategy == .floor
                    ? FlintSessionAutoClearPlan.minimumInterval : FlintSessionAutoClearPlan.minimumDuration
                throw FlintSessionError.durationTooShort(minimumMinutes: Int(floor / 60))
            case .tooLong?:
                throw FlintSessionError.durationTooLong(maximumMinutes: Int(FlintSessionAutoClearPlan.maximumDuration / 60))
            case nil:
                break
            }
        }

        let kind: FlintCauseState.Kind = source == .pomodoro ? .pomodoro : .session
        switch FlintProtectionPolicy.issue(forNew: kind, tier: breakLevel, duration: committedDuration > 0 ? committedDuration : nil) {
        case .needsFiniteEnd?: throw FlintSessionError.needsFiniteEnd
        case .tooLong?: throw FlintSessionError.durationTooLong(maximumMinutes: Int(FlintSessionAutoClearPlan.maximumDuration / 60))
        case .nonPositive?: throw FlintSessionError.durationTooShort(minimumMinutes: 1)
        case nil: break
        }

        // Sample wall and monotonic time together: the planned duration is measured from this
        // anchor, so the logical end equals the (whole-second) wall end in a steady clock.
        let wallNow = env.clock.now()
        let monotonicNow = env.clock.monotonic()
        let now = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: wallNow)
        let endsAt = committedDuration > 0 ? now.addingTimeInterval(committedDuration.rounded(.up)) : nil
        let calendar = env.clock.calendar()
        if let endsAt {
            switch FlintSessionAutoClearPlan.issue(
                from: now,
                to: endsAt,
                calendar: calendar,
                strategy: env.shortSessionStrategy
            ) {
            case .tooShort?:
                let floor = env.shortSessionStrategy == .floor
                    ? FlintSessionAutoClearPlan.minimumInterval : FlintSessionAutoClearPlan.minimumDuration
                throw FlintSessionError.durationTooShort(minimumMinutes: Int(floor / 60))
            case .tooLong?:
                throw FlintSessionError.durationTooLong(
                    maximumMinutes: FlintSessionAutoClearPlan.maximumDurationMinutes(startingAt: now, in: calendar)
                )
            case nil:
                break
            }
        }

        // Arbitrate against a running session before anything changes (ADR-012 §2/§3). A record
        // that exists but can't be read is unknown protection: never overwrite it (§8).
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { throw FlintSessionError.protectionStateUnavailable }
        var current = resolved.session
        if let expired = current, isOver(expired) {
            guard end(expired, route: .completed, at: wallNow, in: store) else {
                throw FlintSessionError.protectionStateUnavailable
            }
            current = nil
        }
        let operationID = requestID ?? UUID().uuidString
        let fingerprint = startFingerprint(selection: sessionTargets, duration: committedDuration, breakLevel: breakLevel,
            name: name, source: source, origin: origin, ownerID: ownerID, replacing: replacing,
            pomodoro: pomodoro, allowList: allowList)
        if let accepted = acceptedStartResult(operationID) {
            guard accepted.fingerprint == fingerprint else { throw FlintSessionError.conflictingStartRequest }
            if accepted.outcome == .running, let current, current.id == accepted.sessionID { return current }
            throw FlintSessionError.startAlreadyEnded(sessionID: accepted.sessionID, outcome: accepted.outcome)
        }
        guard let beforeAuthority = persistence.authority(in: store) else { throw FlintSessionError.protectionStateUnavailable }
        let effectiveExpectedRevision: UInt64?
        if let expectedRevision {
            if beforeAuthority.revision == expectedRevision {
                effectiveExpectedRevision = expectedRevision
            } else if beforeAuthority.allowsNaturalCompletionHandoff(fromPreparedRevision: expectedRevision) {
                effectiveExpectedRevision = beforeAuthority.revision
            } else {
                throw FlintSessionError.staleStartRevision
            }
        } else {
            effectiveExpectedRevision = nil
        }
        let needsHardcoreConfirmation: Bool
        if case .allow(confirm: true) = FlintProtectionPolicy.decideStart(
            kind: kind, newTier: breakLevel, duration: committedDuration > 0 ? committedDuration : nil, capacityAvailable: true),
           !confirmed {
            needsHardcoreConfirmation = true
        } else {
            needsHardcoreConfirmation = false
        }
        let finite = endsAt == nil ? nil : FlintRemovalGuardSettings.captureFinite(defaults: env.healthDefaults())
        let removalGuard = breakLevel == .hardcore && env.captureRemovalGuard()
        var needsReplacementConfirmation = false
        var replacementAfterHarderWait = false
        var replacingRunningName: String? = nil
        if let running = current, !isOver(running) {
            guard replacing else {
                throw FlintSessionError.capacityUnavailable(runningName: running.name,
                                                            until: running.stableLogicalEnd(clock: env.clock))
            }
            if running.removalGuard == true, env.removalGuardOffPending() {
                throw FlintSessionError.replacementDenied(until: running.stableLogicalEnd(clock: env.clock), guardOffPending: true)
            }
            if let captured = running.allFiniteGuard, captured != finite {
                guard let defaults = env.healthDefaults() else { throw FlintSessionError.protectionStateUnavailable }
                let intent = FlintRemovalGuardPreference.Store(defaults: defaults,
                    key: FlintRemovalGuardPreference.allActiveBlocksKey).load()
                guard case let .value(value, _) = intent else { throw FlintSessionError.protectionStateUnavailable }
                if value.enabled, value.consentID == captured {
                    throw FlintSessionError.replacementDenied(until: running.stableLogicalEnd(clock: env.clock),
                        guardOffPending: value.deferredOffUntil != nil)
                }
            }
            // An unavailable or out-of-band weaker preference also cannot erase an already
            // accepted guard via otherwise dominating targets/duration.
            if running.removalGuard == true, !removalGuard {
                throw FlintSessionError.replacementDenied(until: running.stableLogicalEnd(clock: env.clock))
            }
            let targets = env.shield.targets(of: sessionTargets)
            let mode: FlintProtectionSnapshot<AnyHashable>.Mode = allowList
                ? .allowList(allowedApplications: targets.applications)
                : .blockList(applications: targets.applications, categories: targets.categories,
                             webDomains: targets.webDomains)
            let plannedRests = pomodoro?.rests.map {
                FlintPlannedRestWindow(start: now.addingTimeInterval($0.start),
                                       end: now.addingTimeInterval($0.end))
            } ?? []
            let new = FlintProtectionSnapshot(mode: mode, tier: breakLevel, end: endsAt,
                                              plannedRests: plannedRests)
            let cause = causeState(of: running, at: now)
            // Dominance needs the running session's own frozen targets **and its mode**. Without
            // them (a session from an older build, or a lost snapshot) it can't be proven — the
            // picker selection is the user's current draft, not what is enforced — so the
            // replacement is weakening.
            let decision: FlintProtectionDecision
            if let oldSelection = store.loadSessionSelection(sessionID: running.id) {
                decision = FlintProtectionPolicy.decideReplace(new, over: snapshot(of: running, selection: oldSelection), for: cause)
            } else {
                decision = FlintProtectionPolicy.decide(.replaceWeaker, for: cause)
            }
            let hasReplacementConfirmation = replacementConfirmed ?? confirmed
            switch decision {
            case let .allow(confirm):
                if confirm, !hasReplacementConfirmation {
                    needsReplacementConfirmation = true
                    replacingRunningName = running.name
                }
            case .notApplicable:
                break
            case .deny, .deferUntil:
                // (`decide` never defers a replacement; treated as a denial if it ever did.)
                throw FlintSessionError.replacementDenied(until: running.stableLogicalEnd(clock: env.clock))
            case .wait:
                let scope = Self.replacementScope(tier: breakLevel, duration: committedDuration,
                                                  targets: env.shield.fingerprint(of: sessionTargets),
                                                  allowList: allowList, pomodoro: pomodoro)
                switch harderGate(for: running, kind: "replace", scope: scope,
                                  confirmed: hasReplacementConfirmation && origin == .appUI) {
                case .proceed: break
                case let .waiting(remaining): throw FlintSessionError.replacementWaiting(remaining: remaining)
                case .ready:
                    if origin == .appUI {
                        needsReplacementConfirmation = true
                        replacementAfterHarderWait = true
                        replacingRunningName = running.name
                    } else {
                        throw FlintSessionError.confirmInFlint
                    }
                case .unavailable: throw FlintSessionError.protectionStateUnavailable
                }
            }
        }
        if needsHardcoreConfirmation && needsReplacementConfirmation {
            throw FlintSessionError.needsConfirmation(
                replacementAfterHarderWait
                    ? .hardcoreReplacingAfterHarderWait(runningName: replacingRunningName)
                    : .hardcoreReplacing(runningName: replacingRunningName)
            )
        }
        if needsReplacementConfirmation {
            throw FlintSessionError.needsConfirmation(
                replacementAfterHarderWait
                    ? .replaceAfterHarderWait(runningName: replacingRunningName)
                    : .replaceRunning(runningName: replacingRunningName)
            )
        }
        if needsHardcoreConfirmation {
            throw FlintSessionError.needsConfirmation(.hardcoreStart)
        }

        let monitorName = Self.makeMonitorName()
        let plan = endsAt.map {
            FlintSessionAutoClearPlan.make(start: now, end: $0, calendar: env.clock.calendar(),
                                           strategy: env.shortSessionStrategy)
        }
        // Never strip a frozen Harder typing challenge on a Harder-to-Harder replacement;
        // mirror Harder committedCount inheritance so dominating replacements cannot launder it away.
        let effectiveTypingChallenge = breakLevel == .harder && (typingChallenge || current?.requiresTypingChallenge == true)
        let session = FlintActiveSession(
            name: name,
            startedAt: now,
            endsAt: endsAt,
            breakLevel: breakLevel,
            monitorName: monitorName,
            monotonicStart: monotonicNow,
            bootSessionID: env.clock.bootSessionID(),
            autoClearTimeZoneID: plan?.timeZoneIdentifier,
            autoClearUTCOffset: plan?.utcOffsetAtEnd,
            usesEndWarning: plan.map(\.usesEndWarning),
            contractVersion: FlintActiveSession.currentContractVersion,
            origin: origin.rawValue,
            ownerID: ownerID,
            plannedDuration: endsAt.map { $0.timeIntervalSince(wallNow) },
            startRequestID: operationID,
            removalGuard: removalGuard, allFiniteGuard: finite,
            hardcoreGeneration: removalGuard ? FlintRemovalGuardSettings.hardcoreGeneration(env.healthDefaults()) : nil,
            pomodoro: pomodoro,
            pomodoroObservedPhase: pomodoro.map { _ in 0 },
            allowListMode: allowList ? true : nil,
            typingChallenge: effectiveTypingChallenge ? true : nil
        ).checkpointed(clock: env.clock)
        let previous = current
        let previousSelection = previous.flatMap { store.loadSessionSelection(sessionID: $0.id) }
        guard env.webRestrictions.prepareReplacement(session, replacing: previous, clock: env.clock) else {
            throw FlintSessionError.protectionStateUnavailable
        }
        let restCarrierNames = pomodoro.map {
            Self.pomodoroCarrierNames(chainToken: Self.pomodoroChainToken(for: session), plan: $0)
        } ?? []

        // 1. The out-of-app end, before anything changes. A Pomodoro chain also pre-registers a
        //    carrier for every planned rest here, before acceptance commits (design §4): an
        //    unarmed rest would be a consistency failure, so the whole start is refused instead.
        //    Pool headroom is sampled before this attempt registers anything.
        let registeredBeforeAttempt = pomodoro == nil ? 0 : env.registrar.registeredActivityNames().count
        if let plan {
            do {
                try env.registrar.startMonitoring(monitorName, plan: plan)
            } catch {
                let reason = String(describing: error)
                FlintSessionHealth.update(in: env.healthDefaults()) {
                    $0.lastArmFailure = .init(sessionName: name, reason: reason, at: now)
                }
                FlintSessionLifecycle.didFailToArm(session, reason: "monitor_registration_failed", at: now)
                throw FlintSessionError.armingFailed(reason: reason)
            }
        }
        if let frozen = pomodoro {
            // Headroom: keep room for break, credit and recovery carriers (design §4).
            let needed = restCarrierNames.count + 1
            guard registeredBeforeAttempt + needed <= FlintArmingHealth.observedActivityThreshold - 2 else {
                stopStartAttempt(monitorName: monitorName, restCarriers: restCarrierNames)
                let reason = "insufficient_activity_capacity"
                FlintSessionHealth.update(in: env.healthDefaults()) {
                    $0.lastArmFailure = .init(sessionName: name, reason: reason, at: now)
                }
                FlintSessionLifecycle.didFailToArm(session, reason: reason, at: now)
                throw FlintSessionError.armingFailed(reason: reason)
            }
            for rest in frozen.rests {
                let carrier = restCarrierNames[rest.index - 1]
                do {
                    try env.registrar.startMonitoring(carrier, plan: Self.pomodoroCarrierPlan(
                        rest: rest, start: now, calendar: env.clock.calendar()))
                } catch {
                    let reason = String(describing: error)
                    stopStartAttempt(monitorName: monitorName, restCarriers: restCarrierNames)
                    FlintSessionHealth.update(in: env.healthDefaults()) {
                        $0.lastArmFailure = .init(sessionName: name, reason: reason, at: now)
                    }
                    FlintSessionLifecycle.didFailToArm(session, reason: reason, at: now)
                    throw FlintSessionError.armingFailed(reason: reason)
                }
            }
            // Registered is not observed (design §4): iOS must actually hold the parent end and
            // every rest carrier before the chain is accepted, or none of it is.
            let held = env.registrar.registeredActivityNames()
            guard ([monitorName] + restCarrierNames).allSatisfy(held.contains) else {
                let reason = "registration_not_observed"
                stopStartAttempt(monitorName: monitorName, restCarriers: restCarrierNames)
                FlintSessionHealth.update(in: env.healthDefaults()) {
                    $0.lastArmFailure = .init(sessionName: name, reason: reason, at: now)
                }
                FlintSessionLifecycle.didFailToArm(session, reason: reason, at: now)
                throw FlintSessionError.armingFailed(reason: reason)
            }
        }

        // Acceptance and the recoverable generation commit together before the projection or
        // shield. A crash here is replay of this installation, never a second start.
        var commitFailure: FlintSessionAuthorityError?
        do {
            guard let ledger = env.ledger() else { throw FlintSessionError.protectionStateUnavailable }
            try ledger.transaction { state in
                guard var authority = state.sessionAuthority else { throw FlintSessionAuthorityError.generationMismatch }
                do {
                    try authority.install(session, selection: JSONEncoder().encode(sessionTargets), source: source,
                        operationID: operationID, fingerprint: fingerprint, expectedRevision: effectiveExpectedRevision,
                        at: FlintLedgerInstant(clock: env.clock),
                        previousSelection: try previousSelection.map { try JSONEncoder().encode($0) })
                } catch let error as FlintSessionAuthorityError {
                    commitFailure = error
                    throw error
                }
                if let previous, session.breakLevel == .harder,
                   let inherited = state.harder[previous.id]?.committedCount, inherited > 0 {
                    // Carry forward active Harder friction escalation across replacements so a new
                    // session ID cannot launder a 300s/900s wait back down to 60s (P1-2).
                    var nextHarder = state.harder[session.id] ?? .init()
                    nextHarder.committedCount = max(nextHarder.committedCount, inherited)
                    state.harder[session.id] = nextHarder
                }
                state.sessionAuthority = authority
            }.get()
        } catch {
            // Nothing this attempt registered may outlive it (design §4 pre-registration).
            stopStartAttempt(monitorName: monitorName, restCarriers: restCarrierNames)
            switch commitFailure {
            case .staleRevision: throw FlintSessionError.staleStartRevision
            case .conflictingReuse: throw FlintSessionError.conflictingStartRequest
            case .alreadyAccepted:
                if let accepted = acceptedStartResult(operationID) {
                    guard accepted.fingerprint == fingerprint else { throw FlintSessionError.conflictingStartRequest }
                    if accepted.outcome == .running, let saved = persistence.resolve(in: store).session,
                       saved.id == accepted.sessionID { return saved }
                    if accepted.outcome != .running {
                        throw FlintSessionError.startAlreadyEnded(sessionID: accepted.sessionID, outcome: accepted.outcome)
                    }
                }
            case .generationMismatch, nil: break
            }
            throw FlintSessionError.protectionStateUnavailable
        }
        try env.afterStartCommit()

        // 2. Commit the record and its frozen targets together before applying the shield.
        guard store.persistProjection(session, selection: sessionTargets) else {
            throw FlintSessionError.protectionStateUnavailable
        }
        // Today's picker default stays the block-list selection: an Allow List session's
        // exceptions must never become what the next ordinary session blocks.
        if !allowList { store.saveSelection(sessionTargets) }

        // 3. Apply before retiring the previous dependable end. If the host dies here, the
        // installing generation can recover while the last-good predecessor remains finite.
        do {
            try Self.applyShield(sessionTargets, for: session, shield: env.shield)
        } catch {
            // Unreachable after the count checks above, but never leave a half-started session:
            // drop the new registrations and give the previous session back its record and end.
            stopStartAttempt(monitorName: monitorName, restCarriers: restCarrierNames)
            _ = env.ledger()?.transaction { state in
                if beforeAuthority.latest == nil, var failed = state.sessionAuthority {
                    try failed.terminate(session, outcome: .failedToApply, route: "failed_to_apply", at: env.clock.now())
                    state.sessionAuthority = failed
                    state.resetHarder(cause: session.id)
                    return
                }
                var restored = beforeAuthority
                restored.revision = (state.sessionAuthority?.revision ?? restored.revision) + 1
                if restored.latest != nil { restored.latest?.revision = restored.revision }
                if restored.tombstone != nil { restored.tombstone?.generationRevision = restored.revision }
                restored.acceptedStarts.append(.init(operationID: operationID, session: session,
                    outcome: .failedToApply, acceptedAt: FlintLedgerInstant(clock: env.clock),
                    fingerprint: fingerprint, expectedRevision: expectedRevision))
                if restored.acceptedStarts.count > FlintSessionAuthority.startMemory { restored.acceptedStarts.removeFirst() }
                state.sessionAuthority = restored
                state.resetHarder(cause: session.id)
            }
            if let previous {
                guard store.persistProjection(previous, selection: previousSelection) else {
                    throw FlintSessionError.protectionStateUnavailable
                }
                if !isOver(previous) { rearm(previous, in: store, now: now, reason: .repair) }
            } else {
                guard store.retireProjection() else { throw FlintSessionError.protectionStateUnavailable }
            }
            throw error
        }

        // The auto-end is armed and the shield succeeded. Safari belongs to this same cause's
        // store, so every existing whole-store teardown releases it without a second clear.
        env.webRestrictions.reconcile(session, clock: env.clock)

        guard persistence.markApplied(session) else { throw FlintSessionError.protectionStateUnavailable }
        if let previous, previous.monitorName != monitorName {
            // The superseded parent's own end and every planned rest carrier retire with it.
            stopSessionRegistrations(previous)
        }
        try env.afterStartApplied()
        env.reconcileOrdinaryBreaks()
        env.reconcileRemovalGuard()

        FlintSessionHealth.update(in: env.healthDefaults()) {
            $0.lastArmFailure = nil
            $0.lastTimeAnomaly = nil
            $0.unauthorizedSince = nil
            $0.lastRefusal = nil
        }
        guard persistence.emitStartIfPending(session) else { throw FlintSessionError.protectionStateUnavailable }
        env.publishStatus()
        return session
    }

    // MARK: Mid-session add-only tightening (INV-1..9)

    /// Add-only tightening of the active block-list focus session.
    ///
    /// Enforces all nine anti-bypass invariants inside `withTransition`:
    ///  - Distinguishes missing container/store from lock contention (`.unavailable` vs `.transitionBusy`);
    ///  - Drains any committed Emergency Pass (`env.reconcileEmergencyPass()`) before checking `recoveryGate()`;
    ///  - Resolves authoritative state via `persistence.resolve(in: store)` and verifies `active.id == expectedSessionID`;
    ///  - Rejects Allow List sessions (`.notAllowedForAllowList`) and active 5-min ordinary breaks (`.ordinaryBreakActive`);
    ///  - Loads `store.loadSessionSelection(sessionID: active.id)` directly (never falling back to Today's picker);
    ///  - Computes a pure monotonic union (`FamilyActivitySelection(includeEntireCategory:)`) and validates
    ///    both 50-token caps before persisting with verified readback;
    ///  - Defers shield application during Pomodoro planned rests (`.rest` and `.longRest`), invalidates any
    ///    pending Harder break wait, rolls back on shield throw with verified readback (preserving selection
    ///    and logging `FlintSessionHealth.lastArmFailure` on double-fault), and leaves `FlintActiveSession`
    ///    commitment fields and `DeviceActivityCenter` registrations untouched.
    public func tightenBlockList(
        expectedSessionID: String,
        additions: FamilyActivitySelection
    ) -> FlintSessionTightenOutcome {
        Self.lock.lock(); defer { Self.lock.unlock() }
        // Distinguish unavailable container/store/lock from another process holding the transition lock (INV-5).
        guard env.store() != nil else { return .unavailable }
        if Self.transitionDepth == 0, env.requiresTransitionLock, env.transitionLock() == nil {
            FlintStorageDiagnostics.note("Session transition lock unavailable")
            return .unavailable
        }
        guard let transition = beginTransition() else { return .transitionBusy }
        defer { endTransition(transition) }

        // Drain any committed Emergency Pass before checking recoveryGate or reading the session (INV-5).
        guard env.reconcileEmergencyPass() else { return .unavailable }
        switch env.recoveryGate() {
        case .enforcing: break
        case .suspended: return .recoverySuspended
        case .unavailable: return .unavailable
        }
        guard env.isAuthorized() else { return .notAuthorized }

        guard let store = env.store(), store.isProtectionStateReadable() else { return .unavailable }
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { return .unavailable }
        guard let active = resolved.session else {
            if let ledger = env.ledger(), case let .success(state) = ledger.peek(),
               state.sessionAuthority?.tombstone?.sessionID == expectedSessionID {
                return .sessionEnded
            }
            return .noActiveSession
        }

        // Anti-TOCTOU session binding and logical expiry checks (INV-5).
        guard active.id == expectedSessionID else { return .sessionChanged }
        guard active.naturalEndObservedAt == nil, !isOver(active) else { return .sessionEnded }

        // Block-list sessions only (INV-2).
        guard !active.isAllowList else { return .notAllowedForAllowList }

        // Option A ordinary break exclusion: reject while any 5-min break is active or restoring (INV-7).
        guard let ledger = env.ledger(), case let .success(ledgerState) = ledger.peek() else {
            return .unavailable
        }
        let nowInstant = FlintLedgerInstant(clock: env.clock)
        if let grants = ledgerState.ordinaryGrants {
            guard grants.isValid else { return .unavailable }
            let hasActiveBreak = grants.records.contains { record in
                record.endReason == nil || record.applicationPending || record.remaining(at: nowInstant) > 0
            }
            if hasActiveBreak {
                return .ordinaryBreakActive
            }
        }

        // Direct frozen snapshot read only — NEVER fall back to sessionSelection(for:in:) or loadSelection() (INV-5).
        guard let frozen = store.loadSessionSelection(sessionID: active.id) else {
            return .unavailable
        }

        // Pure monotonic set union and dual 50-token cap pre-validation (INV-1, INV-4).
        let evaluation = FlintSessionTightenDraftEvaluation.evaluate(frozen: frozen, additions: additions)
        guard evaluation.addedCounts.total > 0 else {
            return .noNewTargets
        }
        if evaluation.capOverflow.exceedsAny {
            return .tokenCapExceeded(evaluation.capOverflow)
        }

        // Persist merged selection and verify readback before touching OS shields (INV-6).
        let merged = evaluation.merged
        store.saveSessionSelection(merged, sessionID: active.id)
        guard store.loadSessionSelection(sessionID: active.id) == merged else {
            FlintSessionHealth.update(in: env.healthDefaults()) {
                $0.lastArmFailure = .init(
                    sessionName: active.name,
                    reason: "tighten_selection_readback_failed",
                    at: env.clock.now()
                )
            }
            return .unavailable
        }

        // Pomodoro planned rest (.rest and .longRest): persist only; withhold shields until next focus round (INV-8).
        if active.isInPomodoroRest(clock: env.clock) {
            invalidatePendingBreakWait(in: ledger)
            env.publishStatus()
            return .appliedDeferredToFocus(
                merged: merged,
                added: evaluation.newlyAdded,
                addedCounts: evaluation.addedCounts
            )
        }

        // Apply merged block-list shield immediately; roll back to frozen on throw (INV-6).
        do {
            try Self.applyShield(merged, for: active, shield: env.shield)
        } catch {
            store.saveSessionSelection(frozen, sessionID: active.id)
            let rollbackVerified = store.loadSessionSelection(sessionID: active.id) == frozen
            FlintSessionHealth.update(in: env.healthDefaults()) {
                $0.lastArmFailure = .init(
                    sessionName: active.name,
                    reason: rollbackVerified
                        ? "tighten_shield_apply_failed: \(error)"
                        : "tighten_rollback_readback_failed: \(error)",
                    at: env.clock.now()
                )
            }
            // Never call clearSessionSelection(); on double-fault, reconcile() heals forward once storage recovers.
            return .unavailable
        }

        invalidatePendingBreakWait(in: ledger)
        env.publishStatus()
        return .applied(
            merged: merged,
            added: evaluation.newlyAdded,
            addedCounts: evaluation.addedCounts
        )
    }

    /// Clear any pending Harder break wait (`grants.pending` + `harder[key].pending` with kind `"break"`)
    /// after tightening succeeds so a stale `waitScope` cannot fail `confirmBreak` later (INV-7).
    /// Leaves `committedCount` and any pending `"stop"` wait untouched.
    private func invalidatePendingBreakWait(in ledger: FlintProtectionLedger) {
        guard case let .success(snapshot) = ledger.peek() else { return }
        let hasPendingGrant = snapshot.ordinaryGrants?.pending != nil
        let hasPendingHarderBreak = snapshot.harder.values.contains { $0.pending?.kind == "break" }
        guard hasPendingGrant || hasPendingHarderBreak else { return }
        _ = ledger.transaction { state in
            if let pending = state.ordinaryGrants?.pending {
                for key in state.harder.keys
                    where state.harder[key]?.pending?.operationID == pending.operationID
                    && state.harder[key]?.pending?.kind == "break" {
                    state.cancelHarderWait(cause: key)
                }
                state.ordinaryGrants?.pending = nil
            }
            for key in state.harder.keys where state.harder[key]?.pending?.kind == "break" {
                state.cancelHarderWait(cause: key)
            }
        }
    }

    // MARK: Mid-session monotonic duration extension (Batch 2, INV-E1..INV-E11)

    /// Monotonically extends a running timed, non-Pomodoro focus session (Block List or Allow
    /// List across Easy, Harder, and Hardcore break levels) by `additionalMinutes >= 1`.
    ///
    /// Enforces all 11 anti-bypass invariants (`INV-E1..INV-E11`) and Scout Core-seam checks
    /// inside `Self.lock` + transition lock:
    ///  - Container/store/lock unavailability (`.unavailable`) vs transition contention (`.transitionBusy`);
    ///  - `reconcileEmergencyPass()` + `recoveryGate()` before `isAuthorized()` & `isProtectionStateReadable()`;
    ///  - Stale-identity, natural-end, tombstone, Pomodoro, open-ended, Removal Guard deferred-off,
    ///    and ordinary-break / grants-validity gates;
    ///  - Single `FlintLedgerInstant` + `frozenClock` preserving `env.clock.calendar`;
    ///  - Calendar- and DST-aware `<= 23h 59m` real + wall-clock cap and fall-back repeated-hour guard;
    ///  - Arm new monitor -> commit `authority.extend` -> save + readback -> `markApplied` (with
    ///    `authority.restorePrevious` double-fault rollback) -> retire old monitor;
    ///  - Cancel all pending Harder waits on `active.id` preserving `committedCount` and Easy Break
    ///    Budgets, clear only `lastArmFailure`, reconcile Removal Guard, publish status BEFORE
    ///    emitting `.extended`, and mark `extensionEventEmitted = true`.
    public func extendActiveSession(
        expectedSessionID: String,
        additionalMinutes: Int
    ) -> FlintSessionExtendOutcome {
        Self.lock.lock(); defer { Self.lock.unlock() }

        // Step 1: Distinguish missing container/store/lock from lock contention (Adjustment 5).
        guard env.store() != nil else { return .unavailable }
        if Self.transitionDepth == 0, env.requiresTransitionLock, env.transitionLock() == nil {
            FlintStorageDiagnostics.note("Session transition lock unavailable")
            return .unavailable
        }
        guard let transition = beginTransition() else { return .transitionBusy }
        defer { endTransition(transition) }

        // Step 2: Precondition gates in exact fail-closed order (Adjustments 4 & 5).
        guard env.reconcileEmergencyPass() else { return .unavailable }
        switch env.recoveryGate() {
        case .enforcing: break
        case .suspended: return .recoverySuspended
        case .unavailable: return .unavailable
        }
        guard env.isAuthorized() else { return .notAuthorized }
        guard let store = env.store(), store.isProtectionStateReadable() else { return .unavailable }
        guard let ledger = env.ledger() else { return .unavailable }
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { return .unavailable }
        guard let active = resolved.session else {
            if case let .success(state) = ledger.peek(),
               state.sessionAuthority?.tombstone?.sessionID == expectedSessionID {
                return .sessionEnded
            }
            return .noActiveSession
        }

        guard active.id == expectedSessionID else { return .sessionChanged }
        guard active.pomodoro == nil else { return .notAllowedForPomodoro }
        guard let oldEnd = active.endsAt else { return .openEndedSession }
        guard active.naturalEndObservedAt == nil else { return .sessionEnded }

        // Sample one atomic instant and preserve env.clock.calendar on frozenClock (Adjustment 5).
        let observation = FlintLedgerInstant(clock: env.clock)
        var frozenClock = observation.clock
        frozenClock.calendar = env.clock.calendar
        guard !active.isLogicallyExpired(clock: frozenClock),
              let oldRemaining = active.logicalRemaining(clock: frozenClock),
              oldRemaining.isFinite, oldRemaining > 0 else {
            return .sessionEnded
        }

        // Removal Guard deferred-off gate (Adjustment 4, B2 fail-closed).
        if active.removalGuard == true {
            if env.removalGuardOffPending() {
                return .removalGuardOffPending(until: active.stableLogicalEnd(clock: frozenClock))
            }
            guard let defaults = env.healthDefaults() else { return .unavailable }
            let intent = FlintRemovalGuardPreference.Store(
                defaults: defaults,
                key: FlintRemovalGuardPreference.key
            ).load()
            switch intent {
            case .unavailable:
                return .unavailable
            case .absent:
                break
            case let .value(value, _):
                if value.deferredOffUntil != nil {
                    return .removalGuardOffPending(until: active.stableLogicalEnd(clock: frozenClock))
                }
            }
        }
        if let captured = active.allFiniteGuard {
            guard let defaults = env.healthDefaults() else { return .unavailable }
            let intent = FlintRemovalGuardPreference.Store(
                defaults: defaults,
                key: FlintRemovalGuardPreference.allActiveBlocksKey
            ).load()
            switch intent {
            case .unavailable:
                return .unavailable
            case .absent:
                break
            case let .value(value, _):
                if value.enabled && value.consentID == captured && value.deferredOffUntil != nil {
                    return .removalGuardOffPending(until: active.stableLogicalEnd(clock: frozenClock))
                }
            }
        }

        // Ordinary break & grants validity gate (Adjustment 5).
        guard case let .success(ledgerState) = ledger.peek() else { return .unavailable }
        if let grants = ledgerState.ordinaryGrants {
            guard grants.isValid else { return .unavailable }
            let hasActiveBreak = grants.records.contains { record in
                record.endReason == nil || record.applicationPending || record.remaining(at: observation) > 0
            }
            if hasActiveBreak {
                return .ordinaryBreakActive
            }
        }

        // Math & calendar/DST-aware cap validation (Adjustments 3 & 5).
        guard additionalMinutes >= 1 else { return .nonPositiveDuration }
        let maxAddable = FlintSessionExtensionMath.maxAddableMinutes(for: active, clock: frozenClock)
        guard let evaluated = FlintSessionExtensionMath.evaluate(
            for: active,
            additionalMinutes: additionalMinutes,
            clock: frozenClock
        ) else {
            return .unavailable
        }
        guard additionalMinutes <= maxAddable && evaluated.isWithinCap else {
            return .durationCapExceeded(
                maxAddableMinutes: maxAddable,
                maxDurationMinutes: FlintSessionExtensionMath.maxDurationMinutes
            )
        }
        let start = evaluated.start
        let newEnd = evaluated.newEnd
        let newRemaining = evaluated.newRemaining
        let additionalSeconds = TimeInterval(additionalMinutes) * 60.0
        let oldPlanned = active.plannedDuration ?? oldEnd.timeIntervalSince(active.startedAt)
        let newPlanned = oldPlanned + additionalSeconds
        guard oldEnd.timeIntervalSince1970.isFinite,
              newEnd.timeIntervalSince1970.isFinite,
              observation.monotonic.isFinite,
              oldPlanned.isFinite,
              newPlanned.isFinite,
              newRemaining.isFinite,
              newEnd > oldEnd,
              newEnd > active.startedAt else {
            return .unavailable
        }

        // DST fall-back repeated-hour guard: never arm intervalStart == intervalEnd (Adjustment 3).
        if evaluated.isFallBackZeroWallSpan {
            FlintSessionHealth.update(in: env.healthDefaults()) {
                $0.lastArmFailure = .init(
                    sessionName: active.name,
                    reason: "extend_dst_fallback_zero_wall_span",
                    at: observation.wall
                )
            }
            return .armingFailed
        }

        // Require frozen target snapshot and revision headroom before arming a new monitor.
        guard let authority = ledgerState.sessionAuthority,
              authority.revision < UInt64.max - 2,
              let frozenSelection = store.loadSessionSelection(sessionID: active.id),
              let encodedSelection = try? JSONEncoder().encode(frozenSelection) else {
            return .unavailable
        }

        // Record clock anomaly before writing the fresh checkpoint so extending never launders
        // a wall-clock jump (Adjustment 5).
        recordTimeVerdict(resolved.timeVerdict, for: active, at: observation.wall)

        // Step 3: Build extended record with exact whole-second `lastRearmAt = start` and
        // `usesEndWarning = plan.usesEndWarning` for `validSessionWake` (Adjustment 4).
        let newMonitorName = Self.makeMonitorName()
        let plan = FlintSessionAutoClearPlan.make(
            start: start,
            end: newEnd,
            calendar: frozenClock.calendar(),
            strategy: .endWarning
        )
        let sameBoot: Bool
        if let checkpoint = active.remainingCheckpoint {
            sameBoot = checkpoint.elapsed(clock: frozenClock) != nil
        } else {
            sameBoot = FlintClock.isSameBootCandidate(active.bootSessionID, frozenClock.bootSessionID())
                && active.monotonicStart.map {
                    let delta = frozenClock.monotonic() - $0
                    return delta.isFinite && delta >= 0
                } == true
        }
        let newCheckpoint = FlintSessionRemainingCheckpoint(
            remaining: newRemaining,
            wall: observation.wall,
            monotonic: observation.monotonic,
            bootID: observation.bootID,
            overrun: 0,
            timeUncertain: active.remainingCheckpoint?.timeUncertain == true || !sameBoot
        )
        let extended = active.extended(
            endsAt: newEnd,
            plannedDuration: newPlanned,
            monitorName: newMonitorName,
            plan: plan,
            checkpoint: newCheckpoint,
            lastRearmAt: start
        )

        // Arm Step 1: Register new DeviceActivity monitor BEFORE mutating ledger or store.
        do {
            try env.registrar.startMonitoring(newMonitorName, plan: plan)
        } catch {
            FlintSessionHealth.update(in: env.healthDefaults()) {
                $0.lastArmFailure = .init(
                    sessionName: active.name,
                    reason: "extend_monitor_registration_failed: \(error)",
                    at: observation.wall
                )
            }
            return .armingFailed
        }

        // Commit Step 2: Advance authority ledger via `authority.extend`.
        guard case .success = ledger.transaction({ state in
            guard var currentAuthority = state.sessionAuthority else {
                throw FlintSessionAuthorityError.generationMismatch
            }
            try currentAuthority.extend(extended, selection: encodedSelection)
            state.sessionAuthority = currentAuthority
        }) else {
            env.registrar.stopMonitoring([newMonitorName])
            return .unavailable
        }

        // Double-fault-safe rollback helper using `authority.restorePrevious` (Adjustment 5).
        func rollbackAfterCommit(reason: String) -> FlintSessionExtendOutcome {
            let restoredInLedger: Bool
            if case .success = ledger.transaction({ state in
                guard var currentAuthority = state.sessionAuthority else {
                    throw FlintSessionAuthorityError.generationMismatch
                }
                try currentAuthority.restorePrevious(
                    active,
                    selection: encodedSelection,
                    retainingAppliedResources: false,
                    at: observation.wall
                )
                state.sessionAuthority = currentAuthority
            }) {
                restoredInLedger = true
            } else {
                restoredInLedger = false
            }
            if restoredInLedger && newMonitorName != active.monitorName {
                env.registrar.stopMonitoring([newMonitorName])
            }
            store.saveActiveSession(active)
            if restoredInLedger && store.loadActiveSession() == active {
                _ = persistence.markApplied(active)
            }
            FlintSessionHealth.update(in: env.healthDefaults()) {
                $0.lastArmFailure = .init(
                    sessionName: active.name,
                    reason: reason,
                    at: observation.wall
                )
            }
            return .unavailable
        }

        // Persist Step 3: Save projection & verify readback.
        store.saveActiveSession(extended)
        guard store.loadActiveSession() == extended else {
            return rollbackAfterCommit(reason: "extend_projection_readback_failed")
        }

        // Apply Step 4: Mark extended generation applied.
        guard persistence.markApplied(extended) else {
            return rollbackAfterCommit(reason: "extend_mark_applied_failed")
        }

        // Retire Step 5: Stop old monitor only after commit + readback + markApplied succeed.
        if active.monitorName != newMonitorName {
            env.registrar.stopMonitoring([active.monitorName])
        }

        // Housekeeping Step 6 (exact order per Adjustments 4, 6, 7, 8):
        // 6.1 Cancel ALL pending Harder waits on active.id ("break", "stop", "replace") and
        //     ordinaryGrants.pending, preserving committedCount and Easy Break Budgets.
        _ = ledger.transaction { state in
            state.cancelHarderWait(cause: active.id)
            if let pending = state.ordinaryGrants?.pending {
                for key in Array(state.harder.keys)
                    where state.harder[key]?.pending?.operationID == pending.operationID
                    && state.harder[key]?.pending?.kind == "break" {
                    state.cancelHarderWait(cause: key)
                }
                state.ordinaryGrants?.pending = nil
            }
            for key in Array(state.harder.keys) where state.harder[key]?.pending?.kind == "break" {
                state.cancelHarderWait(cause: key)
            }
        }
        // 6.2 Clear ONLY lastArmFailure (preserve lastRefusal).
        FlintSessionHealth.update(in: env.healthDefaults()) { $0.lastArmFailure = nil }
        // 6.3 Reconcile removal guard (zero Hardcore denyAppRemoval drop gap; refreshes report.until).
        env.reconcileRemovalGuard()
        // 6.4 Publish status BEFORE didExtend so GlanceLifecycleSink reads the fresh logicalEnd immediately.
        env.publishStatus()
        // 6.5 Emit .extended lifecycle event (History .rescheduled, CompletionNotifier reschedule, Live Activity).
        FlintSessionLifecycle.didExtend(extended, previousEndsAt: oldEnd, at: observation.wall)
        // 6.6 Mark extensionEventEmitted = true so subsequent resolve() never double-emits.
        _ = ledger.transaction { state in
            if state.sessionAuthority?.latest?.matches(extended) == true {
                state.sessionAuthority?.latest?.extensionEventEmitted = true
            }
        }

        return .extended(session: extended, previousEndsAt: oldEnd, addedMinutes: additionalMinutes)
    }

    // MARK: Shield

    /// The one session shield write. The session's own recorded mode decides which adapter call
    /// runs, so the start, the reconcile, the monitor's interval start and crash recovery can
    /// never write a different kind of shield than the record promises.
    static func applyShield(_ selection: FamilyActivitySelection, for session: FlintActiveSession,
                            shield: FlintSessionShielding) throws {
        if session.isAllowList { try shield.applyAllowList(selection) } else { try shield.applyBlockList(selection) }
    }

    /// An Allow List's exceptions are individually picked applications; category and website
    /// picks cannot be expressed as exceptions.
    static func applicationOnly(_ selection: FamilyActivitySelection) -> FamilyActivitySelection {
        var result = FamilyActivitySelection()
        result.applicationTokens = selection.applicationTokens
        return result
    }

    // MARK: Stop

    public func requestBreak() -> FlintBreakOutcome { FlintOrdinaryBreaks.requestForCurrentSession() }
    public func confirmBreak(_ request: FlintBreakAuthorization.Request) -> FlintBreakOutcome { FlintOrdinaryBreaks.confirm(request) }
    public func cancelBreak(_ request: FlintBreakAuthorization.Request) { FlintOrdinaryBreaks.cancel(request) }
    public func resumeBreakNow(grantID: String) -> Bool { FlintOrdinaryBreaks.resumeNow(grantID: grantID) }

    /// Whether an in-app stop is possible at all (immediately for Easy, after the persisted wait
    /// for Harder). Hardcore can't be stopped early — expiry or an Emergency Pass are its exits.
    public func canStop(_ session: FlintActiveSession) -> Bool {
        switch session.breakLevel {
        case .easy, .harder:
            return true
        case .hardcore:
            return isOver(session)
        }
    }

    /// Ask to end the running session early, through ADR-012 §2's stop row for its current tier.
    /// `route == .focusFilterOff` is an owner-ended request and only applies to a session the
    /// Focus filter owns. Easy needs `confirmed` (an explicit tap or an intent); Harder starts or
    /// resumes the persisted 60/300/900 s wait and stops only when asked again with `confirmed`
    /// after it has passed; Hardcore is denied. A session already past its end just completes.
    @discardableResult
    public func requestStop(route: FlintSessionEndRoute = .manualStop, confirmed: Bool) -> FlintSessionStopOutcome {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let transition = beginTransition() else { return .unavailable }
        defer { endTransition(transition) }
        guard env.reconcileEmergencyPass() else {
            return finishNaturalEndWithoutOutcome() ? .stopped : .unavailable
        }
        let store = env.store()
        let now = env.clock.now()
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { return .unavailable }
        guard let session = resolved.session else {
            if !resolved.releaseAlreadyObserved { env.shield.clear() }
            return .notApplicable
        }
        if isOver(session) {
            return end(session, route: .completed, at: now, in: store) ? .stopped : .unavailable
        }
        let ownerEnded = route == .focusFilterOff
        if ownerEnded, !isOwnedByFocusFilter(session) { return .notApplicable }

        switch FlintProtectionPolicy.decide(ownerEnded ? .ownerEnded : .stopEarly, for: causeState(of: session, at: now)) {
        case let .allow(confirm):
            if confirm, !confirmed { return .needsConfirmation }
            return end(session, route: route, at: now, in: store) ? .stopped : .unavailable
        case .wait:
            // Only the in-app stop completes a wait; every other route (Shortcut, Focus off, any
            // later one) may start or resume it, never finish it (§2 "no automatic completion").
            switch harderGate(for: session, kind: "stop", scope: [], confirmed: confirmed && route == .manualStop) {
            case .proceed:
                return end(session, route: route == .manualStop ? .harderWait : route, at: now, in: store) ? .stopped : .unavailable
            case let .waiting(remaining): return .waiting(remaining: remaining)
            case .ready: return .readyToConfirm
            case .unavailable: return .unavailable
            }
        case let .deny(reason):
            return .denied(reason, until: session.stableLogicalEnd(clock: env.clock))
        case .deferUntil, .notApplicable:
            return .notApplicable
        }
    }

    /// Cancel a pending Harder stop wait ("I'm good, go back"): spends nothing, keeps the count.
    public func cancelPendingStop() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let transition = beginTransition() else { return }
        defer { endTransition(transition) }
        guard let session = persistence.resolve(in: env.store()).session else { return }
        _ = env.ledger()?.transaction { state in
            if state.harder[session.id]?.pending?.kind == "stop" { state.cancelHarderWait(cause: session.id) }
        }
    }

    /// Unconditional teardown, kept for tests and for paths that already passed the policy. App
    /// entry points use `requestStop(route:confirmed:)`.
    func stop(route: FlintSessionEndRoute = .manualStop) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let transition = beginTransition() else { return }
        defer { endTransition(transition) }
        guard env.reconcileEmergencyPass() else { _ = finishNaturalEndWithoutOutcome(); return }
        let store = env.store()
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { return }
        guard let session = resolved.session else {
            if !resolved.releaseAlreadyObserved { env.shield.clear() }
            return
        }
        let now = env.clock.now()
        end(session, route: isOver(session) ? .completed : route, at: now, in: store)
    }

    /// Called when a timed session reaches its end (or the app notices it expired): clean up.
    public func finishIfExpired() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let transition = beginTransition() else { return }
        defer { endTransition(transition) }
        guard env.reconcileEmergencyPass() else { _ = finishNaturalEndWithoutOutcome(); return }
        let store = env.store()
        let now = env.clock.now()
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { _ = finishNaturalEndWithoutOutcome(); return }
        guard let session = resolved.session, isOver(session) else { return }
        end(session, route: .completed, at: now, in: store)
    }

    @discardableResult
    private func end(
        _ session: FlintActiveSession,
        route: FlintSessionEndRoute,
        at now: Date,
        in store: FlintSessionStateStoring?,
        allowMissingProjection: Bool = false
    ) -> Bool {
        guard let store, let authority = persistence.authority(in: store),
              authority.latest?.matches(session) == true else { return false }
        if let raw = store.loadActiveSession() {
            guard authority.latest?.matches(raw) == true else { _ = persistence.unavailable(); return false }
        } else if !allowMissingProjection || store.hasActiveSessionRecord() {
            _ = persistence.unavailable(); return false
        }
        let observation = FlintLedgerInstant(clock: env.clock)
        let endedAt = route == .completed ? observation.wall : now
        guard persistence.emitStartIfPending(session) else { return false }
        // Rest boundaries the chain crossed before this end are reported before its terminal
        // event, even when no callback or reconcile observed them in time (design §7).
        if let plan = session.pomodoro {
            observePlannedRests(session, plan: plan, in: store, now: observation.wall, persist: false)
        }
        guard let changed = persistence.terminate(session, outcome: route == .completed ? .completed : .stopped,
                                    route: route.rawValue, at: endedAt) else { return false }
        if changed, session.naturalEndObservedAt == nil { env.shield.clear() }
        if changed, route == .completed {
            let logicalEnd = endedAt.addingTimeInterval(-max(0, session.logicalOverrun(clock: observation.clock) ?? 0))
            FlintSessionLifecycle.didEnd(session, route: route, at: endedAt, logicalEnd: logicalEnd)
        } else if changed {
            FlintSessionLifecycle.didEnd(session, route: route, at: now)
        }
        // Forget the record before stopping its registration: iOS may deliver intervalDidEnd
        // for a stopped activity, and it must then find no matching session — never a live
        // one to "complete" or re-arm.
        guard store.retireProjection() else { _ = persistence.unavailable(); return false }
        stopSessionRegistrations(session)
        env.reconcileOrdinaryBreaks()
        env.reconcileRemovalGuard()
        // The session's Harder count ends with it (a new session starts from zero, §4); its
        // committed-operation records stay in the ledger's bounded memory.
        env.publishStatus()
        return true
    }

    /// Unknown pass storage cannot extend a positively known finite restriction. Retire only
    /// at its logical end, without inventing a completed outcome: a later readable pass outbox
    /// can still emit its accepted early end. Callers already hold the session transition.
    private func finishNaturalEndWithoutOutcome(activity: String? = nil) -> Bool {
        guard let store = env.store(), store.isProtectionStateReadable(), let raw = store.loadActiveSession(),
              raw.remainingCheckpoint?.isValid != false,
              activity == nil || raw.monitorName == activity else { return false }
        var known = raw
        if let ledger = env.ledger(), case let .success(state) = ledger.peek() {
            if let authority = state.sessionAuthority {
                guard authority.latest?.phase == .applied,
                      let observed = authority.observedSession(matching: raw, clock: env.clock) else { return false }
                known = observed
            } else if state.sessionAuthorityVersion != nil { return false }
        }
        // Re-anchor even before the end, so a subsequent jump in the new boot cannot release
        // early while the pass ledger remains unavailable.
        let observed = known.checkpointed(clock: env.clock)
        if observed != raw { store.saveActiveSession(observed) }
        guard store.loadActiveSession() == observed, isOver(observed) else { return false }
        _ = persistence.unavailable()
        if observed.naturalEndObservedAt != nil { return true }
        let session = observed.checkpointed(clock: env.clock, naturalEndObservedAt: env.clock.now())
        store.saveActiveSession(session)
        guard store.loadActiveSession() == session else { return false }
        env.shield.clear()
        // Keep this exact positive record until the generation tombstone can be written.
        stopSessionRegistrations(session)
        env.reconcileRemovalGuard()
        env.publishStatus()
        return true
    }

    /// Only the positively read-back termination outbox authorizes this route. In particular,
    /// a late replay still ends at acceptance, even if the session's natural end has passed.
    /// A successor or unreadable record is never cleared on the old operation's authority.
    @discardableResult
    func endCommittedEmergencyPass(_ committed: FlintActiveSession, at acceptedAt: Date) -> Bool {
        withTransition {
            guard let ledger = self.env.ledger(), case let .success(state) = ledger.peek(),
                  state.hasValidPassRecovery, let recovery = state.emergencyRecovery,
                  state.pass.lastOperationID == recovery.operationID, recovery.releasePending,
                  recovery.acceptedAt.wall == acceptedAt, recovery.scope.sessions.contains(committed),
                  let store = self.env.store(), store.isProtectionStateReadable() else { return false }
            let current = store.loadActiveSession()
            guard current != nil || !store.hasActiveSessionRecord() else { return false }
            guard current == nil || (current?.id == committed.id && current?.startedAt == committed.startedAt) else { return false }
            // A repaired registration may have changed its name; retire that actual owner.
            // Normalize any lagging projection (such as an interrupted Pomodoro carrier repair
            // whose incremented `clockRearmCount` committed before UserDefaults saved) against
            // authority so `persistence.terminate` does not fail with `.generationMismatch`.
            let candidate = current ?? committed
            let target: FlintActiveSession
            if let authority = self.persistence.authority(in: store), !authority.provesIdle {
                guard let observed = authority.observedSession(matching: candidate, clock: self.env.clock) else {
                    _ = self.persistence.unavailable()
                    return false
                }
                target = observed
            } else {
                target = candidate
            }
            guard self.end(target, route: .emergencyPass, at: acceptedAt, in: store,
                          allowMissingProjection: true) else { return false }
            // A repaired registration may have changed the parent's name; the pass ends the
            // chain, so every planned rest carrier of the committed record stops too.
            self.stopSessionRegistrations(committed)
            return true
        } ?? false
    }

    // MARK: Policy adapters (ADR-012)

    /// The session as the policy sees it. Sessions saved before the contract keep their legacy
    /// rights until they end (§12).
    private func causeState(of session: FlintActiveSession, at now: Date) -> FlintCauseState {
        let count = (try? env.ledger()?.read().get())?.harder[session.id]?.committedCount ?? 0
        return FlintCauseState(
            causeID: session.id,
            kind: .session,
            tier: session.breakLevel,
            isActive: !isOver(session),
            // Dominance compares against the logical end: after a forward wall jump the recorded
            // end is past, and a short replacement must not look like it outlasts it (§3, §9).
            end: session.stableLogicalEnd(clock: env.clock),
            harderCount: count,
            legacyRights: session.contractVersion == nil
        )
    }

    private func snapshot(of session: FlintActiveSession, selection: FamilyActivitySelection?) -> FlintProtectionSnapshot<AnyHashable> {
        let targets = selection.map(env.shield.targets(of:)) ?? FlintSessionTargets()
        // The mode is part of what the running session enforces: comparing a block list against
        // an allow list is never provable, so a mode change counts as weakening.
        let mode: FlintProtectionSnapshot<AnyHashable>.Mode = session.isAllowList
            ? .allowList(allowedApplications: targets.applications)
            : .blockList(applications: targets.applications, categories: targets.categories,
                         webDomains: targets.webDomains)
        let plannedRests: [FlintPlannedRestWindow]
        if let plan = session.pomodoro, let elapsed = session.pomodoroElapsed(clock: env.clock) {
            let wallNow = env.clock.now()
            let anchor = wallNow.addingTimeInterval(-elapsed)
            plannedRests = plan.rests.compactMap { rest in
                let end = anchor.addingTimeInterval(rest.end)
                guard end > wallNow else { return nil }
                return FlintPlannedRestWindow(start: max(wallNow, anchor.addingTimeInterval(rest.start)),
                                              end: end)
            }
        } else {
            plannedRests = []
        }
        return FlintProtectionSnapshot(mode: mode,
                                       // Logical: a forward jump must not shorten what it protects (§9).
                                       tier: session.breakLevel, end: session.stableLogicalEnd(clock: env.clock),
                                       plannedRests: plannedRests)
    }

    /// The Focus filter owns sessions it started; older builds marked them only by name.
    public func isOwnedByFocusFilter(_ session: FlintActiveSession) -> Bool {
        if let origin = session.origin {
            return origin == FlintSessionOrigin.focusFilter.rawValue
                && (session.ownerID ?? Self.focusFilterOwnerID) == Self.focusFilterOwnerID
        }
        return session.name == Self.legacyFocusFilterName
    }

    /// The owner id the Focus filter stamps on the sessions it starts (ADR-012 §3).
    public static let focusFilterOwnerID = "focus-filter"

    /// The name older builds gave Focus-filter sessions (their only ownership mark).
    public static let legacyFocusFilterName = "Focus Filter"

    /// What a replacement request is, as a stable scope: a different request — other targets,
    /// tier, duration or mode — needs a new wait (ADR-012 §4). `targets` is the shield's
    /// launch-stable fingerprint of the requested selection. The block-list scope is unchanged
    /// from before allow lists existed (persisted waits still match); the mode is named only by
    /// an Allow List request, so switching modes restarts the wait.
    static func replacementScope(tier: BreakLevel, duration: TimeInterval, targets: String,
                                 allowList: Bool = false, pomodoro: FlintPomodoroPlan? = nil) -> [String] {
        var parts = ["tier:\(tier.rawValue)", "duration:\(Int(duration))", "targets:\(targets)"]
        if allowList { parts.append("mode:\(FlintSessionStartParameters.allowListMode)") }
        if let pomodoro {
            parts.append("pomodoro:\(pomodoro.focusMinutes):\(pomodoro.restMinutes):\(pomodoro.rounds):\(pomodoro.longRestMinutes ?? 0):\(pomodoro.longRestEvery ?? 0)")
        }
        return parts
    }

    private enum HarderGate: Equatable {
        case proceed
        case waiting(TimeInterval)
        case ready
        case unavailable
    }

    /// The persisted Harder wait for one weakening operation (ADR-012 §4) in one ledger
    /// transaction: start or resume it, and commit it — counting it once — only when it has
    /// passed and the caller confirmed. A committed operation is remembered by id, so a crash
    /// between the commit and the teardown still proceeds on the next request.
    private func harderGate(for session: FlintActiveSession, kind: String, scope: [String], confirmed: Bool) -> HarderGate {
        guard let ledger = env.ledger() else { return .unavailable }
        let operationID = "\(kind).\(session.id).\(scope.joined(separator: ","))"
        let clock = env.clock
        let result = ledger.transaction { state -> HarderGate in
            let now = FlintLedgerInstant(clock: clock)
            if state.hasCommittedHarderWait(cause: session.id, operationID: operationID) { return .proceed }
            switch state.requestHarderWait(cause: session.id, kind: kind, scope: scope,
                                           operationID: operationID, at: now) {
            case let .waiting(remaining):
                return .waiting(remaining)
            case .matured:
                guard confirmed else { return .ready }
                switch state.commitHarderWait(cause: session.id, operationID: operationID, at: now) {
                case .committed, .alreadyCommitted: return .proceed
                case .notMatured, .nothingPending: return .unavailable
                }
            case .none:
                return .unavailable
            }
        }
        return (try? result.get()) ?? .unavailable
    }

    // MARK: Reconcile (launch; foreground and clock/time-zone changes once B3 wires them)

    /// Bring the session's out-of-app state back in line with its record: record any wall-clock
    /// skew first (a forward jump that ages the session out must not look like a clean
    /// completion), finish an expired session; for a running one, re-apply its shield and
    /// uninstall guard (idempotent — repairs a crash between record and shield), re-register its
    /// auto-clear when iOS no longer holds it or the time zone moved its wall-clock end, and flag
    /// it when Screen Time authorization is missing. Never extends or shortens `endsAt`.
    @discardableResult
    public func reconcile() -> FlintSessionReconcileReport {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let transition = beginTransition() else {
            var busy = FlintSessionReconcileReport(outcome: .running)
            busy.transitionBusy = true
            return busy
        }
        defer { endTransition(transition) }
        defer { env.reconcileOrdinaryBreaks() }
        defer { env.reconcileRemovalGuard() }
        guard env.reconcileEmergencyPass() else {
            var applying = FlintSessionReconcileReport(outcome: finishNaturalEndWithoutOutcome() ? .finishedExpired : .running)
            applying.recoveryApplying = true
            return applying
        }
        switch env.recoveryGate() {
        case .enforcing: break
        case let .suspended(until):
            var suspended = FlintSessionReconcileReport(outcome: .noSession)
            suspended.suspendedUntil = until
            return suspended
        case .unavailable:
            var unavailable = FlintSessionReconcileReport(outcome: finishNaturalEndWithoutOutcome() ? .finishedExpired : .running)
            unavailable.recoveryApplying = true
            return unavailable
        }
        let store = env.store()
        let now = env.clock.now()
        let resolved = persistence.resolve(in: store)
        guard resolved.available else {
            _ = finishNaturalEndWithoutOutcome()
            return FlintSessionReconcileReport(outcome: .running, rearmFailed: true, recordUnreadable: true)
        }
        guard let session = resolved.session else {
            if !resolved.releaseAlreadyObserved { env.shield.clear() }
            store?.clearSessionSelection()
            // No parent means every planned-rest carrier is an orphan.
            stopOrphanPomodoroCarriers(keepingToken: nil)
            FlintSessionHealth.update(in: env.healthDefaults()) { $0.unauthorizedSince = nil }
            return FlintSessionReconcileReport(outcome: .noSession)
        }

        let verdict = resolved.timeVerdict
        recordTimeVerdict(verdict, for: session, at: now)

        if isOver(session) {
            guard end(session, route: .completed, at: now, in: store) else {
                return FlintSessionReconcileReport(outcome: .running, rearmFailed: true, recordUnreadable: true)
            }
            FlintSessionHealth.update(in: env.healthDefaults()) { $0.unauthorizedSince = nil }
            var report = FlintSessionReconcileReport(outcome: .finishedExpired)
            report.timeVerdict = verdict
            return report
        }

        var report = FlintSessionReconcileReport(outcome: .running)
        report.timeVerdict = verdict

        // Not destructive: the status can read stale right after launch, and ending a Hardcore
        // session on a misread would be a bypass. Surface it instead.
        report.notAuthorized = !env.isAuthorized()
        FlintSessionHealth.update(in: env.healthDefaults()) {
            $0.unauthorizedSince = report.notAuthorized ? ($0.unauthorizedSince ?? now) : nil
        }

        var zoneMoved = false
        var drifted = false
        var rearmDeferred = false
        if let store, session.endsAt != nil {
            zoneMoved = !FlintSessionAutoClearPlan.isCurrent(for: session, in: env.clock.calendar())
            let missing = !env.registrar.registeredActivityNames().contains(session.monitorName)
            // A same-boot wall-clock change moved the registered wall end away from the logical
            // end: re-register so iOS ends it at the right moment (ADR-012 §9).
            if let wallEnd = session.endsAt, let logicalEnd = session.logicalEnd(clock: env.clock) {
                drifted = abs(wallEnd.timeIntervalSince(logicalEnd)) > FlintTimeIntegrity.discontinuityThreshold
            }
            if zoneMoved || missing || drifted {
                if zoneMoved { recordAnomaly(.timeZoneChanged, seconds: 0, session: session, at: now) }
                switch rearm(session, in: store, now: now, reason: .repair) {
                case .rearmed: report.rearmed = true
                case .failed: report.rearmFailed = true
                case .deferred: rearmDeferred = true
                }
            }
        }

        // Re-read after registration repair and right before writing: the monitor may have
        // ended this session. Never re-apply Safari without a dependable end for a timed cause.
        // A Pomodoro parent in a planned rest clears its own store instead (design §4), and
        // applyShield picks the block-list or allow-list write for the session's mode (F02).
        if let store, let current = store.loadActiveSession(), current.id == session.id {
            if let choice = sessionSelection(for: current, in: store) {
                if current.isInPomodoroRest(clock: env.clock) {
                    env.shield.clear()
                } else {
                    try? Self.applyShield(choice, for: current, shield: env.shield)
                    if current.endsAt == nil || env.registrar.registeredActivityNames().contains(current.monitorName) {
                        env.webRestrictions.reconcile(current, clock: env.clock)
                    }
                }
            }
            if let plan = current.pomodoro {
                // A time-zone change or forward clock jump moved the rest carriers' wall
                // instants: re-register the future ones from logical time once the parent repair
                // is not deferred (design §4).
                repairPomodoroCarriers(current, plan: plan, in: store, now: now,
                                       wallMoved: (zoneMoved || drifted) && !rearmDeferred)
                if let updated = store.loadActiveSession(), updated.id == current.id {
                    observePlannedRests(updated, plan: plan, in: store, now: now)
                }
            }
            stopOrphanPomodoroCarriers(keepingToken: current.pomodoro == nil ? nil : Self.pomodoroChainToken(for: current))
        } else {
            stopOrphanPomodoroCarriers(keepingToken: nil)
        }

        return report
    }

    /// Register the rest carriers that are missing for the chain's remaining rests, anchored to
    /// the parent's logical times. After a time-zone change or a same-boot wall-clock drift the
    /// existing registrations land on the wrong wall instants, so the remaining ones are replaced.
    /// A rest already under way is re-armed from now to its logical end, so focus still resumes
    /// on time without the host. Bounded by the clock-change re-arm budget so a device that keeps
    /// dropping registrations cannot drain the shared pool.
    private func repairPomodoroCarriers(_ session: FlintActiveSession, plan: FlintPomodoroPlan,
                                        in store: FlintSessionStateStoring, now: Date,
                                        wallMoved: Bool) {
        // The budget bounds re-registering carriers iOS dropped. A real time-zone change or wall
        // drift always re-times the remaining rests in place (same names, no extra pool slots).
        guard let elapsed = session.pomodoroElapsed(clock: env.clock),
              wallMoved || (session.clockRearmCount ?? 0) < Self.maximumClockChangeRearms else { return }
        let names = Self.pomodoroCarrierNames(for: session)
        let registered = env.registrar.registeredActivityNames()
        // The chain's wall-equivalent start after any same-boot clock change.
        let anchor = now.addingTimeInterval(-elapsed)
        var registeredAny = false
        for rest in plan.rests {
            let restStart = anchor.addingTimeInterval(rest.start)
            let restEnd = anchor.addingTimeInterval(rest.end)
            // A finished rest has no boundary left to arm.
            guard restEnd > now, rest.index - 1 < names.count else { continue }
            let name = names[rest.index - 1]
            guard wallMoved || !registered.contains(name) else { continue }
            // A rest under way keeps only its end: its carrier restarts now, and the §4 deadline
            // adapter's whole-minute warning lands at, or under a minute after, the logical rest
            // end (never before it: an early wake-up would find the rest still open).
            let carrier = restStart > now
                ? Self.pomodoroCarrierPlan(rest: rest, start: anchor, calendar: env.clock.calendar())
                : FlintSessionAutoClearPlan.make(start: FlintSessionAutoClearPlan.wholeSecond(atOrAfter: now),
                                                 end: restEnd, calendar: env.clock.calendar(),
                                                 strategy: .endWarning)
            // `DeviceActivityCenter` replaces the schedule for an existing name, so a repair
            // re-registers in place without a window in which the boundary cannot fire.
            do {
                try env.registrar.startMonitoring(name, plan: carrier)
                registeredAny = true
            } catch {
                FlintSessionHealth.update(in: env.healthDefaults()) {
                    $0.lastArmFailure = .init(sessionName: session.name,
                        reason: String(describing: error), at: now)
                }
            }
        }
        // In-place re-timing for a time-zone change or wall drift reuses the existing carrier
        // names (no extra pool slots) and `rearm(.clockChange)` already accounts for wall-ahead
        // jumps. Only charge `clockRearmCount` when replacing missing carriers iOS dropped.
        guard registeredAny, !wallMoved else { return }
        // Spend one clock re-arm so the repair loop stays bounded across launches, preserving
        // every commitment field (including `allowListMode`) and keeping ledger + store aligned.
        guard let stored = store.loadActiveSession(),
              stored.id == session.id,
              stored.monitorName == session.monitorName,
              stored.startedAt == session.startedAt else { return }
        let bounded = session.withClockRearmCount((session.clockRearmCount ?? 0) + 1)
        if let ledger = env.ledger() {
            guard case .success = ledger.transaction({ state in
                guard var authority = state.sessionAuthority else {
                    throw FlintSessionAuthorityError.generationMismatch
                }
                try authority.recordPomodoroCarrierRepair(bounded)
                state.sessionAuthority = authority
            }) else { return }
        }
        store.saveActiveSession(bounded)
    }

    /// Every `flint.pomo.*` registration that does not belong to the current parent is stale:
    /// a callback from it can only delay or release the wrong chain, so it is deregistered.
    private func stopOrphanPomodoroCarriers(keepingToken token: String?) {
        let names = env.registrar.registeredActivityNames().filter { name in
            guard Self.isPomodoroCarrier(name) else { return false }
            return token == nil || Self.pomodoroToken(of: name) != token
        }
        guard !names.isEmpty else { return }
        env.registrar.stopMonitoring(names.sorted())
    }

    /// `clockChange`: the interval ended early because the wall clock moved ahead — not iOS
    /// misfiring, so it neither waits out `repairInterval` nor spends `maximumRearms`.
    enum RearmReason { case repair, prematureEnd, clockChange }
    enum RearmOutcome { case rearmed, failed, deferred }

    /// Minimum spacing between repair re-registrations of one session (launch, foreground and
    /// time notifications can arrive in bursts).
    public static let repairInterval: TimeInterval = 60

    /// The session's own frozen targets; sessions saved by older builds have no snapshot and
    /// fall back to the picker selection they were started from. Two cases never fall back,
    /// because the picker no longer describes this session:
    ///  - an Allow List session: the picker is the block-list default, and re-applying it would
    ///    replace its allow list with a different shield. No snapshot means no re-apply — never
    ///    a clear, never a block-list write;
    ///  - a snapshot saved for another session: that later start already rewrote the picker
    ///    (snapshot, record, then picker), so nothing is re-applied and this session's last-good
    ///    native targets stay as they are (R-04).
    private func sessionSelection(for session: FlintActiveSession, in store: FlintSessionStateStoring) -> FamilyActivitySelection? {
        if let frozen = store.loadSessionSelection(sessionID: session.id) { return frozen }
        if session.isAllowList { return nil }
        if let owner = store.sessionSelectionOwner(), owner != session.id { return nil }
        return store.loadSelection()
    }

    /// Re-register `session`'s auto-clear for its remaining time under a fresh name: register
    /// the new name, persist it, then stop the old one — a callback from the old registration
    /// can then only arrive as a mismatch and is ignored.
    ///
    /// Repairs (registration missing, zone moved) are never refused while the session is live,
    /// only spaced by `repairInterval`; ends iOS delivered early are bounded by `maximumRearms`,
    /// so a device that keeps misfiring can't drain the shared registration pool.
    @discardableResult
    private func rearm(
        _ session: FlintActiveSession,
        in store: FlintSessionStateStoring,
        now: Date,
        reason: RearmReason
    ) -> RearmOutcome {
        guard let logicalEnd = session.logicalEnd(clock: env.clock), logicalEnd > now else { return .failed }
        switch reason {
        case .prematureEnd:
            guard (session.rearmCount ?? 0) < Self.maximumRearms else {
                FlintSessionHealth.update(in: env.healthDefaults()) {
                    $0.lastArmFailure = .init(sessionName: session.name,
                                              reason: "iOS kept ending this session early; its end is no longer re-registered",
                                              at: now)
                }
                return .failed
            }
        case .repair:
            // A backward jump (now < last) isn't deferred: the end must move with it now. The
            // re-arm stamps `lastRearmAt = now`, so repairs after it are spaced again.
            if let last = session.lastRearmAt, now.timeIntervalSince(last) < Self.repairInterval, now >= last {
                return .deferred
            }
        case .clockChange:
            // Its own bound: a clock that keeps reading ahead of elapsed time (drift, not a
            // jump) must not re-register forever. Past it, an early end is a misfire again.
            guard (session.clockRearmCount ?? 0) < Self.maximumClockChangeRearms else {
                return rearm(session, in: store, now: now, reason: .prematureEnd)
            }
        }
        let start = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: now)
        // Register the logical end: after a same-boot wall-clock change it differs from the
        // recorded wall end, which then moves with it (ADR-012 §9: remaining time is unchanged).
        let end = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: logicalEnd)
        let reanchored = session.endsAt.map { abs($0.timeIntervalSince(end)) > FlintTimeIntegrity.discontinuityThreshold } ?? false
        let plan = FlintSessionAutoClearPlan.make(start: start, end: max(end, start), calendar: env.clock.calendar(),
                                                  strategy: .endWarning)
        let name = Self.makeMonitorName()
        do {
            try env.registrar.startMonitoring(name, plan: plan)
        } catch {
            let message = String(describing: error)
            FlintSessionHealth.update(in: env.healthDefaults()) {
                $0.lastArmFailure = .init(sessionName: session.name, reason: message, at: now)
            }
            FlintSessionLifecycle.didFailToArm(session, reason: "monitor_registration_failed", at: now)
            return .failed
        }
        let repaired = session.rearmed(monitorName: name, plan: plan, at: now,
            countsTowardLimit: reason == .prematureEnd,
            countsTowardClockLimit: reason == .clockChange,
            endsAt: reanchored ? end : nil).checkpointed(clock: env.clock)
        let selection = sessionSelection(for: session, in: store).flatMap { try? JSONEncoder().encode($0) }
        guard let ledger = env.ledger(), case .success = ledger.transaction({ state in
            guard var authority = state.sessionAuthority else { throw FlintSessionAuthorityError.generationMismatch }
            try authority.rearm(repaired, selection: selection)
            state.sessionAuthority = authority
        }) else { env.registrar.stopMonitoring([name]); return .failed }
        func rollbackAfterCommit(reason: String) -> RearmOutcome {
            let restoredInLedger: Bool
            if case .success = ledger.transaction({ state in
                guard var authority = state.sessionAuthority else {
                    throw FlintSessionAuthorityError.generationMismatch
                }
                let restoreSelection = selection ?? authority.latest?.previousApplication?.selection
                try authority.restorePrevious(
                    session,
                    selection: restoreSelection,
                    retainingAppliedResources: false,
                    at: now
                )
                state.sessionAuthority = authority
            }) {
                restoredInLedger = true
            } else {
                restoredInLedger = false
            }
            if restoredInLedger && name != session.monitorName {
                env.registrar.stopMonitoring([name])
            }
            store.saveActiveSession(session)
            if restoredInLedger && store.loadActiveSession() == session {
                _ = persistence.markApplied(session)
            }
            FlintSessionHealth.update(in: env.healthDefaults()) {
                $0.lastArmFailure = .init(sessionName: session.name, reason: reason, at: now)
            }
            return .failed
        }
        store.saveActiveSession(repaired)
        guard store.loadActiveSession() == repaired else {
            return rollbackAfterCommit(reason: "rearm_projection_readback_failed")
        }
        guard persistence.markApplied(repaired) else {
            return rollbackAfterCommit(reason: "rearm_mark_applied_failed")
        }
        if session.monitorName != name { env.registrar.stopMonitoring([session.monitorName]) }
        // The running session is armed again: an earlier refusal is no longer current.
        // (Callers publish: the monitor callback, the reconcile, the start that repaired it.)
        FlintSessionHealth.update(in: env.healthDefaults()) { $0.lastArmFailure = nil }
        return .rearmed
    }

    private func recordTimeVerdict(_ verdict: FlintTimeIntegrity.Verdict, for session: FlintActiveSession, at now: Date) {
        switch verdict {
        case let .wallAhead(seconds): recordAnomaly(.wallAhead, seconds: seconds, session: session, at: now)
        case let .wallBehind(seconds): recordAnomaly(.wallBehind, seconds: seconds, session: session, at: now)
        case .consistent, .unverifiable: break
        }
    }

    private func recordAnomaly(
        _ kind: FlintSessionHealth.TimeAnomaly.Kind,
        seconds: TimeInterval,
        session: FlintActiveSession,
        at now: Date
    ) {
        FlintSessionHealth.update(in: env.healthDefaults()) {
            $0.lastTimeAnomaly = .init(kind: kind, seconds: seconds, sessionID: session.id, detectedAt: now)
        }
    }

    // MARK: Monitor extension entry point

    /// The monitor extension's whole session branch. Only the registration currently recorded
    /// on the active session can affect it:
    ///  - start: re-apply the saved selection's shield (the host already applied it; this keeps
    ///    the block if the host died mid-start) and the uninstall guard;
    ///  - end warning / interval end at the logical deadline: end it as completed — one that
    ///    arrives up to `endSlack` early first waits out the remainder, so it never releases early;
    ///  - interval end before `endsAt` (e.g. a time-zone change shifted the wall-clock end): keep
    ///    the block and re-register its end — never drop protection early; an early warning is
    ///    ignored because the interval end still follows;
    ///  - any other session name is a replaced registration: deregistered at its end, ignored.
    public func handleMonitorEvent(_ event: FlintSessionMonitorEvent, activity: String) {
        // An end that arrived a moment early (DeviceActivity resolves whole seconds) waits out
        // the remainder first, before taking any lock, so no other transition is held up by it.
        // This read is advisory: the decision below re-reads the record under the locks and
        // never ends before the logical deadline (ADR-012 §4; R-36).
        var waited = false
        if event != .intervalDidStart, let early = env.store()?.loadActiveSession(), early.monitorName == activity,
           let remaining = early.logicalRemaining(clock: env.clock), remaining > 0,
           remaining <= FlintTimeIntegrity.endSlack {
            env.wait(remaining)
            waited = true
        }
        Self.lock.lock(); defer { Self.lock.unlock() }
        // Still busy after the longer wait: change nothing. The host's next reconcile finds the
        // registration missing or drifted and repairs it; shields stay on meanwhile.
        guard let transition = beginTransition(timeout: env.monitorLockTimeout) else { return }
        defer { endTransition(transition) }
        defer { env.reconcileOrdinaryBreaks() }
        defer { env.reconcileRemovalGuard() }
        // The monitor's callbacks are the app-closed path: always republish what they changed
        // (unchanged content skips the widget reload).
        defer { env.publishStatus() }
        guard env.reconcileEmergencyPass(), env.recoveryGate().permitsApplication else {
            _ = finishNaturalEndWithoutOutcome(activity: activity)
            return
        }
        let store = env.store()
        let now = env.clock.now()
        let resolved = persistence.resolve(in: store)
        guard resolved.available else { _ = finishNaturalEndWithoutOutcome(activity: activity); return }
        let session = resolved.session

        guard let session, session.monitorName == activity else {
            // Only a proven terminal generation permits orphan cleanup. A different active
            // session means a replaced registration; its callback cannot touch the successor.
            if event == .intervalDidEnd {
                // Resolution has already validated the latest tombstone. Readable absence
                // alone never reaches this cleanup (ADR-012 §8; R-20).
                if session == nil, !resolved.releaseAlreadyObserved {
                    env.shield.clear()
                }
                env.registrar.stopMonitoring([activity])
            }
            return
        }

        switch event {
        case .intervalDidStart:
            if isOver(session) {
                handleMonitorEvent(.intervalDidEnd, activity: activity)
                return
            }
            if let store, sessionSelection(for: session, in: store) != nil {
                // A Pomodoro parent replays its phase: focus applies the shield, a rest keeps it
                // clear. An early callback therefore never releases during focus (design §4).
                if session.pomodoro != nil {
                    reconcilePomodoroPhase(session, in: store, now: now)
                } else {
                    writePhaseShield(session, in: store)
                }
            }

        case .intervalWillEndWarning, .intervalDidEnd:
            // Logical time decides with no slack (ADR-012 §4, §9): never before the deadline, and
            // a same-boot wall-clock jump can't end it early.
            if session.isLogicallyExpired(clock: env.clock) {
                recordTimeVerdict(resolved.timeVerdict, for: session, at: now)
                // Report a completion only for an on-time observation of the logical deadline.
                // A short session's padded carrier end after a missed warning is recovery, not a
                // successful short session (ADR-012 §4): record the adapter failure and leave the
                // outcome to focus history's reconciliation; so is any other late observation,
                // whose latency is recorded too (PC-76).
                let observation = FlintLedgerInstant(clock: env.clock)
                let lateness = max(0, session.logicalOverrun(clock: observation.clock) ?? 0)
                if let plan = session.pomodoro {
                    observePlannedRests(session, plan: plan, in: store, now: observation.wall, persist: false)
                }
                guard persistence.terminate(session,
                    outcome: lateness > FlintTimeIntegrity.onTimeWindow ? .unconfirmed : .completed,
                    route: lateness > FlintTimeIntegrity.onTimeWindow ? "natural_end_unconfirmed" : "completed",
                    at: observation.wall) == true else { return }
                if session.naturalEndObservedAt == nil { env.shield.clear() }
                if lateness > FlintTimeIntegrity.onTimeWindow {
                    let missedWarning = event == .intervalDidEnd && session.usesEndWarning == true
                    recordAnomaly(missedWarning ? .missedEndWarning : .lateEnd, seconds: lateness,
                                  session: session, at: observation.wall)
                } else {
                    let logicalEnd = observation.wall.addingTimeInterval(-lateness)
                    FlintSessionLifecycle.didEnd(session, route: .completed, at: observation.wall, logicalEnd: logicalEnd)
                }
                guard store?.retireProjection() == true else { _ = persistence.unavailable(); return }
                stopSessionRegistrations(session, also: [activity])
            } else if event == .intervalDidEnd, let store {
                // The interval is over, but the session isn't: keep the shield, re-register. A
                // forward wall-clock jump explains it, as does a wait that ended short of the
                // deadline (a local clock effect, not iOS misfiring); otherwise iOS ended it early.
                let verdict = resolved.timeVerdict
                let wallAhead: Bool
                if case .wallAhead = verdict { wallAhead = true } else { wallAhead = false }
                if wallAhead || waited {
                    recordTimeVerdict(verdict, for: session, at: now)
                    rearm(session, in: store, now: now, reason: .clockChange)
                    if wallAhead, let current = store.loadActiveSession(), current.id == session.id,
                       let plan = current.pomodoro {
                        repairPomodoroCarriers(current, plan: plan, in: store, now: now, wallMoved: true)
                    }
                } else {
                    recordAnomaly(.prematureEnd, seconds: session.logicalRemaining(clock: env.clock) ?? 0,
                                  session: session, at: now)
                    rearm(session, in: store, now: now, reason: .prematureEnd)
                }
            }
            // An early warning is ignored: the interval end that follows still ends the session.
        }
    }

}

// MARK: - Live adapters

final class LiveSessionShield: FlintSessionShielding {
    private let store = FlintShieldStore(named: "flint")

    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        FlintSelectionCounts(
            applications: selection.applicationTokens.count,
            categories: selection.categoryTokens.count,
            webDomains: selection.webDomainTokens.count
        )
    }

    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        FlintSessionTargets(
            applications: Set(selection.applicationTokens.map(AnyHashable.init)),
            categories: Set(selection.categoryTokens.map(AnyHashable.init)),
            webDomains: Set(selection.webDomainTokens.map(AnyHashable.init))
        )
    }

    func fingerprint(of selection: FamilyActivitySelection) -> String {
        let encoder = JSONEncoder()
        func encoded<T: Encodable>(_ tokens: Set<T>, _ tag: String) -> [String] {
            tokens.map { tag + ((try? encoder.encode($0))?.base64EncodedString() ?? "?") }
        }
        let parts = (encoded(selection.applicationTokens, "a:") + encoded(selection.categoryTokens, "c:")
                     + encoded(selection.webDomainTokens, "w:")
                     + ["entireCategory:\(selection.includeEntireCategory)"]).sorted()
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func applyBlockList(_ selection: FamilyActivitySelection) throws {
        try store.applyBlockList(
            applications: selection.applicationTokens,
            categories: selection.categoryTokens,
            webDomains: selection.webDomainTokens
        )
    }

    func applyAllowList(_ selection: FamilyActivitySelection) throws {
        try store.applyAllowList(allowedApplications: selection.applicationTokens)
    }

    func clear() { store.clear() }

    func retainsAppliedSettings() -> Bool { store.hasAppliedSettings }
}

final class LiveSessionRegistrar: FlintSessionActivityRegistering {
    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        let schedule = DeviceActivitySchedule(
            intervalStart: plan.intervalStart,
            intervalEnd: plan.intervalEnd,
            repeats: false,
            warningTime: plan.warningTime
        )
        try FlintScheduling.startMonitoring(name, during: schedule)
    }

    func stopMonitoring(_ names: [String]) { FlintScheduling.stopMonitoring(names) }

    func registeredActivityNames() -> Set<String> {
        Set(DeviceActivityCenter().activities.map(\.rawValue))
    }
}
#endif
