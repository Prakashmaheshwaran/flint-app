import Foundation

/// Field projection of B's public v1 contract. This is not a stored schema or writer.
/// Its primitive seam lets fixtures test mapping before the FlintCore reader is available.
enum FlintGlanceStatusAdapter {
    static func project(version: Int, observedAt: Date, validUntil: Date?, state: String,
                        session: FlintGlanceInput.Session?, enforcingEnds: [Date?],
                        next: FlintGlanceInput.Occurrence?, recoveryUntil: Date?,
                        degradedReasons: [String], history: FlintGlanceInput.History,
                        headline: FlintGlanceInput.Cause? = nil,
                        recoveryID: String? = nil,
                        recoveryStartedAt: Date? = nil,
                        ordinaryBreak: FlintGlanceInput.OrdinaryBreak? = nil,
                        at date: Date) -> FlintGlanceInput {
        func unavailable() -> FlintGlanceInput {
            .init(protection: .unavailable, checkedAt: nil, validUntil: nil, session: nil,
                  protectionEndsAt: nil, next: nil, history: history)
        }
        guard version == 1, observedAt.timeIntervalSince1970.isFinite, observedAt <= date,
              let validUntil, validUntil.timeIntervalSince1970.isFinite,
              validUntil > date, validUntil > observedAt,
              !degradedReasons.contains("time_uncertain") else { return unavailable() }
        // B publishes on enforcement commits, not on a heartbeat. A quiet but valid
        // observation remains authoritative until its earliest known boundary.
        let recoveryApplying = degradedReasons.contains("recovery_applying")
        let protection: FlintGlanceInput.Protection
        switch state {
        case "protected":
            // An inconsistent whole-device success is not a new protection claim.
            guard !enforcingEnds.isEmpty else { return unavailable() }
            protection = !degradedReasons.isEmpty || session.map { !$0.isArmed } == true ? .degraded : .enforcing
        case "not_protected": protection = recoveryApplying ? .degraded : .idle
        case "degraded": protection = .degraded
        case "suspended":
            if recoveryApplying {
                protection = .degraded
            } else {
                protection = recoveryUntil.map { $0 > date } == true ? .pass : .suspended
            }
        case "unavailable": return unavailable()
        default: return unavailable()
        }
        // Until must include the final known contributor; an open-ended contributor
        // prevents inventing a finite whole-protection deadline.
        let end: Date?
        if protection == .pass { end = recoveryUntil }
        else if !enforcingEnds.isEmpty && enforcingEnds.allSatisfy({ $0 != nil }) {
            end = enforcingEnds.compactMap { $0 }.max()
        } else { end = nil }

        let projectedPassRecovery: FlintGlanceInput.PassRecovery?
        if protection == .pass, !recoveryApplying, let recoveryUntil,
           recoveryUntil.timeIntervalSince1970.isFinite, recoveryUntil > date {
            let fallbackStart = min(observedAt, recoveryUntil.addingTimeInterval(-3600))
            let resolvedStart: Date
            if let recoveryStartedAt,
               Self.isInSafeTimestampRange(recoveryStartedAt.timeIntervalSince1970) {
                resolvedStart = min(observedAt, recoveryStartedAt)
            } else {
                resolvedStart = fallbackStart
            }
            let resolvedID = recoveryID.flatMap { $0.isEmpty ? nil : $0 }
                ?? Self.fallbackRecoveryID(for: resolvedStart)
            projectedPassRecovery = resolvedStart < recoveryUntil
                ? .init(id: resolvedID, startedAt: resolvedStart, endsAt: recoveryUntil)
                : nil
        } else {
            projectedPassRecovery = nil
        }

        let projectedOrdinaryBreak: FlintGlanceInput.OrdinaryBreak?
        if [.armed, .enforcing, .idle].contains(protection),
           degradedReasons.isEmpty,
           let candidate = ordinaryBreak,
           !candidate.id.isEmpty,
           ["Easy", "Harder"].contains(candidate.tier),
           candidate.startedAt.timeIntervalSince1970.isFinite,
           candidate.endsAt.timeIntervalSince1970.isFinite,
           candidate.startedAt <= date, candidate.endsAt > date,
           candidate.endsAt > candidate.startedAt {
            projectedOrdinaryBreak = candidate
        } else {
            projectedOrdinaryBreak = nil
        }

        return .init(protection: protection, checkedAt: observedAt, validUntil: validUntil,
                     session: session, protectionEndsAt: end, next: next, history: history,
                     headline: headline, ordinaryBreak: projectedOrdinaryBreak,
                     passRecovery: projectedPassRecovery)
    }

    private static let safeTimestampBound: TimeInterval = 1e12

    private static func isInSafeTimestampRange(_ seconds: TimeInterval) -> Bool {
        seconds.isFinite && seconds >= -safeTimestampBound && seconds <= safeTimestampBound
    }

    /// Bounds-checked fallback identifier for legacy snapshots lacking `recoveryID`.
    /// Quantized to 60s buckets so sub-second wall/monotonic drift cannot break dismissal tracking.
    private static func fallbackRecoveryID(for start: Date) -> String {
        let raw = start.timeIntervalSince1970
        guard raw.isFinite else { return "0" }
        let clamped = min(max(raw, -safeTimestampBound), safeTimestampBound)
        let bucket = Int64((clamped / 60).rounded(.toNearestOrEven)) * 60
        return "\(bucket)"
    }
}
