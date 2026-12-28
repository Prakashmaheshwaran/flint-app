import FamilyControls
import FlintCore
import SwiftUI

/// Copies only the selection. The second editor owns its own identity and save flow.
struct RuleCompanion: View {
    let source: RulePairing.Source
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairing: RulePairing?
    @State private var draft: Draft?

    private struct Draft: Identifiable {
        let id = UUID()
        let selection: FamilyActivitySelection
    }

    private var destination: RulePairingCard.Destination {
        switch source {
        case .dailyLimit: return .schedule
        case .schedule: return .dailyLimit
        }
    }

    var body: some View {
        Group {
            if let pairing {
                RulePairingCard(destination: destination, matches: pairing.matches,
                    hasCategories: pairing.hasCategories, canCreate: pairing.canCreate,
                    create: openDraft, retry: refresh)
            } else {
                ProgressView().accessibilityLabel("Checking saved rules")
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { if $0 == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in refresh() }
        .sheet(item: $draft, onDismiss: refresh) { item in
            switch destination {
            case .schedule:
                ScheduleEditor(rule: nil, initialSelection: item.selection) { rule, ticket in
                    guard readPairing().copyIfSafe() == item.selection else { return .unavailable }
                    return FlintSchedulesController().upsert(rule, confirmation: ticket, creating: true, origin: .interactive)
                }
            case .dailyLimit:
                LimitEditor(limit: nil, initialSelection: item.selection) { limit, ticket in
                    guard readPairing().copyIfSafe() == item.selection else { return .unavailable }
                    return FlintLimitsController().upsert(limit, confirmation: ticket, creating: true, origin: .interactive)
                }
            }
        }
    }

    private func readPairing() -> RulePairing {
        RulePairing(source: source,
                    schedules: FlintSchedulesController().rulesIfAvailable(),
                    limits: FlintLimitsController().limitsIfAvailable(),
                    now: Date(),
                    authorized: AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime
                        && FlintPassRecoveryGate.read().permitsApplication)
    }

    private func refresh() {
        pairing = readPairing()
    }

    private func openDraft() {
        let current = readPairing()
        pairing = current
        guard let selection = current.copyIfSafe() else { return }
        draft = Draft(selection: selection)
    }
}
