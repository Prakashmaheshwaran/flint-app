import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct FlintFocusActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        typealias Mode = FlintGlanceActivityMode

        let cause: String
        let tier: String
        let startedAt: Date
        let endsAt: Date
        let staleAt: Date
        /// Explicitly ended displays never use a completion outcome.
        let needsCheck: Bool
        let phase: FlintGlanceInput.Session.Phase?
        let phaseEndsAt: Date?
        /// nil on legacy payloads -> inferred from `phase == .rest ? .plannedRest : .focus`.
        let mode: Mode?
        /// `breakEndsAt` or `recoveryUntil` when `mode` is `.ordinaryBreak` or `.emergencyRecovery`.
        let windowEndsAt: Date?

        init(cause: String, tier: String, startedAt: Date, endsAt: Date, staleAt: Date,
             needsCheck: Bool, phase: FlintGlanceInput.Session.Phase? = nil,
             phaseEndsAt: Date? = nil, mode: Mode? = nil, windowEndsAt: Date? = nil) {
            self.cause = cause
            self.tier = tier
            self.startedAt = startedAt
            self.endsAt = endsAt
            self.staleAt = staleAt
            self.needsCheck = needsCheck
            self.phase = phase
            self.phaseEndsAt = phaseEndsAt
            self.mode = mode
            self.windowEndsAt = windowEndsAt
        }

        private enum CodingKeys: String, CodingKey {
            case cause, tier, startedAt, endsAt, staleAt, needsCheck
            case phase, phaseEndsAt, mode, windowEndsAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            cause = try container.decode(String.self, forKey: .cause)
            tier = try container.decode(String.self, forKey: .tier)
            startedAt = try container.decode(Date.self, forKey: .startedAt)
            endsAt = try container.decode(Date.self, forKey: .endsAt)
            staleAt = try container.decode(Date.self, forKey: .staleAt)
            let decodedNeedsCheck = try container.decode(Bool.self, forKey: .needsCheck)
            phase = try container.decodeIfPresent(FlintGlanceInput.Session.Phase.self, forKey: .phase)
            phaseEndsAt = try container.decodeIfPresent(Date.self, forKey: .phaseEndsAt)
            windowEndsAt = try container.decodeIfPresent(Date.self, forKey: .windowEndsAt)
            if let rawMode = try container.decodeIfPresent(String.self, forKey: .mode) {
                if let parsed = Mode(rawValue: rawMode) {
                    mode = parsed
                    needsCheck = decodedNeedsCheck
                } else {
                    // Unknown future mode string: never throw; fall back to nil + needsCheck.
                    mode = nil
                    needsCheck = true
                }
            } else {
                mode = nil
                needsCheck = decodedNeedsCheck
            }
        }

        var effectiveMode: Mode {
            if let mode { return mode }
            return phase == .rest ? .plannedRest : .focus
        }

        var isPlannedRest: Bool { effectiveMode == .plannedRest }
        var isOrdinaryBreak: Bool { effectiveMode == .ordinaryBreak }
        var isEmergencyRecovery: Bool { effectiveMode == .emergencyRecovery }
        var isBreakOrRecovery: Bool { isOrdinaryBreak || isEmergencyRecovery }

        /// Generic non-identifying title for breaks and Emergency Pass recovery.
        var displayCause: String {
            switch effectiveMode {
            case .ordinaryBreak: return "5-min break"
            case .emergencyRecovery: return "Emergency Pass"
            case .plannedRest: return "Planned rest"
            case .focus: return cause
            }
        }

        /// Generic non-identifying badge for breaks and Emergency Pass recovery.
        var displayTier: String {
            switch effectiveMode {
            case .emergencyRecovery: return "Recovery"
            case .ordinaryBreak: return tier == "Harder" ? "Harder" : "Easy"
            case .plannedRest, .focus: return tier
            }
        }

        var symbolName: String {
            switch effectiveMode {
            case .ordinaryBreak: return "timer"
            case .emergencyRecovery: return "key.viewfinder"
            case .plannedRest: return "pause.circle.fill"
            case .focus: return "flame.fill"
            }
        }

        var countdownEnd: Date {
            switch effectiveMode {
            case .ordinaryBreak:
                let target = windowEndsAt ?? endsAt
                return min(target, min(endsAt, staleAt))
            case .emergencyRecovery:
                let target = windowEndsAt ?? endsAt
                return min(target, staleAt)
            case .plannedRest:
                if let phaseEndsAt {
                    return min(phaseEndsAt, min(endsAt, staleAt))
                }
                return min(endsAt, staleAt)
            case .focus:
                return min(endsAt, staleAt)
            }
        }

        var countdownLabel: String {
            FlintGlanceActivityPlan.countdownLabel(endsAt: endsAt, staleAt: staleAt,
                                                   phase: phase, phaseEndsAt: phaseEndsAt,
                                                   mode: effectiveMode, windowEndsAt: windowEndsAt)
        }

        /// True when snapshot freshness ends before the displayed target boundary.
        var showsCheckInIndicator: Bool {
            switch effectiveMode {
            case .ordinaryBreak, .emergencyRecovery:
                return staleAt < (windowEndsAt ?? endsAt)
            case .plannedRest:
                if let phaseEndsAt {
                    return staleAt < phaseEndsAt
                }
                return staleAt < endsAt
            case .focus:
                return staleAt < endsAt
            }
        }

        var displayEndLabel: String {
            switch effectiveMode {
            case .ordinaryBreak: return "Break ends"
            case .emergencyRecovery: return "Resumes around"
            case .plannedRest: return phaseEndsAt != nil ? "Focus resumes" : "Planned end"
            case .focus: return "Planned end"
            }
        }

        var displayEndDate: Date {
            switch effectiveMode {
            case .ordinaryBreak, .emergencyRecovery:
                return windowEndsAt ?? endsAt
            case .plannedRest:
                return phaseEndsAt ?? endsAt
            case .focus:
                return endsAt
            }
        }

        func compactLeadingSymbol(stale: Bool, privacyRedacted: Bool) -> String {
            if privacyRedacted { return "flame.fill" }
            if stale && mode == nil && phase == nil && needsCheck { return "questionmark" }
            if stale && isPlannedRest { return "flame.fill" }
            return symbolName
        }

        func minimalSymbol(stale: Bool, privacyRedacted: Bool) -> String {
            if privacyRedacted { return "flame.fill" }
            if stale { return "questionmark" }
            return symbolName
        }

        func compactTrailingAccessibilityLabel(stale: Bool, privacyRedacted: Bool) -> String {
            if privacyRedacted { return "Flint" }
            if stale { return "Open Flint to check" }
            if showsCheckInIndicator { return "Check in" }
            switch effectiveMode {
            case .ordinaryBreak: return "5-minute break"
            case .emergencyRecovery: return "Emergency Pass recovery"
            case .plannedRest, .focus: return countdownLabel
            }
        }

        func minimalAccessibilityLabel(stale: Bool, privacyRedacted: Bool) -> String {
            if privacyRedacted { return "Flint" }
            if stale { return "Open Flint to check" }
            switch effectiveMode {
            case .ordinaryBreak: return "Flint 5-minute break"
            case .emergencyRecovery: return "Flint Emergency Pass recovery"
            case .plannedRest: return "Flint Pomodoro planned rest"
            case .focus: return "Flint"
            }
        }

        func expandedCenterAccessibilityLabel(stale: Bool, privacyRedacted: Bool) -> String {
            if privacyRedacted { return "Flint" }
            if stale { return "Open Flint to check" }
            let endTime = displayEndDate.formatted(date: .omitted, time: .shortened)
            let staleTime = staleAt.formatted(date: .omitted, time: .shortened)
            if showsCheckInIndicator {
                return "Check in before \(staleTime)"
            }
            switch effectiveMode {
            case .ordinaryBreak:
                return "Break time left, ends at \(endTime)"
            case .emergencyRecovery:
                return "Recovery left, resumes around \(endTime)"
            case .plannedRest:
                return "Planned rest left, focus resumes at \(endTime)"
            case .focus:
                return "Planned time left, ends at \(endTime)"
            }
        }
    }
    let sessionID: String
}
