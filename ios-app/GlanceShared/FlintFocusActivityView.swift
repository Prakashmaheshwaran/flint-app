import SwiftUI
import FlintCore

/// The same content is used by ActivityKit and the explicitly labeled DEBUG gallery.
@available(iOS 16.1, *)
struct FlintFocusActivityView: View {
    let state: FlintFocusActivityAttributes.ContentState
    let needsCheck: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var resting: Bool { state.isPlannedRest && !needsCheck }
    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    headerLeading
                    Spacer(minLength: 8)
                    headerTrailing
                }
                VStack(alignment: .leading, spacing: 4) {
                    headerLeading
                    headerTrailing
                }
            }
            .font(.headline)

            if needsCheck {
                Text("Open Flint to check")
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        countdownBlock
                        Spacer(minLength: 8)
                        targetEndBlock(alignment: .trailing)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        countdownBlock
                        targetEndBlock(alignment: .leading)
                    }
                }
                // On 16.1 the timer stays bounded even without staleDate support.
                Text("At zero, open Flint to check")
                    .font(.caption)
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Open Flint")
                .font(.caption.weight(.semibold))
                .foregroundStyle(FlintBrand.bone)
        }
        .padding(16)
        .foregroundStyle(FlintBrand.bone)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilitySummary(state: state, needsCheck: needsCheck,
                                                      privacyRedacted: isPrivacyRedacted))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens Flint")
    }

    @ViewBuilder
    private var headerLeading: some View {
        if resting {
            Label {
                Text("Pomodoro · planned rest")
            } icon: {
                Image(systemName: state.symbolName)
                    .foregroundStyle(FlintBrand.emberText)
                    .accessibilityHidden(true)
            }
        } else if state.isBreakOrRecovery {
            Label {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        Text("Flint ·")
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                        Text(state.displayCause)
                            .fixedSize(horizontal: true, vertical: false)
                            .privacySensitive()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Flint ·")
                        Text(state.displayCause)
                            .fixedSize(horizontal: false, vertical: true)
                            .privacySensitive()
                    }
                }
            } icon: {
                Image(systemName: Self.headerSymbol(state: state, privacyRedacted: isPrivacyRedacted))
                    .foregroundStyle(FlintBrand.emberText)
                    .accessibilityHidden(true)
            }
        } else {
            Label {
                HStack(spacing: 4) {
                    Text("Flint ·").layoutPriority(1)
                    Text(state.cause)
                        .lineLimit(1)
                        .privacySensitive()
                }
            } icon: {
                Image(systemName: "flame.fill")
                    .foregroundStyle(FlintBrand.emberText)
                    .accessibilityHidden(true)
            }
        }
    }

    private var headerTrailing: some View {
        Text(state.displayTier)
            .foregroundStyle(state.isBreakOrRecovery ? FlintBrand.emberText : FlintBrand.bone)
            .privacySensitive()
    }

    private var countdownBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.countdownLabel)
                .font(.caption)
                .foregroundStyle(FlintBrand.mist)
                .privacySensitive(state.isBreakOrRecovery)
            Text(timerInterval: state.startedAt...max(state.startedAt, state.countdownEnd), countsDown: true)
                .monospacedDigit()
                .font(.title2)
                .foregroundStyle(FlintBrand.bone)
                .privacySensitive(state.isBreakOrRecovery)
        }
    }

    private func targetEndBlock(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(state.displayEndLabel)
                .font(.caption)
                .foregroundStyle(FlintBrand.mist)
                .privacySensitive(state.isBreakOrRecovery)
            Text(state.displayEndDate, style: .time)
                .foregroundStyle(FlintBrand.bone)
                .privacySensitive(state.isBreakOrRecovery)
        }
    }

    static func headerSymbol(state: FlintFocusActivityAttributes.ContentState,
                             privacyRedacted: Bool) -> String {
        if state.isBreakOrRecovery {
            return privacyRedacted ? "flame.fill" : state.symbolName
        }
        return state.isPlannedRest ? state.symbolName : "flame.fill"
    }

    /// Static VoiceOver summary evaluated at focus time (zero per-second tick spam).
    static func accessibilitySummary(state: FlintFocusActivityAttributes.ContentState,
                                     needsCheck: Bool,
                                     privacyRedacted: Bool) -> String {
        if privacyRedacted {
            return "Flint. Open Flint to check."
        }
        let endTime = state.displayEndDate.formatted(date: .omitted, time: .shortened)
        let staleTime = state.staleAt.formatted(date: .omitted, time: .shortened)
        switch state.effectiveMode {
        case .ordinaryBreak:
            if needsCheck {
                return "Flint 5-minute break. Status needs checking. Open Flint to check."
            }
            if state.showsCheckInIndicator {
                return "Flint 5-minute break, \(state.displayTier). Check in before \(staleTime). Break ends at \(endTime)."
            }
            return "Flint 5-minute break, \(state.displayTier). Break ends at \(endTime). At zero, open Flint to check."
        case .emergencyRecovery:
            if needsCheck {
                return "Flint Emergency Pass recovery. Status needs checking. Open Flint to check."
            }
            if state.showsCheckInIndicator {
                return "Flint Emergency Pass recovery. Check in before \(staleTime). Protection scheduled to resume around \(endTime)."
            }
            return "Flint Emergency Pass recovery. Protection scheduled to resume around \(endTime). At zero, open Flint to check."
        case .plannedRest:
            if needsCheck {
                return "Flint Pomodoro planned rest. Status needs checking. Open Flint to check."
            }
            if state.showsCheckInIndicator {
                return "Flint Pomodoro planned rest, \(state.displayTier). Check in before \(staleTime). Focus resumes at \(endTime)."
            }
            return "Flint Pomodoro planned rest, \(state.displayTier). Focus resumes at \(endTime). At zero, open Flint to check."
        case .focus:
            if needsCheck {
                return "Flint. Status needs checking. Open Flint to check."
            }
            if state.showsCheckInIndicator {
                return "Flint \(state.cause), \(state.displayTier). Check in before \(staleTime). Planned end at \(endTime)."
            }
            return "Flint \(state.cause), \(state.displayTier). Planned end at \(endTime). At zero, open Flint to check."
        }
    }
}
