import SwiftUI
import FamilyControls
import FlintCore

/// Opal-style detail for one app or site: what covers it today, whether it is blocked now, and
/// today's Open Limit use. Read-only; everything comes from `FlintProtectionStatus.contributors`.
struct AppDetailView: View {
    let target: PickedTarget
    @State private var presentation: AppDetailPresentation?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    FlintAppTile(target: target, size: 44)
                    target.label
                        .labelStyle(.titleOnly)
                        .flintTitle(26)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.top, 8)

                if let presentation {
                    headline(presentation.headline)
                        .padding(.top, 14)
                    if presentation.showsDegradedNote {
                        Text("Some protection needs attention. See You for details.")
                            .flintSecondary()
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }
                    if !presentation.rows.isEmpty {
                        Text("Covering it now").flintEyebrow()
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
                                    .accessibilityElement(children: .combine)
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
                                Text("Opens used today: \(count) of \(cap)")
                            case .unavailable(let cap):
                                Text("Today’s count isn’t available. Daily limit: \(cap) opens.")
                            }
                        }
                        .flintSecondary(15)
                        .padding(.top, 8)
                    }
                    Text("To change what covers it, edit the rule in Rules.")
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
        .onAppear { presentation = AppDetailLoader.presentation(for: target.key) }
    }

    @ViewBuilder private func headline(_ headline: AppDetailPresentation.Headline) -> some View {
        Group {
            switch headline {
            case .unavailable:
                Text("Protection state is unavailable right now, so Flint won’t guess what covers this.")
            case .paused:
                Text("Protection is paused for Emergency Pass recovery.")
            case .blocked(let name, 0, let until?):
                Text("Blocked now by \(name), until \(AppDetailPresentation.endText(until)).")
            case .blocked(let name, 0, nil):
                Text("Blocked now by \(name), until it’s stopped.")
            case .blocked(let name, let others, let until?):
                Text("Blocked now by \(name) and \(others) more, until \(AppDetailPresentation.endText(until)).")
            case .blocked(let name, let others, nil):
                Text("Blocked now by \(name) and \(others) more, until the last one is stopped.")
            case .coveredNotBlocking:
                Text("Covered now, but not blocked right now.")
            case .coveredByLimitUnconfirmed:
                Text("A limit covers this. Flint can’t confirm right now whether it’s blocking.")
            case .uncertain:
                Text("Flint can’t tell for sure which rules cover this.")
            case .notCovered:
                Text("No rule covers this right now.")
            }
        }
        .font(FlintFont.text(16, weight: .medium))
        .foregroundStyle(FlintBrand.bone)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The one call into lane B's read-only status API (ADR-012 §8: no lock, write or migration).
enum AppDetailLoader {
    static func presentation(for targetKey: String, now: Date = Date()) -> AppDetailPresentation {
        // Committed pass via the non-mutating peek; a missing/corrupt ledger stays unavailable.
        let ledgerPass = FlintProtectionLedger.appGroup().flatMap { try? $0.peek().get() }?.pass
        let inputs = FlintProtectionStatus.currentInputs(now: now, ledgerPass: ledgerPass)
        let store = FlintGroupStore()
        guard let rules = store?.loadRules() else {
            return AppDetailPresentation(.init(state: .unavailable, causes: [], coverageUncertain: true))
        }
        // The running session's frozen selection and its recorded mode, never the picker's next
        // selection: an Allow List session's kept apps are not blocked by it.
        let sessionSelection = inputs.activeSession.flatMap {
            store?.loadSessionSelection(sessionID: $0.session.id)
        }
        let coverage = FlintProtectionStatus.coverageScopes(for: .init(
            protection: inputs, sessionSelection: sessionSelection,
            sessionAllowListMode: inputs.activeSession?.session.isAllowList ?? false,
            schedules: rules, timeLimits: store?.loadLimits() ?? [],
            openLimits: FlintOpenLimitRule.loadAll()))
        let result = FlintProtectionStatus.contributors(
            for: targetKey, inputs: inputs, coverageByCauseID: coverage,
            counterState: strictOpenCounter())
        return AppDetailPresentation(.init(
            state: result.state, causes: result.causes, openCount: result.openCount,
            openCap: result.openCap, coverageUncertain: result.coverageUncertain))
    }

    /// Only a stored, decodable counter counts; a missing or malformed one is "unavailable",
    /// never a fresh zero (ADR-012 §5, §8).
    private static func strictOpenCounter(defaults: UserDefaults? = .flintGroup) -> FlintOpenLimitState? {
        guard let data = defaults?.data(forKey: "flint.openLimit.state") else { return nil }
        return try? JSONDecoder().decode(FlintOpenLimitState.self, from: data)
    }
}
