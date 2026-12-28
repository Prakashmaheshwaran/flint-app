import SwiftUI
#if DEBUG
import ActivityKit
import WidgetKit
import FlintCore

/// Simulator evidence only. Uses an isolated suite and the public publisher; never
/// writes the production App Group, changes consent or arms Screen Time.
struct FlintUIPreviewGlance: View {
    enum Mode: String {
        case widgetSmall = "small"
        case widgetMedium = "medium"
        case widgetAccessory = "accessory"
        case breakStates = "break"
        case passStates = "pass"
        case staleStates = "stale"
        case allBreakPass = "all"
    }

    @available(iOS 16.1, *)
    struct LiveActivityFixture: Identifiable {
        let id: String
        let title: String
        let sessionID: String
        let state: FlintFocusActivityAttributes.ContentState
        let needsCheck: Bool
    }

    let family: WidgetFamily
    let mode: Mode
    @State private var previewColorScheme: ColorScheme = .dark
    private let now = Date()

    init(family: WidgetFamily = .accessoryRectangular, mode: Mode = .widgetAccessory) {
        self.family = family
        self.mode = mode
    }

    /// Deterministic synthetic Live Activity fixtures for break & Emergency Pass recovery.
    /// Zero production App Group writes, zero Screen Time arming, isolated `glance-preview-*` IDs.
    @available(iOS 16.1, *)
    static func liveActivityFixtures(at now: Date, filter: Mode = .allBreakPass) -> [LiveActivityFixture] {
        let breakStart = now.addingTimeInterval(-60)
        let breakEnd = now.addingTimeInterval(240)
        let sessionEnd = now.addingTimeInterval(1800)
        let passStart = now.addingTimeInterval(-600)
        let passEnd = now.addingTimeInterval(3000)

        let all: [LiveActivityFixture] = [
            .init(
                id: "break-active",
                title: "break-active · 5-min break (Harder)",
                sessionID: "glance-preview-break-active",
                state: .init(
                    cause: "5-min break", tier: "Harder",
                    startedAt: breakStart, endsAt: sessionEnd, staleAt: breakEnd,
                    needsCheck: false, mode: .ordinaryBreak, windowEndsAt: breakEnd
                ),
                needsCheck: false
            ),
            .init(
                id: "break-checkin",
                title: "break-checkin · staleAt < breakEndsAt",
                sessionID: "glance-preview-break-checkin",
                state: .init(
                    cause: "5-min break", tier: "Harder",
                    startedAt: breakStart, endsAt: sessionEnd, staleAt: now.addingTimeInterval(90),
                    needsCheck: false, mode: .ordinaryBreak, windowEndsAt: breakEnd
                ),
                needsCheck: false
            ),
            .init(
                id: "break-stale",
                title: "break-stale · Open Flint to check",
                sessionID: "glance-preview-break-stale",
                state: .init(
                    cause: "5-min break", tier: "Harder",
                    startedAt: breakStart, endsAt: sessionEnd, staleAt: breakEnd,
                    needsCheck: true, mode: .ordinaryBreak, windowEndsAt: breakEnd
                ),
                needsCheck: true
            ),
            .init(
                id: "pass-recovery",
                title: "pass-recovery · Emergency Pass (60 min)",
                sessionID: "glance-preview-pass-recovery",
                state: .init(
                    cause: "Emergency Pass", tier: "Recovery",
                    startedAt: passStart, endsAt: passEnd, staleAt: passEnd,
                    needsCheck: false, mode: .emergencyRecovery, windowEndsAt: passEnd
                ),
                needsCheck: false
            ),
            .init(
                id: "pass-stale",
                title: "pass-stale · Emergency Pass stale",
                sessionID: "glance-preview-pass-stale",
                state: .init(
                    cause: "Emergency Pass", tier: "Recovery",
                    startedAt: passStart, endsAt: passEnd, staleAt: passEnd,
                    needsCheck: true, mode: .emergencyRecovery, windowEndsAt: passEnd
                ),
                needsCheck: true
            ),
        ]

        switch filter {
        case .breakStates:
            return all.filter { $0.id.hasPrefix("break-") }
        case .passStates:
            return all.filter { $0.id.hasPrefix("pass-") }
        case .staleStates:
            return all.filter { $0.needsCheck }
        default:
            return all
        }
    }

    private var input: FlintGlanceInput {
        let suite = "FlintUIPreviewGlance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let active = FlintActiveSession(id: "glance-preview", name: "Fixture study", startedAt: now.addingTimeInterval(-600),
            endsAt: now.addingTimeInterval(1800), breakLevel: .harder, monitorName: "preview-monitor",
            monotonicStart: 400, bootSessionID: "preview-boot")
        let environment = FlintProtectionStatus.ObservationEnvironment(authorized: { true },
            registeredActivities: { [active.monitorName] },
            clock: .init(now: { now }, monotonic: { 1000 }, bootSessionID: { "preview-boot" }, calendar: { .current }),
            loadActiveSession: { active }, hasActiveSessionRecord: { true }, loadArmingHealth: { .init() })
        FlintProtectionStatus.publishFromCurrentState(now: now, defaults: defaults,
            pass: .init(eligibility: .available), environment: environment, effects: .silent)
        return FlintGlanceReader.project(FlintProtectionStatus.load(now: now, from: defaults), at: now)
            .replacingHistory(.init(availability: .value, seconds: 1200, inProgress: true, readAt: now))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("DEBUG fixture preview").font(.headline)
                Text("Simulated observation · no enforcement").font(.caption)
                Picker("Appearance", selection: $previewColorScheme) {
                    Text("Dark").tag(ColorScheme.dark)
                    Text("Light").tag(ColorScheme.light)
                }
                .pickerStyle(.segmented)

                if [.breakStates, .passStates, .staleStates, .allBreakPass].contains(mode) {
                    if #available(iOS 16.1, *) {
                        ForEach(Self.liveActivityFixtures(at: now, filter: mode)) { fixture in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(fixture.title).font(.caption).foregroundStyle(.secondary)
                                FlintFocusActivityView(state: fixture.state, needsCheck: fixture.needsCheck)
                                    .background(FlintBrand.ground)
                                    .clipShape(RoundedRectangle(cornerRadius: 18))
                                    .environment(\.colorScheme, previewColorScheme)
                            }
                        }
                    }
                } else {
                    if family == .systemSmall || family == .systemMedium {
                        widget(family, width: family == .systemSmall ? 170 : 350, height: 180)
                    } else {
                        widget(.accessoryInline, width: 350, height: 35)
                        widget(.accessoryCircular, width: 80, height: 80)
                        widget(.accessoryRectangular, width: 250, height: 100)
                    }
                    if #available(iOS 16.1, *), let plan = FlintGlanceActivityPlan.make(input, optedIn: true, systemEnabled: true, at: now) {
                        Text("Live Activity content preview").font(.caption)
                        FlintFocusActivityView(state: .init(cause: plan.cause, tier: plan.tier, startedAt: plan.startedAt,
                            endsAt: plan.endsAt, staleAt: plan.staleAt, needsCheck: false,
                            phase: plan.phase, phaseEndsAt: plan.phaseEndsAt,
                            mode: plan.mode, windowEndsAt: plan.windowEndsAt), needsCheck: false)
                            .background(FlintBrand.ground).clipShape(RoundedRectangle(cornerRadius: 18))
                            .environment(\.colorScheme, previewColorScheme)
                        Button("Start fixture Live Activity") { requestFixture(plan) }
                            .buttonStyle(.bordered)
                    }
                    if #available(iOS 16.1, *) {
                        Divider()
                        Text("Break & Emergency Pass Live Activity previews").font(.caption)
                        ForEach(Self.liveActivityFixtures(at: now, filter: .allBreakPass)) { fixture in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(fixture.title).font(.caption).foregroundStyle(.secondary)
                                FlintFocusActivityView(state: fixture.state, needsCheck: fixture.needsCheck)
                                    .background(FlintBrand.ground)
                                    .clipShape(RoundedRectangle(cornerRadius: 18))
                                    .environment(\.colorScheme, previewColorScheme)
                            }
                        }
                    }
                }
                Text("Widget content only; OS placement is separate.").font(.caption)
            }
            .padding()
        }
        .preferredColorScheme(previewColorScheme)
    }

    private func widget(_ family: WidgetFamily, width: CGFloat, height: CGFloat) -> some View {
        FlintGlanceWidgetView(entry: .init(date: now, input: input), familyOverride: family)
            .padding(family == .systemSmall || family == .systemMedium ? 14 : 0)
            .frame(width: width, height: height)
            .background(FlintBrand.ground).clipShape(RoundedRectangle(cornerRadius: 18))
            .environment(\.colorScheme, previewColorScheme)
    }

    @available(iOS 16.1, *)
    private func requestFixture(_ plan: FlintGlanceActivityPlan) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = FlintFocusActivityAttributes.ContentState(cause: plan.cause, tier: plan.tier,
            startedAt: plan.startedAt, endsAt: plan.endsAt, staleAt: plan.staleAt, needsCheck: false,
            phase: plan.phase, phaseEndsAt: plan.phaseEndsAt,
            mode: plan.mode, windowEndsAt: plan.windowEndsAt)
        // A distinct fixture ID cannot be confused with a real protection occurrence.
        guard !Activity<FlintFocusActivityAttributes>.activities.contains(where: { $0.attributes.sessionID == "glance-preview" }) else { return }
        if #available(iOS 16.2, *) {
            _ = try? Activity.request(attributes: FlintFocusActivityAttributes(sessionID: "glance-preview"),
                content: ActivityContent(state: state, staleDate: plan.staleAt), pushType: nil)
        } else {
            _ = try? Activity.request(attributes: FlintFocusActivityAttributes(sessionID: "glance-preview"), contentState: state, pushType: nil)
        }
    }
}
#endif

extension View {
    @ViewBuilder func flintGlanceGallery() -> some View {
        #if DEBUG
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "-FlintUIPreviewGlance"),
           ProcessInfo.processInfo.arguments.indices.contains(index + 1) {
            let value = ProcessInfo.processInfo.arguments[index + 1]
            switch value {
            case "small": FlintUIPreviewGlance(family: .systemSmall, mode: .widgetSmall)
            case "medium": FlintUIPreviewGlance(family: .systemMedium, mode: .widgetMedium)
            case "break": FlintUIPreviewGlance(family: .accessoryRectangular, mode: .breakStates)
            case "pass": FlintUIPreviewGlance(family: .accessoryRectangular, mode: .passStates)
            case "stale": FlintUIPreviewGlance(family: .accessoryRectangular, mode: .staleStates)
            case "all": FlintUIPreviewGlance(family: .accessoryRectangular, mode: .allBreakPass)
            default: FlintUIPreviewGlance(family: .accessoryRectangular, mode: .widgetAccessory)
            }
        } else { self }
        #else
        self
        #endif
    }
}
