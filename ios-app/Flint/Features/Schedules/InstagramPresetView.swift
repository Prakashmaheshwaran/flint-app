import SwiftUI
import FamilyControls
import ManagedSettings
import FlintCore
import UIKit

@available(iOS 17.4, *)
@MainActor
struct InstagramPresetView: View {
    @Environment(\.scenePhase) private var phase
    @State private var selection = FamilyActivitySelection()
    @State private var picking = false
    @StateObject private var auth = AuthorizationModel()
    @State private var status = FlintInstagram.status(checked: false)
    @State private var busy = false
    @State private var failure: String?
    @State private var passLabel = "Checking…"
    @State private var confirmation: Confirmation?
    @StateObject private var deletionGuard = RuleDeletionGuardMonitor()
    @State private var showDeletionGuardSheet = false

    private struct Confirmation: Identifiable, Sendable {
        let id = UUID()
        enum Action: Sendable {
            case enable(FlintInstagramEnableExpectation, Data)
            case disable(UUID)
        }
        let action: Action
        let end: Date

        var enabling: Bool {
            if case .enable = action { return true }
            return false
        }
    }

    private var canEnable: Bool {
        guard status.access.permitsSetup else { return false }
        if status.id == nil { return FlintInstagram.selected(selection) != nil }
        return status.disabled && (status.token != nil || FlintInstagram.selected(selection) != nil)
    }

    private var effectiveSelection: FamilyActivitySelection {
        if FlintInstagram.selected(selection) != nil { return selection }
        var saved = FamilyActivitySelection()
        if let token = status.token { saved.applicationTokens = [token] }
        return saved
    }

    var body: some View {
        Form {
            Section("Selected app") {
                Text(status.message)
                if status.access == .required {
                    AuthorizationControls(auth: auth, identifierPrefix: "instagram.access") { refresh() }
                }
                if let token = status.token ?? FlintInstagram.selected(selection) {
                    Label(token)
                }
                if status.id == nil {
                    Button("Choose Instagram") {
                        checkStatus()
                        if status.access.permitsSetup && status.id == nil { picking = true }
                    }.disabled(!status.access.permitsSetup)
                    Text("Pick exactly one app, without categories or websites. Verify the label above. Apple hides app identities from Flint, so this preset follows whichever app you choose.")
                }
                Button("Check again") { refresh() }
            }
            Section("Every day · local time") {
                Text("Use adds up across opens. After 5 minutes, the app rests for 25 minutes. A fresh 5 minutes follows each rest, repeatedly.")
                Text("Blocked from 22:30 to 11:00. The later end wins when blocks overlap. Other Flint rules still apply.")
                Text("Screen Time can deliver events late or miss them. Timing is approximate. Partial use resets during the night and may be lost if iOS monitoring needs repair. Reopen Flint after a restart or clock change.")
                Text("If iOS can’t schedule the end of a cooldown, Flint temporarily lifts it. Flint may restore it until the original end time. Tap Check again to retry. The night block stays separate.")
            }
            Section("Hardcore") {
                Text("No ordinary breaks, early stop or changes to the app. The rule renews at 11:00 daily. Disable it for the next boundary, then delete the preset once all protection has ended.")
                Text("An available Emergency Pass in You suspends all protection for an hour and allows disabling rules. Usage can still count during recovery.")
                Text("Emergency Pass: \(passLabel)")
                if let queued = status.queued {
                    Text("Turning off at \(queued.formatted()). The preset stays saved until you delete it.")
                } else if status.id == nil || status.disabled {
                    Button("Review and enable") {
                        let owner = status.id
                        checkStatus()
                        guard status.access.permitsSetup, owner == status.id, status.queued == nil,
                              owner == nil || status.disabled,
                              let end = FlintInstagram.boundary(),
                              let data = try? JSONEncoder().encode(effectiveSelection) else { reportFailure(); return }
                        let expected = owner.map { FlintInstagramEnableExpectation.disabledPreset(id: $0) } ?? .absent
                        confirmation = Confirmation(action: .enable(expected, data), end: end)
                    }
                    .disabled(!canEnable)
                } else if let owner = status.id {
                    Button("Disable at next boundary") {
                        checkStatus()
                        guard status.access.permitsSetup, owner == status.id, !status.disabled,
                              status.queued == nil, let end = FlintInstagram.boundary() else { reportFailure(); return }
                        confirmation = Confirmation(action: .disable(owner), end: end)
                    }
                    .disabled(!status.access.permitsSetup)
                }
                if let owner = status.id {
                    RuleDeletionActionRow(
                        presentation: deletionGuard.presentation(
                            itemName: "Instagram preset",
                            itemType: "instagram",
                            stableID: owner.uuidString
                        )
                    ) {
                        if deletionGuard.status == .allowed && status.disabled {
                            deletePreset(id: owner)
                        } else {
                            deletionGuard.refresh()
                            showDeletionGuardSheet = true
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
        }
        .disabled(busy)
        .navigationTitle("Instagram preset")
        .familyActivityPicker(isPresented: $picking, selection: $selection)
        .sheet(isPresented: $showDeletionGuardSheet) {
            RuleDeletionGuardSheet(
                presentation: deletionGuard.presentation(
                    itemName: "Instagram preset",
                    itemType: "instagram",
                    stableID: status.id?.uuidString ?? "instagram"
                ),
                onCheckAgain: {
                    refresh()
                    deletionGuard.refresh()
                },
                onOpenEmergencyPass: { showDeletionGuardSheet = false },
                onDismiss: { showDeletionGuardSheet = false }
            )
        }
        .task(id: phase) {
            guard phase == .active else { return }
            checkStatus()
            deletionGuard.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                checkStatus()
            }
        }
        .onAppear {
            refresh()
            deletionGuard.refresh()
        }
        .onChange(of: picking) { open in
            guard !open, status.access.permitsSetup, status.id == nil else { return }
            if FlintInstagram.selected(selection) == nil {
                let message = "Choose one app and remove all categories and websites."
                failure = message
                UIAccessibility.post(notification: .announcement, argument: message)
            } else { failure = nil }
        }
        .onChange(of: auth.status) { _ in checkStatus() }
        .onChange(of: phase) { if $0 == .active { refresh(); deletionGuard.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
            refresh()
            deletionGuard.refresh()
        }
        .onChange(of: deletionGuard.status) { guardStatus in
            if showDeletionGuardSheet && guardStatus == .allowed && status.disabled {
                showDeletionGuardSheet = false
            }
        }
        .alert(item: $confirmation) { review in
            let enabling = review.enabling
            return Alert(title: Text(enabling ? "Enable Hardcore?" : "Disable at next boundary?"),
                message: Text("No ordinary early exit before \(review.end.formatted()). " +
                    (enabling ? "Renews daily until disabled." : "Protection continues until then; the preset stays saved as off.")),
                primaryButton: .default(Text(enabling ? "Enable Hardcore" : "Disable at boundary")) { refresh(review) },
                secondaryButton: .cancel())
        }
    }

    private func checkStatus() {
        if auth.status != AuthorizationCenter.shared.authorizationStatus { auth.refresh() }
        let latest = FlintInstagram.status()
        if !latest.access.permitsSetup || latest.id != status.id {
            let interrupted = picking || confirmation != nil
            picking = false
            confirmation = nil
            if interrupted { reportFailure() }
        }
        status = latest
    }

    private func reportFailure(_ custom: String? = nil) {
        let message = custom ?? "Couldn’t save the change. Check Screen Time access, then tap Check again and retry."
        failure = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func deletePreset(id: UUID) {
        guard !busy else { return }
        busy = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                FlintInstagram.delete(id: id)
            }.value
            status = FlintInstagram.status()
            deletionGuard.refresh()
            switch outcome {
            case .removed:
                failure = nil
            case let .deletionBlocked(blockers, nextOpportunity, hasOpenEnded):
                deletionGuard.applyBlocked(blockers: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
                showDeletionGuardSheet = true
            case .disabledOnly:
                reportFailure("Turn off the Instagram preset first, then delete it once protection has ended.")
            case .unavailable:
                reportFailure("Flint couldn’t verify protection state. Nothing was deleted.")
            }
            busy = false
        }
    }

    private func refresh(_ review: Confirmation? = nil) {
        guard !busy else { return }
        checkStatus()
        if review != nil, !status.access.permitsSetup { reportFailure(); return }
        busy = true
        Task {
            let success = await Task.detached(priority: .userInitiated) {
                guard let review else { FlintInstagram.reconcile(); return true }
                switch review.action {
                case let .disable(id):
                    return FlintInstagram.disable(id: id, confirmedEnd: review.end) == .disabledOnly
                case let .enable(expected, data):
                    guard let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) else { return false }
                    return FlintInstagram.enable(selection, confirmedEnd: review.end, expected: expected)
                }
            }.value
            status = FlintInstagram.status()
            deletionGuard.refresh()
            let pass = await FlintEmergencyPassController.displayStatus()
            passLabel = (try? pass.get().label) ?? "Status unavailable"
            if !success { reportFailure() } else if review != nil { failure = nil }
            busy = false
        }
    }
}
