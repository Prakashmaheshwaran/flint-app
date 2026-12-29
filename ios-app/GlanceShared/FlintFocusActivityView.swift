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
            if isPrivacyRedacted {
                Label {
                    Text("Flint")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: Self.headerSymbol(state: state, privacyRedacted: true))
                        .foregroundStyle(FlintBrand.emberText)
                        .accessibilityHidden(true)
                }
                .font(.headline)

                Text("Open Flint to check")
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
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
                    .fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
            } icon: {
                Image(systemName: Self.headerSymbol(state: state, privacyRedacted: isPrivacyRedacted))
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
            .foregroundStyle(Self.headerTrailingTint(state: state, privacyRedacted: isPrivacyRedacted))
            .privacySensitive()
    }

    private var countdownBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.countdownLabel)
                .font(.caption)
                .foregroundStyle(FlintBrand.mist)
                .privacySensitive()
            Text(timerInterval: state.startedAt...max(state.startedAt, state.countdownEnd), countsDown: true)
                .monospacedDigit()
                .font(.title2)
                .foregroundStyle(FlintBrand.bone)
                .privacySensitive()
        }
    }

    private func targetEndBlock(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(state.displayEndLabel)
                .font(.caption)
                .foregroundStyle(FlintBrand.mist)
                .privacySensitive()
            Text(state.formattedDisplayEnd())
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
        }
    }

    static func headerSymbol(state: FlintFocusActivityAttributes.ContentState,
                             privacyRedacted: Bool) -> String {
        if privacyRedacted { return "flame.fill" }
        return state.symbolName
    }

    static func headerTrailingTint(state: FlintFocusActivityAttributes.ContentState,
                                   privacyRedacted: Bool) -> Color {
        if privacyRedacted { return FlintBrand.bone }
        return state.isBreakOrRecovery ? FlintBrand.emberText : FlintBrand.bone
    }

    /// Static VoiceOver summary evaluated at focus time (zero per-second tick spam).
    static func accessibilitySummary(
        state: FlintFocusActivityAttributes.ContentState,
        needsCheck: Bool,
        privacyRedacted: Bool,
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        if privacyRedacted {
            return "Flint. Open Flint to check."
        }
        let endTime = FlintEndTimeFormatting.spoken(
            state.displayEndDate,
            relativeTo: state.startedAt,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        let atEndTime = FlintEndTimeFormatting.atSpoken(
            state.displayEndDate,
            relativeTo: state.startedAt,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        let staleTime = FlintEndTimeFormatting.spoken(
            state.staleAt,
            relativeTo: state.startedAt,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
        switch state.effectiveMode {
        case .ordinaryBreak:
            if needsCheck {
                return "Flint 5-minute break. Status needs checking. Open Flint to check."
            }
            if state.showsCheckInIndicator {
                return "Flint 5-minute break, \(state.displayTier). Check in before \(staleTime). Break ends \(atEndTime)."
            }
            return "Flint 5-minute break, \(state.displayTier). Break ends \(atEndTime). At zero, open Flint to check."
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
                return "Flint Pomodoro planned rest, \(state.displayTier). Check in before \(staleTime). Focus resumes \(atEndTime)."
            }
            return "Flint Pomodoro planned rest, \(state.displayTier). Focus resumes \(atEndTime). At zero, open Flint to check."
        case .focus:
            if needsCheck {
                return "Flint. Status needs checking. Open Flint to check."
            }
            if state.showsCheckInIndicator {
                return "Flint \(state.cause), \(state.displayTier). Check in before \(staleTime). Planned end \(atEndTime)."
            }
            return "Flint \(state.cause), \(state.displayTier). Planned end \(atEndTime). At zero, open Flint to check."
        }
    }
}

/// Shared between `FlintWidgetsExtension` and `FlintTests` so Dynamic Island trailing
/// redaction and tinting remain directly unit-testable without booting a simulator.
@available(iOS 16.1, *)
struct DynamicIslandExpandedTrailingView: View {
    let state: FlintFocusActivityAttributes.ContentState
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    var body: some View {
        if !isPrivacyRedacted {
            Text(state.displayTier)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(Self.tint(for: state, privacyRedacted: isPrivacyRedacted))
                .privacySensitive()
        }
    }

    static func tint(for state: FlintFocusActivityAttributes.ContentState,
                     privacyRedacted: Bool) -> Color {
        if privacyRedacted { return FlintBrand.mist }
        return state.isEmergencyRecovery ? FlintBrand.emberText : FlintBrand.mist
    }
}
