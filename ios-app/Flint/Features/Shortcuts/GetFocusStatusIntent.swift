#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import AppIntents
import Foundation
import FlintCore

/// Read-only failures for `GetFocusStatusIntent`. Storage or lock outages fail closed rather
/// than reporting "idle" (`isActive == false`).
enum FlintFocusStatusError: Error, LocalizedError, Equatable {
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Flint couldn’t read its protection state right now. Open Flint to check."
        }
    }
}

/// Strictly read-only, privacy-safe snapshot of Flint's current session, break, and Emergency Pass
/// recovery state. Never exposes custom user-authored session, schedule, or app-group names.
struct FlintFocusStatusSnapshot: Equatable, Sendable {
    let isActive: Bool
    let strictness: SessionBreakLevel?
    let endsAt: Date?
    let isOnBreak: Bool
    let isEmergencyRecovery: Bool
    let observedAt: Date?

    init(
        isActive: Bool,
        strictness: SessionBreakLevel?,
        endsAt: Date?,
        isOnBreak: Bool,
        isEmergencyRecovery: Bool,
        observedAt: Date? = nil
    ) {
        self.isActive = isActive
        self.strictness = strictness
        self.endsAt = endsAt
        self.isOnBreak = isOnBreak
        self.isEmergencyRecovery = isEmergencyRecovery
        self.observedAt = observedAt
    }

    static func == (lhs: FlintFocusStatusSnapshot, rhs: FlintFocusStatusSnapshot) -> Bool {
        lhs.isActive == rhs.isActive
            && lhs.strictness == rhs.strictness
            && lhs.endsAt == rhs.endsAt
            && lhs.isOnBreak == rhs.isOnBreak
            && lhs.isEmergencyRecovery == rhs.isEmergencyRecovery
    }

    /// Plain-language spoken summary safe for locked screens and Shortcuts/Siri output.
    var spokenDialog: String {
        spokenDialog()
    }

    /// Calendar- and DST-aware spoken summary safe for locked screens and Shortcuts/Siri output.
    func spokenDialog(
        relativeTo referenceDate: Date? = nil,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        if isEmergencyRecovery {
            return "Emergency Pass recovery is active. Protection is paused temporarily."
        }
        guard isActive else {
            return "No focus session is running right now."
        }
        let level = strictness ?? .easy
        let strictnessName: String
        let article: String
        switch level {
        case .easy:
            strictnessName = "Easy"
            article = "An"
        case .harder:
            strictnessName = "Harder"
            article = "A"
        case .hardcore:
            strictnessName = "Hardcore"
            article = "A"
        }
        let reference = referenceDate ?? observedAt ?? Date()
        if isOnBreak {
            if let endsAt {
                let endText = FlintEndTimeFormatting.spoken(
                    endsAt,
                    relativeTo: reference,
                    calendar: calendar,
                    timeZone: timeZone,
                    locale: locale
                )
                return "\(article) \(strictnessName) focus session is on a break. The session runs until \(endText)."
            }
            return "An Easy focus session is on a break."
        }
        if let endsAt {
            let endText = FlintEndTimeFormatting.spoken(
                endsAt,
                relativeTo: reference,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
            return "\(article) \(strictnessName) focus session is running until \(endText)."
        }
        return "An Easy focus session is running until you stop it."
    }

    /// Reads current protection state without any writes, reconciles, or shield mutations.
    static func read(
        at now: FlintLedgerInstant = FlintLedgerInstant(clock: .system),
        store: FlintGroupStore? = FlintGroupStore(),
        ledger: FlintProtectionLedger? = FlintProtectionLedger.appGroup()
    ) throws -> FlintFocusStatusSnapshot {
        try read(
            at: now,
            pinStorageState: { store?.pinStorageState() ?? .unavailable },
            loadActiveSession: { store?.loadActiveSession() },
            hasActiveSessionRecord: { store?.hasActiveSessionRecord() ?? false },
            peekLedger: {
                guard let ledger else { return .failure(.unavailable("Ledger unavailable")) }
                return ledger.peek()
            }
        )
    }

    /// Injectable read-only seam for unit tests (enabling spy verification of zero mutations).
    static func read(
        at now: FlintLedgerInstant,
        pinStorageState: () -> FlintPINStorageState,
        loadActiveSession: () -> FlintActiveSession?,
        hasActiveSessionRecord: () -> Bool = { false },
        peekLedger: () -> Result<FlintLedgerState, FlintLedgerError>
    ) throws -> FlintFocusStatusSnapshot {
        guard isValidObservation(now) else {
            throw FlintFocusStatusError.unavailable
        }
        let pinState = pinStorageState()
        guard pinState != .unavailable else {
            throw FlintFocusStatusError.unavailable
        }
        guard case let .success(state) = peekLedger() else {
            throw FlintFocusStatusError.unavailable
        }

        let breakProjection = FlintProtectionStatusSnapshot.OrdinaryBreak.project(
            from: state.ordinaryGrants,
            at: now
        )
        guard !breakProjection.isInvalid else {
            throw FlintFocusStatusError.unavailable
        }

        if state.version >= 3 && state.sessionAuthority == nil {
            throw FlintFocusStatusError.unavailable
        }
        if let auth = state.sessionAuthority, !auth.provesIdle, auth.latest?.phase == .installing {
            throw FlintFocusStatusError.unavailable
        }

        let clock = FlintClock(
            now: { now.wall },
            monotonic: { now.monotonic },
            bootSessionID: { now.bootID },
            calendar: { .current }
        )

        let rawActive = loadActiveSession()
        let recordPresent = hasActiveSessionRecord() || rawActive != nil
        guard !FlintSessionAuthority.recordIsUnavailable(
            rawActive,
            recordPresent: recordPresent,
            authority: state.sessionAuthority,
            authorityVersion: state.sessionAuthorityVersion,
            clock: clock
        ) else {
            throw FlintFocusStatusError.unavailable
        }

        let projectedActive = FlintSessionAuthority.observedProjection(
            rawActive,
            authority: state.sessionAuthority,
            clock: clock
        )
        let active: FlintActiveSession?
        if let candidate = projectedActive,
           candidate.naturalEndObservedAt == nil,
           !candidate.isLogicallyExpired(clock: clock) {
            active = candidate
        } else {
            active = nil
        }

        let passStatus = state.pass.status(at: now, hasActiveCommitment: active != nil)
        let isEmergencyRecovery = passStatus.isRecovering
        if now.bootID != nil,
           state.pass.status(at: now, hasActiveCommitment: true).eligibility != .unavailable,
           FlintProtectionStatusSnapshot.Pass(state, at: now, hasActiveCommitment: true).eligibility == .unavailable {
            throw FlintFocusStatusError.unavailable
        }
        if recoveryNeedsApplication(state.emergencyRecovery, isRecovering: isEmergencyRecovery) {
            throw FlintFocusStatusError.unavailable
        }

        if isEmergencyRecovery {
            return FlintFocusStatusSnapshot(
                isActive: false,
                strictness: nil,
                endsAt: nil,
                isOnBreak: false,
                isEmergencyRecovery: true,
                observedAt: now.wall
            )
        }

        let isActive = active != nil
        let strictness = active.map { SessionBreakLevel($0.breakLevel) }
        let endsAt = active?.stableLogicalEnd(clock: clock)
        let isOnBreak = state.ordinaryGrants?.records.contains(where: { $0.remaining(at: now) > 0 }) == true

        return FlintFocusStatusSnapshot(
            isActive: isActive,
            strictness: strictness,
            endsAt: endsAt,
            isOnBreak: isOnBreak,
            isEmergencyRecovery: false,
            observedAt: now.wall
        )
    }

    private static func isValidObservation(_ now: FlintLedgerInstant) -> Bool {
        now.wall.timeIntervalSince1970.isFinite && now.monotonic.isFinite && now.monotonic >= 0
    }

    private static func recoveryNeedsApplication(
        _ recovery: FlintPassRecovery?,
        isRecovering: Bool
    ) -> Bool {
        guard let recovery else { return false }
        return recovery.releasePending
            || recovery.eventPending
            || !recovery.disabledRules.isEmpty
            || (!isRecovering && recovery.resumePending)
    }
}

/// iOS 16-compatible structured status entity returned by `GetFocusStatusIntent`.
/// Contains zero user-authored names, app tokens, or history counts.
struct FlintFocusStatusEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Focus Status")
    static var defaultQuery = FlintFocusStatusQuery()

    let id: String

    @Property(title: "Active")
    var isActive: Bool

    @Property(title: "Strictness")
    var strictness: SessionBreakLevel?

    @Property(title: "Ends At")
    var endsAt: Date?

    @Property(title: "On Break")
    var isOnBreak: Bool

    @Property(title: "Emergency Pass Recovery")
    var isEmergencyRecovery: Bool

    private let summaryTitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(summaryTitle)")
    }

    init(snapshot: FlintFocusStatusSnapshot) {
        self.id = "current"
        self.summaryTitle = snapshot.spokenDialog
        self.isActive = snapshot.isActive
        self.strictness = snapshot.strictness
        self.endsAt = snapshot.endsAt
        self.isOnBreak = snapshot.isOnBreak
        self.isEmergencyRecovery = snapshot.isEmergencyRecovery
    }
}

/// Lightweight query required by `AppEntity` on iOS 16+; entities are produced dynamically by
/// `GetFocusStatusIntent.perform()`.
struct FlintFocusStatusQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [FlintFocusStatusEntity] {
        []
    }

    func suggestedEntities() async throws -> [FlintFocusStatusEntity] {
        []
    }
}

/// Read-only Shortcuts / NFC automation action for checking whether a focus session, break, or
/// Emergency Pass recovery is currently active without mutating local state or leaking custom names.
/// Intentionally excluded from `FlintShortcuts.appShortcuts` so Spotlight Search stays clean.
struct GetFocusStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Check Focus Status"
    static var description = IntentDescription(
        "Checks whether a Flint focus session, break, or Emergency Pass recovery is running without changing any rules."
    )
    static var openAppWhenRun = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    func perform() async throws -> some IntentResult & ReturnsValue<FlintFocusStatusEntity> & ProvidesDialog {
        let snapshot = try FlintFocusStatusSnapshot.read()
        let entity = FlintFocusStatusEntity(snapshot: snapshot)
        return .result(value: entity, dialog: "\(snapshot.spokenDialog)")
    }
}
#endif
