import Foundation

/// Privacy-safe, advisory projection. It contains no selections, tokens or target keys and
/// must never authorize an enforcement mutation. Dates on the wire are seconds since 1970.
public struct FlintProtectionStatusSnapshot: Codable, Equatable, Sendable {
    /// Additive string codes, not a wire enum. Readers degrade unknown future reasons.
    static let knownDegradedReasons: Set<String> = ["record_unreadable", "state_unavailable", "not_authorized",
        "time_uncertain", "registration_failed", "registration_unobserved", "recovery_applying"]
    public enum State: String, Codable, Sendable {
        case protected, notProtected = "not_protected", degraded, suspended, unavailable
    }

    public enum Kind: String, Codable, Sendable {
        case session, pomodoro, recurringSchedule, oneShotSchedule, sleep, timeLimit, openLimit
    }

    public struct Session: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case session, pomodoro }
        public enum Origin: String, Codable, Sendable {
            case appUI = "app_ui", shortcut, focusFilter = "focus_filter", automation
        }
        /// A Pomodoro chain's current phase (F01). Readers past `phaseEndsAt` without a newer
        /// publication must show the phase as unavailable, never a stale claim.
        public enum Phase: String, Codable, Equatable, Sendable { case focus, rest }

        public let id: String
        public let kind: Kind
        public let name: String
        public let tier: BreakLevel
        public let startedAt: Date
        public let logicalEnd: Date?
        public let origin: Origin
        public let armed: Bool
        public let phase: Phase?
        public let round: Int?
        public let rounds: Int?
        public let phaseEndsAt: Date?

        public init(id: String, kind: Kind, name: String, tier: BreakLevel, startedAt: Date,
                    logicalEnd: Date?, origin: Origin, armed: Bool, phase: Phase? = nil,
                    round: Int? = nil, rounds: Int? = nil, phaseEndsAt: Date? = nil) {
            self.id = id
            self.kind = kind
            self.name = name
            self.tier = tier
            self.startedAt = startedAt
            self.logicalEnd = logicalEnd
            self.origin = origin
            self.armed = armed
            self.phase = phase
            self.round = round
            self.rounds = rounds
            self.phaseEndsAt = phaseEndsAt
        }
    }

    public struct Cause: Codable, Equatable, Sendable {
        /// Both the original preset and repeating usage rules are represented as
        /// time limits on the wire. Their metering windows are not daily budgets.
        public var isCooldown: Bool {
            kind == .timeLimit && (FlintUsageCooldownRule.isCooldownCommitment(id) || id == InstagramCycle.ruleID)
        }

        public let id: String
        public let kind: Kind
        public let displayName: String
        public let tier: BreakLevel
        public let end: Date?
        public let enforcing: Bool

        public init(id: String, kind: Kind, displayName: String, tier: BreakLevel,
                    end: Date?, enforcing: Bool) {
            self.id = id
            self.kind = kind
            self.displayName = displayName
            self.tier = tier
            self.end = end
            self.enforcing = enforcing
        }
    }

    public struct Occurrence: Codable, Equatable, Sendable {
        public let causeID: String
        public let kind: Kind
        public let displayName: String
        public let start: Date
        public let end: Date

        public init(causeID: String, kind: Kind, displayName: String, start: Date, end: Date) {
            self.causeID = causeID
            self.kind = kind
            self.displayName = displayName
            self.start = start
            self.end = end
        }
    }

    public struct Pass: Codable, Equatable, Sendable {
        public enum Eligibility: String, Codable, Sendable {
            case available, coolingDown = "cooling_down"
            case nothingToRecover = "nothing_to_recover", unavailable
        }

        public let eligibility: Eligibility
        public let nextAvailableAt: Date?
        public let recoveryUntil: Date?
        /// Opaque, non-target redemption identifier (e.g. `FlintPassRecovery.operationID`).
        public let recoveryID: String?
        public let recoveryStartedAt: Date?

        public init(eligibility: Eligibility, nextAvailableAt: Date? = nil, recoveryUntil: Date? = nil,
                    recoveryID: String? = nil, recoveryStartedAt: Date? = nil) {
            self.eligibility = eligibility
            self.nextAvailableAt = nextAvailableAt
            self.recoveryUntil = recoveryUntil
            self.recoveryID = recoveryID
            self.recoveryStartedAt = recoveryStartedAt
        }
    }

    public struct OrdinaryBreak: Codable, Equatable, Sendable {
        /// Opaque grant UUID; never contains target or rule-title information.
        public let id: String
        /// Easy or Harder only; Hardcore never grants ordinary breaks.
        public let tier: BreakLevel
        public let startedAt: Date
        public let endsAt: Date

        public init(id: String, tier: BreakLevel, startedAt: Date, endsAt: Date) {
            self.id = id
            self.tier = tier
            self.startedAt = startedAt
            self.endsAt = endsAt
        }
    }

    public let version: Int
    public let observedAt: Date
    public let validUntil: Date?
    public let state: State
    public let session: Session?
    public let headline: Cause?
    public let causes: [Cause]
    public let nextOccurrence: Occurrence?
    public let pass: Pass
    public let degradedReasons: [String]
    /// Optional traceability only: host, monitor or shield_action; never target information.
    public let writer: String?
    /// Active 5-minute ordinary break (Easy/Harder only), optional for v1 compatibility.
    public let ordinaryBreak: OrdinaryBreak?

    public init(version: Int = 1, observedAt: Date, validUntil: Date?, state: State,
                session: Session?, headline: Cause?, causes: [Cause], nextOccurrence: Occurrence?,
                pass: Pass, degradedReasons: [String], writer: String? = nil,
                ordinaryBreak: OrdinaryBreak? = nil) {
        self.version = version
        self.observedAt = observedAt
        self.validUntil = validUntil
        self.state = state
        self.session = session
        self.headline = headline
        self.causes = causes
        self.nextOccurrence = nextOccurrence
        self.pass = pass
        self.degradedReasons = degradedReasons
        self.writer = writer
        self.ordinaryBreak = ordinaryBreak
    }
}

extension FlintProtectionStatusSnapshot.Pass {
    /// Projects a read-only ledger observation without migrating or checkpointing its state.
    public init(_ state: FlintLedgerState, at instant: FlintLedgerInstant,
                hasActiveCommitment: Bool) {
        guard state.hasValidPassRecovery else { self.init(eligibility: .unavailable); return }
        let recoveryID = state.emergencyRecovery?.operationID ?? state.pass.lastOperationID
        let recoveryStartedAt = state.emergencyRecovery.map { $0.acceptedAt.wall }
        self.init(state.pass, at: instant, hasActiveCommitment: hasActiveCommitment,
                  recoveryID: recoveryID, recoveryStartedAt: recoveryStartedAt)
    }

    /// Uses the ledger's elapsed-time status; never projects its raw stored remainders.
    public init(_ pass: FlintLedgerState.Pass, at instant: FlintLedgerInstant,
                hasActiveCommitment: Bool) {
        self.init(pass, at: instant, hasActiveCommitment: hasActiveCommitment,
                  recoveryID: pass.lastOperationID, recoveryStartedAt: nil)
    }

    private init(_ pass: FlintLedgerState.Pass, at instant: FlintLedgerInstant,
                 hasActiveCommitment: Bool, recoveryID: String?, recoveryStartedAt: Date?) {
        guard instant.wall.timeIntervalSinceReferenceDate.isFinite, instant.monotonic.isFinite, instant.monotonic >= 0 else {
            self.init(eligibility: .unavailable); return
        }
        let status = pass.status(at: instant, hasActiveCommitment: hasActiveCommitment)
        guard instant.bootID != nil || (status.eligibility != .available && status.eligibility != .nothingToRecover) else {
            self.init(eligibility: .unavailable); return
        }
        let eligibility: Eligibility
        let next: Date?
        switch status.eligibility {
        case .available: eligibility = .available; next = nil
        case .nothingToRecover: eligibility = .nothingToRecover; next = nil
        case .unavailable: eligibility = .unavailable; next = nil
        case .coolingDown(let remaining):
            eligibility = .coolingDown
            next = instant.wall.addingTimeInterval(remaining)
        }
        let recovering = status.isRecovering
        let projectedID = recovering ? recoveryID.flatMap { $0.isEmpty ? nil : $0 } : nil
        let projectedStart = recovering ? recoveryStartedAt.flatMap {
            $0.timeIntervalSinceReferenceDate.isFinite ? min(instant.wall, $0) : nil
        } : nil
        self.init(eligibility: eligibility, nextAvailableAt: next,
                  recoveryUntil: recovering ? instant.wall.addingTimeInterval(status.recoveryRemaining) : nil,
                  recoveryID: projectedID, recoveryStartedAt: projectedStart)
    }
}

extension FlintProtectionStatusSnapshot.OrdinaryBreak {
    public struct Projection: Equatable, Sendable {
        public let ordinaryBreak: FlintProtectionStatusSnapshot.OrdinaryBreak?
        public let isRestoring: Bool
        public let isInvalid: Bool

        public init(ordinaryBreak: FlintProtectionStatusSnapshot.OrdinaryBreak? = nil,
                    isRestoring: Bool = false, isInvalid: Bool = false) {
            self.ordinaryBreak = ordinaryBreak
            self.isRestoring = isRestoring
            self.isInvalid = isInvalid
        }
    }

    /// Pure read-only projection from durable ordinary grant state at `instant`.
    /// Publishes only active, non-restoring, Easy/Harder grants with positive remaining time.
    public static func project(from grants: FlintOrdinaryGrantState?,
                               at instant: FlintLedgerInstant) -> Projection {
        guard let grants else { return .init() }
        guard grants.isValid else { return .init(isInvalid: true) }
        guard instant.wall.timeIntervalSinceReferenceDate.isFinite,
              instant.monotonic.isFinite, instant.monotonic >= 0 else {
            return .init()
        }
        let restoring = grants.records.contains(where: { $0.endReason != nil && $0.applicationPending })
        let applying = grants.records.contains(where: { $0.endReason == nil && $0.applicationPending })
        let rebootRecord = grants.records.last(where: {
            $0.endReason == .reboot || ($0.endReason == nil &&
                (!FlintLedgerInstant.isSameBootWithinTolerance($0.grant.acceptedAt.bootID, instant.bootID)
                 || instant.monotonic < $0.grant.acceptedAt.monotonic))
        })
        let isRestoring = restoring || applying || (rebootRecord?.applicationPending == true)
        guard !isRestoring,
              let record = grants.records.first(where: {
                  $0.endReason == nil && !$0.applicationPending && $0.remaining(at: instant) > 0
              }) else {
            return .init(isRestoring: isRestoring)
        }
        let remaining = record.remaining(at: instant)
        guard remaining > 0, remaining.isFinite,
              !record.grant.id.isEmpty,
              !record.grant.causes.isEmpty,
              record.grant.causes.allSatisfy({ $0.tier != .hardcore }),
              !record.authorities.contains(where: { $0.focusSessionID != nil && $0.allowList }) else {
            return .init()
        }
        let tier: BreakLevel = record.grant.causes.contains(where: { $0.tier == .harder }) ? .harder : .easy
        let boundedRemaining = min(remaining, FlintProtectionConstants.breakDuration)
        let startedAt = min(record.grant.acceptedAt.wall, instant.wall)
        let endsAt = instant.wall.addingTimeInterval(boundedRemaining)
        guard startedAt.timeIntervalSinceReferenceDate.isFinite,
              endsAt.timeIntervalSinceReferenceDate.isFinite,
              endsAt > startedAt, endsAt > instant.wall else {
            return .init()
        }
        return .init(
            ordinaryBreak: .init(id: record.grant.id, tier: tier, startedAt: startedAt, endsAt: endsAt),
            isRestoring: false,
            isInvalid: false
        )
    }
}
