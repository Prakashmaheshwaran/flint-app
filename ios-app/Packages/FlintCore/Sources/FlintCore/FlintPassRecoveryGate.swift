import Foundation

/// No lock, initialization, import or write: safe inside existing policy transitions and in
/// extension callbacks. An unavailable ledger is never interpreted as an available pass or
/// permission to weaken. Applying new protection is deferred; bounded last-good state stays.
public enum FlintPassRecoveryGate: Equatable, Sendable {
    case enforcing
    case suspended(until: Date)
    case unavailable

    public static func read(ledger: FlintProtectionLedger? = FlintProtectionLedger.appGroup(),
                            at instant: FlintLedgerInstant = .init(clock: .system)) -> Self {
        guard let ledger, case let .success(state) = ledger.peek() else { return .unavailable }
        return evaluate(state, at: instant)
    }

    public static func evaluate(_ state: FlintLedgerState, at instant: FlintLedgerInstant) -> Self {
        guard instant.wall.timeIntervalSinceReferenceDate.isFinite, instant.monotonic.isFinite, instant.monotonic >= 0,
              instant.bootID == nil || instant.hasValidBootID,
              state.hasValidPassRecovery else { return .unavailable }
        let status = state.pass.status(at: instant, hasActiveCommitment: true)
        guard status.eligibility != .unavailable else { return .unavailable }
        if status.isRecovering {
            guard let recovery = state.emergencyRecovery,
                  recovery.operationID == state.pass.lastOperationID else { return .unavailable }
            return .suspended(until: instant.wall.addingTimeInterval(status.recoveryRemaining))
        }
        return .enforcing
    }

    public var permitsApplication: Bool { self == .enforcing }
    public var isRecovering: Bool {
        if case .suspended = self { return true }
        return false
    }

    public var statusLabel: String {
        switch self {
        case .enforcing: return "Protection can apply"
        case let .suspended(until): return "Suspended for recovery until \(FlintEmergencyPassStatus.dateText(until))"
        case .unavailable: return "Protection state unavailable"
        }
    }
}

extension FlintLedgerState.Pass {
    var hasValidRecoveryDurations: Bool {
        cooldownRemaining.isFinite && (0...FlintProtectionConstants.passPeriod).contains(cooldownRemaining)
            && recoveryRemaining.isFinite && (0...FlintProtectionConstants.passRecovery).contains(recoveryRemaining)
            && cooldownRemaining >= recoveryRemaining
            && (checkpoint.map { $0.monotonic.isFinite && $0.monotonic >= 0 } ?? (usage != .used))
    }
}

extension FlintLedgerState {
    /// Raw proof only. Projecting a missing boot first can erase a live interval.
    func hasSettledPass(at now: FlintLedgerInstant) -> Bool {
        guard now.wall.timeIntervalSinceReferenceDate.isFinite, now.monotonic.isFinite, now.monotonic >= 0,
              hasValidPassRecovery, pass.policyUsage != .unknown, pass.recoveryRemaining == 0,
              emergencyRecovery?.needsApplication(isRecovering: false) != true else { return false }
        if pass.usage == .neverUsed {
            return pass.cooldownRemaining == 0 && !operations.contains { $0.kind == "pass" }
        }
        guard pass.usage == .used, let checkpoint = pass.checkpoint,
              checkpoint.wall.timeIntervalSinceReferenceDate.isFinite else { return false }
        return emergencyRecovery != nil || !operations.contains { $0.kind == "pass" }
    }

    func permitsBootlessPolicy(at now: FlintLedgerInstant) -> Bool {
        hasSettledPass(at: now)
            && (sessionAuthority?.latest?.phase != .installing || sessionAuthority?.provesIdle == true)
    }

    var hasValidPassRecovery: Bool {
        guard pass.hasValidRecoveryDurations,
              passLimitThresholds?.values.allSatisfy(\.isValid) ?? true else { return false }
        if let recovery = emergencyRecovery {
            return recovery.isValid && pass.usage == .used && pass.lastOperationID == recovery.operationID
                && passLimitThresholds != nil && passSuppressedFocusOwners != nil
        }
        // Legacy imported usage has no operation ID. A missing modern outbox is corruption,
        // including after reboot/checkpoint would otherwise turn its recovery into zero.
        return pass.lastOperationID == nil && pass.recoveryRemaining == 0
    }
}
