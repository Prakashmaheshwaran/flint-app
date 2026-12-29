import SwiftUI
import FamilyControls
import FlintCore

/// A read-only explanation of the rules covering one picked target and its committed credits.
struct AppDetailView: View {
    let target: PickedTarget
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var presentation: AppDetailPresentation?
    @State private var refreshAt: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 10) {
                            FlintAppTile(target: target, size: 44)
                                .accessibilityHidden(true)
                            targetTitle
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        HStack(spacing: 12) {
                            FlintAppTile(target: target, size: 44)
                                .accessibilityHidden(true)
                            targetTitle
                        }
                    }
                }
                .padding(.top, 8)

                if let presentation {
                    headline(presentation.headline)
                        .padding(.top, 14)
                    if presentation.headline == .unavailable || presentation.showsDegradedNote {
                        Button("Check again", action: checkAgain)
                            .buttonStyle(GhostButtonStyle(height: 44))
                            .padding(.top, 12)
                    }
                    if presentation.showsDegradedNote {
                        Text("Some rules need a check. Open Rules to review them.")
                            .flintSecondary()
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }
                    if let end = presentation.ordinaryBreakEnd {
                        Text("A break is running in Flint. It may cover only some apps. The next break ends at \(AppDetailPresentation.endText(end)).")
                            .flintSecondary(14)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 10)
                    }
                    if !presentation.rows.isEmpty {
                        Text("Rules that apply").flintEyebrow()
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 28)
                        FlintCard {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(presentation.rows) { row in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(row.name).flintRowTitle()
                                        Text("\(row.kind) · \(row.tier)").flintSecondary()
                                        Text(row.detail).flintSecondary()
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(row.accessibilitySummary)
                                }
                            }
                        }
                        .padding(.top, 10)
                    }
                    if presentation.showsUncertaintyNote {
                        Text("Another rule may also apply to this, but Flint can’t confirm whether it does.")
                            .flintSecondary()
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 10)
                    }
                    if let opens = presentation.opens {
                        Text("Open limit").flintEyebrow()
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 28)
                        Group {
                            switch opens {
                            case .used(let count, let cap):
                                Text("Used \(count) of \(cap) opens this period")
                            case .unavailable(let cap):
                                Text("The count is unavailable. The daily limit is \(cap) opens.")
                            }
                        }
                        .flintSecondary(15)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                    }
                    Text("Screen Time doesn’t confirm whether this app or site is blocked right now. Another rule may still apply when one ends.")
                        .flintSecondary()
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 28)
                } else {
                    ProgressView().padding(.top, 24)
                        .accessibilityLabel("Loading")
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(FlintGroundBackground())
        .flintTabBarInset()
        .navigationBarTitleDisplayMode(.inline)
        .modifier(AppProtectionRefresh(deadline: refreshAt, reload: { _ = load() }))
    }

    private var targetTitle: some View {
        target.label
            .labelStyle(.titleOnly)
            .flintTitle(26)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @discardableResult
    private func load() -> AppDetailPresentation {
        let reading = AppDetailLoader.read(target.key)
        presentation = reading.presentation
        refreshAt = reading.refreshAt
        return reading.presentation
    }

    private func checkAgain() {
        let latest = load()
        UIAccessibility.post(notification: .announcement, argument: Self.checkAgainAnnouncement(for: latest))
    }

    static func checkAgainAnnouncement(for presentation: AppDetailPresentation?) -> String {
        guard let presentation, presentation.headline != .unavailable else {
            return "Protection state is still unavailable."
        }
        if presentation.showsDegradedNote {
            return "Protection state updated. Some rules still need a check."
        }
        return "Protection state updated."
    }

    @ViewBuilder private func headline(_ headline: AppDetailPresentation.Headline) -> some View {
        Group {
            switch headline {
            case .unavailable:
                Text("Protection state is unavailable right now, so Flint won’t guess what covers this.")
            case .paused:
                Text("Protection is paused for Emergency Pass recovery.")
            case .blocked(let name, 0, let until?):
                Text("\(name) applies until \(AppDetailPresentation.endText(until)).")
            case .blocked(let name, 0, nil):
                Text("\(name) is active in Flint with no set end time.")
            case .blocked(let name, let others, let until?):
                Text("\(name) and \(others) more apply. The last known block ends \(AppDetailPresentation.endText(until)).")
            case .blocked(let name, let others, nil):
                Text("\(name) and \(others) more apply. At least one has no set end time.")
            case .coveredNotBlocking:
                Text("A rule covers this app or site. Flint has no confirmed block right now.")
            case .coveredByLimitUnconfirmed:
                Text("A limit applies. Flint has no confirmed block right now.")
            case .uncertain:
                Text("Flint can’t tell for sure which rules cover this.")
            case .notCovered:
                Text("Flint found no matching rule right now.")
            }
        }
        .font(FlintFont.text(16, weight: .medium))
        .foregroundStyle(FlintBrand.bone)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Refresh at known rule boundaries and while returning from changes in Settings.
/// A foreground screen never needs to poll the ledger for a ticking countdown.
struct AppProtectionRefresh: ViewModifier {
    let deadline: Date?
    let reload: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear(perform: reload)
            .onChange(of: scenePhase) { if $0 == .active { reload() } }
            .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)
                .receive(on: RunLoop.main)) { _ in
                if scenePhase == .active { reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                if scenePhase == .active { reload() }
            }
            .task(id: scenePhase == .active ? deadline : nil) {
                guard scenePhase == .active, let deadline else { return }
                let seconds = max(0.1, min(86_400, deadline.timeIntervalSinceNow))
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if !Task.isCancelled { reload() }
            }
    }
}

/// Shared read-only coverage for both the picker and a specific app or site.
enum AppDetailLoader {
    typealias Coverage = FlintProtectionStatus.CoverageInputs

    static func read(_ key: String) -> (presentation: AppDetailPresentation, refreshAt: Date?) {
        var environment = FlintProtectionStatus.ObservationEnvironment.system
        let state = environment.loadLedgerState()
        let instant = FlintLedgerInstant(clock: environment.clock)
        environment.loadLedgerState = { state }
        let source = coverage(now: instant.wall, environment: environment)
        let usage = state?.openCredits.observedUsage(for: key, at: instant)
        let detail = presentation(for: key, coverage: source, used: usage?.used)
        let reset = detail.opens == nil ? nil : usage?.reset.addingTimeInterval(FlintExpiryRefreshSchedule.expiryLeeway)
        return (detail, [source.flatMap(refreshDate), reset].compactMap { $0 }.min())
    }

    static func coverage(now: Date = Date(),
                         environment: FlintProtectionStatus.ObservationEnvironment = .system) -> Coverage? {
        FlintProtectionStatus.currentCoverage(now: now, environment: environment) {
            FlintGroupStore()?.loadSessionSelection(sessionID: $0)
        }
    }

    static func refreshDate(_ coverage: Coverage) -> Date? {
        let inputs = coverage.protection
        let snapshot = FlintProtectionStatusBuilder.make(inputs)
        return FlintExpiryRefreshSchedule.nextRefreshDate(
            now: inputs.now, recoveryGate: .enforcing,
            additionalDeadlines: [snapshot.validUntil, inputs.activeSession?.phaseEndsAt, coverage.ordinaryBreakEnd].compactMap { $0 }
        )
    }

    static func presentation(for targetKey: String, coverage: Coverage?, used: Int? = nil) -> AppDetailPresentation {
        guard let coverage else {
            return AppDetailPresentation(.init(state: .unavailable, causes: [], coverageUncertain: true))
        }
        let result = FlintProtectionStatus.contributors(
            for: targetKey, inputs: coverage.protection,
            coverageByCauseID: FlintProtectionStatus.coverageScopes(for: coverage))
        return AppDetailPresentation(.init(
            state: result.state, causes: result.causes, openCount: used,
            openCap: result.openCap, coverageUncertain: result.coverageUncertain,
            ordinaryBreakEnd: coverage.ordinaryBreakEnd))
    }
}
