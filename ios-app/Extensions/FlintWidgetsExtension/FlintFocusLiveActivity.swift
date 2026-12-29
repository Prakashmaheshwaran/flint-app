import ActivityKit
import SwiftUI
import WidgetKit
import FlintCore

@available(iOS 16.1, *)
struct FlintFocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlintFocusActivityAttributes.self) { context in
            FlintFocusActivityView(state: context.state, needsCheck: needsCheck(context))
                .activityBackgroundTint(FlintBrand.ground)
                .activitySystemActionForegroundColor(FlintBrand.bone)
                .foregroundStyle(FlintBrand.bone)
                .widgetURL(FlintGlancePresentation.openURL)
        } dynamicIsland: { context in
            let stale = needsCheck(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    DynamicIslandExpandedLeadingView(state: context.state, stale: stale)
                        .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    DynamicIslandExpandedTrailingView(state: context.state)
                        .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.center) {
                    DynamicIslandExpandedCenterView(state: context.state, stale: stale)
                        .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    DynamicIslandExpandedBottomView(state: context.state, stale: stale)
                        .environment(\.colorScheme, .dark)
                }
            } compactLeading: {
                DynamicIslandCompactLeadingView(state: context.state, stale: stale)
                    .environment(\.colorScheme, .dark)
            } compactTrailing: {
                DynamicIslandCompactTrailingView(state: context.state, stale: stale)
                    .environment(\.colorScheme, .dark)
            } minimal: {
                DynamicIslandMinimalView(state: context.state, stale: stale)
                    .environment(\.colorScheme, .dark)
            }
            .widgetURL(FlintGlancePresentation.openURL)
        }
    }

    private func needsCheck(_ context: ActivityViewContext<FlintFocusActivityAttributes>) -> Bool {
        if #available(iOS 16.2, *) { return context.isStale || context.state.needsCheck }
        return context.state.needsCheck
    }
}

@available(iOS 16.1, *)
private struct DynamicIslandExpandedLeadingView: View {
    let state: FlintFocusActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }
    private var resting: Bool { state.isPlannedRest && !stale }

    var body: some View {
        Group {
            if isPrivacyRedacted {
                Label {
                    Text("Flint")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } icon: {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(FlintBrand.ember)
                        .accessibilityHidden(true)
                }
            } else if resting {
                Label {
                    Text("Planned rest")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .privacySensitive()
                } icon: {
                    Image(systemName: state.symbolName)
                        .foregroundStyle(FlintBrand.mist)
                        .accessibilityHidden(true)
                }
            } else if state.isBreakOrRecovery {
                Label {
                    Text(state.displayCause)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .privacySensitive()
                } icon: {
                    Image(systemName: state.symbolName)
                        .foregroundStyle(iconTint)
                        .accessibilityHidden(true)
                }
            } else {
                Label {
                    Text(state.cause)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .privacySensitive()
                } icon: {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(FlintBrand.ember)
                        .accessibilityHidden(true)
                }
            }
        }
        .font(.headline)
        .foregroundStyle(FlintBrand.bone)
    }

    private var iconTint: Color {
        if isPrivacyRedacted { return FlintBrand.ember }
        return state.isEmergencyRecovery ? FlintBrand.emberText : FlintBrand.ember
    }
}

@available(iOS 16.1, *)
private struct DynamicIslandExpandedCenterView: View {
    let state: FlintFocusActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    var body: some View {
        Group {
            if isPrivacyRedacted || stale {
                Text("Open Flint to check")
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 2) {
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
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.expandedCenterAccessibilityLabel(stale: stale,
                                                                   privacyRedacted: isPrivacyRedacted))
    }
}

@available(iOS 16.1, *)
private struct DynamicIslandExpandedBottomView: View {
    let state: FlintFocusActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    var body: some View {
        if isPrivacyRedacted {
            Text("Open Flint")
                .foregroundStyle(FlintBrand.mist)
                .font(.caption)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Open Flint")
        } else {
            bottomContent
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(state.expandedBottomAccessibilityLabel(stale: stale,
                                                                           privacyRedacted: isPrivacyRedacted))
        }
    }

    private var bottomContent: some View {
        Group {
            if stale {
                Text("Open Flint")
                    .foregroundStyle(FlintBrand.bone)
            } else if state.isOrdinaryBreak {
                HStack(spacing: 3) {
                    Text("Break ends").privacySensitive()
                    Text(state.formattedDisplayEnd()).privacySensitive()
                    Text("· Open Flint")
                }
                .foregroundStyle(FlintBrand.mist)
            } else if state.isEmergencyRecovery {
                HStack(spacing: 3) {
                    Text("Resumes").privacySensitive()
                    Text(state.formattedDisplayEnd()).privacySensitive()
                    Text("· Open Flint")
                }
                .foregroundStyle(FlintBrand.mist)
            } else if state.isPlannedRest {
                if let formattedPhaseEnd = state.formattedPhaseEnd() {
                    HStack(spacing: 3) {
                        Text("Rest · focus resumes").privacySensitive()
                        Text(formattedPhaseEnd).privacySensitive()
                        Text("· Open Flint")
                    }
                    .foregroundStyle(FlintBrand.mist)
                } else {
                    HStack(spacing: 3) {
                        Text("Pomodoro · planned rest").privacySensitive()
                        Text("· Open Flint")
                    }
                    .foregroundStyle(FlintBrand.mist)
                }
            } else {
                HStack(spacing: 3) {
                    Text("Planned end").privacySensitive()
                    Text(state.formattedSessionEnd()).privacySensitive()
                    Text("· Open Flint")
                }
                .foregroundStyle(FlintBrand.mist)
            }
        }
        .font(.caption)
        .lineLimit(2)
        .minimumScaleFactor(0.85)
    }
}

@available(iOS 16.1, *)
private struct DynamicIslandCompactLeadingView: View {
    let state: FlintFocusActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    var body: some View {
        let symbol = state.compactLeadingSymbol(stale: stale, privacyRedacted: isPrivacyRedacted)
        Image(systemName: symbol)
            .foregroundStyle(tint(for: symbol))
            .accessibilityHidden(true)
    }

    private func tint(for symbol: String) -> Color {
        switch symbol {
        case "key.viewfinder": return FlintBrand.emberText
        case "pause.circle.fill": return FlintBrand.mist
        case "questionmark": return FlintBrand.bone
        default: return FlintBrand.ember
        }
    }
}

@available(iOS 16.1, *)
private struct DynamicIslandCompactTrailingView: View {
    let state: FlintFocusActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    var body: some View {
        if isPrivacyRedacted {
            Image(systemName: "ellipsis")
                .font(.caption)
                .foregroundStyle(FlintBrand.mist)
                .accessibilityLabel(state.compactTrailingAccessibilityLabel(stale: stale,
                                                                            privacyRedacted: true))
        } else if stale {
            Image(systemName: "questionmark")
                .foregroundStyle(FlintBrand.bone)
                .accessibilityLabel(state.compactTrailingAccessibilityLabel(stale: true,
                                                                            privacyRedacted: false))
        } else {
            HStack(spacing: 2) {
                if state.showsCheckInIndicator {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 8))
                        .foregroundStyle(FlintBrand.mist)
                        .accessibilityHidden(true)
                }
                Text(timerInterval: state.startedAt...max(state.startedAt, state.countdownEnd), countsDown: true)
                    .monospacedDigit()
                    .frame(minWidth: 38, maxWidth: 58)
                    .minimumScaleFactor(state.showsCheckInIndicator ? 0.8 : 0.85)
                    .font(.caption)
                    .foregroundStyle(FlintBrand.bone)
            }
            .privacySensitive()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.compactTrailingAccessibilityLabel(stale: false,
                                                                        privacyRedacted: false))
        }
    }
}

@available(iOS 16.1, *)
private struct DynamicIslandMinimalView: View {
    let state: FlintFocusActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    var body: some View {
        let symbol = state.minimalSymbol(stale: stale, privacyRedacted: isPrivacyRedacted)
        Image(systemName: symbol)
            .foregroundStyle(tint(for: symbol))
            .accessibilityLabel(state.minimalAccessibilityLabel(stale: stale,
                                                                privacyRedacted: isPrivacyRedacted))
    }

    private func tint(for symbol: String) -> Color {
        switch symbol {
        case "key.viewfinder": return FlintBrand.emberText
        case "pause.circle.fill": return FlintBrand.mist
        case "questionmark": return FlintBrand.bone
        default: return FlintBrand.ember
        }
    }
}
