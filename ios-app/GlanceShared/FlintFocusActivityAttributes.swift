import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct FlintFocusActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let cause: String
        let tier: String
        let startedAt: Date
        let endsAt: Date
        let staleAt: Date
        /// Explicitly ended displays never use a completion outcome.
        let needsCheck: Bool
        let phase: FlintGlanceInput.Session.Phase?
        let phaseEndsAt: Date?

        init(cause: String, tier: String, startedAt: Date, endsAt: Date, staleAt: Date,
             needsCheck: Bool, phase: FlintGlanceInput.Session.Phase? = nil,
             phaseEndsAt: Date? = nil) {
            self.cause = cause
            self.tier = tier
            self.startedAt = startedAt
            self.endsAt = endsAt
            self.staleAt = staleAt
            self.needsCheck = needsCheck
            self.phase = phase
            self.phaseEndsAt = phaseEndsAt
        }

        var isPlannedRest: Bool { phase == .rest }

        var symbolName: String { isPlannedRest ? "pause.circle.fill" : "flame.fill" }

        var countdownEnd: Date {
            if isPlannedRest, let phaseEndsAt {
                return min(phaseEndsAt, min(endsAt, staleAt))
            }
            return min(endsAt, staleAt)
        }

        var countdownLabel: String {
            FlintGlanceActivityPlan.countdownLabel(endsAt: endsAt, staleAt: staleAt,
                                                   phase: phase, phaseEndsAt: phaseEndsAt)
        }

        /// True when snapshot freshness ends before the displayed target boundary.
        var showsCheckInIndicator: Bool {
            if isPlannedRest, let phaseEndsAt {
                return staleAt < phaseEndsAt
            }
            return staleAt < endsAt
        }

        var displayEndLabel: String {
            isPlannedRest && phaseEndsAt != nil ? "Focus resumes" : "Planned end"
        }

        var displayEndDate: Date {
            if isPlannedRest, let phaseEndsAt {
                return phaseEndsAt
            }
            return endsAt
        }
    }
    let sessionID: String
}
