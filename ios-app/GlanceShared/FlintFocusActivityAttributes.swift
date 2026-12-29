import ActivityKit
import Foundation
import FlintCore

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

        /// Calendar- and DST-aware visual end time relative to `startedAt`.
        /// Never emits relative `"Tomorrow"` because suspended Live Activities outlive midnight.
        func formattedDisplayEnd(
            calendar: Calendar = .current,
            timeZone: TimeZone? = nil,
            locale: Locale = .current
        ) -> String {
            FlintEndTimeFormatting.display(
                displayEndDate,
                relativeTo: startedAt,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
        }

        /// Calendar- and DST-aware visual Pomodoro phase end time relative to `startedAt`.
        func formattedPhaseEnd(
            calendar: Calendar = .current,
            timeZone: TimeZone? = nil,
            locale: Locale = .current
        ) -> String? {
            phaseEndsAt.map {
                FlintEndTimeFormatting.display(
                    $0,
                    relativeTo: startedAt,
                    calendar: calendar,
                    timeZone: timeZone,
                    locale: locale
                )
            }
        }

        /// Calendar- and DST-aware visual session end time relative to `startedAt`.
        func formattedSessionEnd(
            calendar: Calendar = .current,
            timeZone: TimeZone? = nil,
            locale: Locale = .current
        ) -> String {
            FlintEndTimeFormatting.display(
                endsAt,
                relativeTo: startedAt,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
        }

        func expandedCenterAccessibilityLabel(
            stale: Bool,
            privacyRedacted: Bool,
            calendar: Calendar = .current,
            timeZone: TimeZone? = nil,
            locale: Locale = .current
        ) -> String {
            if privacyRedacted { return "Flint" }
            if stale { return "Open Flint to check" }
            let endTime = FlintEndTimeFormatting.spoken(
                displayEndDate,
                relativeTo: startedAt,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
            let atEndTime = FlintEndTimeFormatting.atSpoken(
                displayEndDate,
                relativeTo: startedAt,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
            let staleTime = FlintEndTimeFormatting.spoken(
                staleAt,
                relativeTo: startedAt,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
            if showsCheckInIndicator {
                return "Check in before \(staleTime)"
            }
            switch effectiveMode {
            case .ordinaryBreak:
                return "Break time left, ends \(atEndTime)"
            case .emergencyRecovery:
                return "Recovery left, resumes around \(endTime)"
            case .plannedRest:
                return "Planned rest left, focus resumes \(atEndTime)"
            case .focus:
                return "Planned time left, ends \(atEndTime)"
            }
        }

        func expandedBottomAccessibilityLabel(
            stale: Bool,
            privacyRedacted: Bool,
            calendar: Calendar = .current,
            timeZone: TimeZone? = nil,
            locale: Locale = .current
        ) -> String {
            if privacyRedacted || stale { return "Open Flint" }
            let atDisplayEnd = FlintEndTimeFormatting.atSpoken(
                displayEndDate,
                relativeTo: startedAt,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
            let spokenDisplayEnd = FlintEndTimeFormatting.spoken(
                displayEndDate,
                relativeTo: startedAt,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
            switch effectiveMode {
            case .ordinaryBreak:
                return "Break ends \(atDisplayEnd). Open Flint."
            case .emergencyRecovery:
                return "Resumes around \(spokenDisplayEnd). Open Flint."
            case .plannedRest:
                if let phaseEndsAt {
                    let atPhaseEnd = FlintEndTimeFormatting.atSpoken(
                        phaseEndsAt,
                        relativeTo: startedAt,
                        calendar: calendar,
                        timeZone: timeZone,
                        locale: locale
                    )
                    return "Planned rest, focus resumes \(atPhaseEnd). Open Flint."
                }
                return "Pomodoro planned rest. Open Flint."
            case .focus:
                let atSessionEnd = FlintEndTimeFormatting.atSpoken(
                    endsAt,
                    relativeTo: startedAt,
                    calendar: calendar,
                    timeZone: timeZone,
                    locale: locale
                )
                return "Planned end \(atSessionEnd). Open Flint."
            }
        }
    }
    let sessionID: String
}
