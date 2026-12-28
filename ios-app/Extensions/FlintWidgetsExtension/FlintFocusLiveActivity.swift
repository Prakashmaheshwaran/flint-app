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
            let resting = context.state.isPlannedRest && !stale
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if resting {
                        Label("Planned rest", systemImage: context.state.symbolName).font(.headline)
                    } else {
                        Label {
                            Text(context.state.cause).privacySensitive()
                        } icon: {
                            Image(systemName: "flame.fill")
                        }
                        .font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.tier).font(.caption).privacySensitive()
                }
                DynamicIslandExpandedRegion(.center) {
                    if stale { Text("Open Flint to check") }
                    else {
                        VStack {
                            Text(context.state.countdownLabel).font(.caption)
                            countdown(context.state).font(.title2)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if stale {
                        Text("Open Flint").font(.caption)
                    } else if resting {
                        if let phaseEndsAt = context.state.phaseEndsAt {
                            HStack(spacing: 3) {
                                Text("Rest · focus resumes")
                                Text(phaseEndsAt, style: .time)
                                Text("· Open Flint")
                            }.font(.caption)
                        } else {
                            Text("Pomodoro · planned rest · Open Flint").font(.caption)
                        }
                    } else {
                        HStack(spacing: 3) {
                            Text("Planned end")
                            Text(context.state.endsAt, style: .time)
                            Text("· Open Flint")
                        }.font(.caption)
                    }
                }
            } compactLeading: {
                Image(systemName: resting ? context.state.symbolName : "flame.fill")
                    .foregroundStyle(resting ? FlintBrand.mist : FlintBrand.ember)
            } compactTrailing: {
                if stale { Image(systemName: "questionmark") }
                else {
                    HStack(spacing: 2) {
                        if context.state.showsCheckInIndicator {
                            Image(systemName: "arrow.clockwise").font(.system(size: 8))
                        }
                        countdown(context.state).frame(maxWidth: 55).font(.caption)
                    }
                    .accessibilityLabel(context.state.countdownLabel)
                }
            } minimal: {
                Image(systemName: stale ? "questionmark" : (resting ? context.state.symbolName : "flame.fill"))
            }
            .widgetURL(FlintGlancePresentation.openURL)
        }
    }

    private func needsCheck(_ context: ActivityViewContext<FlintFocusActivityAttributes>) -> Bool {
        if #available(iOS 16.2, *) { return context.isStale || context.state.needsCheck }
        return context.state.needsCheck
    }

    private func countdown(_ state: FlintFocusActivityAttributes.ContentState) -> some View {
        Text(timerInterval: state.startedAt...max(state.startedAt, state.countdownEnd), countsDown: true)
            .monospacedDigit()
    }
}
