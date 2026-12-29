import SwiftUI
import FamilyControls
import ManagedSettings
import FlintCore
import UIKit

enum InstagramPresetScheduleHeader {
    static let title = "Every day · local time"
    static let accessibilityLabel = "Every day, local time"
}

enum InstagramPresetActionHints {
    static func chooseAppHint(permitsSetup: Bool, interactionDisabled: Bool) -> String {
        if !permitsSetup { return "Allow Screen Time access above first." }
        if interactionDisabled { return "Wait for the current check to finish." }
        return ""
    }

    static func reviewAndEnableHint(
        permitsSetup: Bool,
        hasSelectedApp: Bool,
        canEnable: Bool,
        interactionDisabled: Bool
    ) -> String {
        if !permitsSetup { return "Allow Screen Time access above first." }
        if !hasSelectedApp { return "Choose one app above first." }
        if interactionDisabled { return "Wait for the current check to finish." }
        if !canEnable { return "Review the status above before enabling." }
        return ""
    }

    static func disableAtBoundaryHint(permitsSetup: Bool, interactionDisabled: Bool) -> String {
        if !permitsSetup { return "Allow Screen Time access above first." }
        if interactionDisabled { return "Wait for the current check to finish." }
        return ""
    }
}

@available(iOS 17.4, *)
@MainActor
struct InstagramPresetView: View {
    private enum ActiveSheet: Int, Identifiable {
        case deletionGuard
        case emergencyPass

        var id: Int { rawValue }
    }

    @Environment(\.scenePhase) private var phase
    @State private var selection = FamilyActivitySelection()
    @State private var picking = false
    @StateObject private var auth = AuthorizationModel()
    @State private var status = FlintInstagram.status(checked: false)
    @State private var feedback = InstagramPresetFeedbackState()
    @State private var confirmation: InstagramPresetConfirmation?
    @StateObject private var deletionGuard = RuleDeletionGuardMonitor()
    @State private var activeSheet: ActiveSheet?
    @AccessibilityFocusState private var focusedNotice: InstagramPresetFeedbackState.Notice?

    private var isModalPresented: Bool {
        picking || confirmation != nil || activeSheet != nil
    }

    private var canEnable: Bool {
        InstagramPresetSnapshot(status).canEnable(hasSelectedApp: FlintInstagram.selected(selection) != nil)
    }

    private var effectiveSelection: FamilyActivitySelection {
        if status.id == nil { return selection }
        var saved = FamilyActivitySelection()
        if let token = status.token { saved.applicationTokens = [token] }
        return saved
    }

    var body: some View {
        Form {
            Section("Selected app") {
                Text(status.message)
                if status.access == .required {
                    AuthorizationControls(auth: auth, identifierPrefix: "instagram.access") {
                        refreshAutomatically()
                    }
                    .disabled(feedback.isMutating)
                }
                if let token = FlintInstagram.selected(effectiveSelection) {
                    Label(token)
                }
                if status.id == nil {
                    Button {
                        let latest = pollStatus()
                        if latest.access.permitsSetup && latest.id == nil {
                            feedback.beginPicking()
                            picking = true
                        }
                    } label: {
                        Text("Choose Instagram")
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(!status.access.permitsSetup || feedback.isInteractionDisabled)
                    .accessibilityHint(
                        InstagramPresetActionHints.chooseAppHint(
                            permitsSetup: status.access.permitsSetup,
                            interactionDisabled: feedback.isInteractionDisabled
                        )
                    )
                    PickerFreezeTip()
                    Text("Pick exactly one app, without categories or websites. Verify the label above. Apple hides app identities from Flint, so this preset follows whichever app you choose.")
                }
                InstagramPresetCheckRow(feedback: feedback.checkFeedback, checkAgain: checkAgain)
                    .disabled(feedback.isCheckDisabled)
                ForEach(feedback.notices(in: .selectionSection), id: \.self) { notice in
                    noticeText(notice)
                }
            }
            Section {
                Text("Use adds up across opens. After 5 minutes, the app rests for 25 minutes. A fresh 5 minutes follows each rest, repeatedly.")
                Text("Blocked from 22:30 to 11:00. The later end wins when blocks overlap. Other Flint rules still apply.")
                Text("Screen Time can deliver events late or miss them. Timing is approximate. Partial use resets during the night and may be lost if iOS monitoring needs repair. Reopen Flint after a restart or clock change.")
                Text("If iOS can’t schedule the end of a cooldown, Flint temporarily lifts it. Flint may restore it until the original end time. Tap Check again to retry. The night block stays separate.")
            } header: {
                Text(InstagramPresetScheduleHeader.title)
                    .accessibilityLabel(InstagramPresetScheduleHeader.accessibilityLabel)
            }
            Section("Hardcore") {
                Text(InstagramPresetCopy.hardcoreSummary)
                Text(InstagramPresetCopy.emergencyPassSummary)
                Button {
                    activeSheet = .emergencyPass
                } label: {
                    Text(InstagramPresetCopy.emergencyPassButtonTitle)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!feedback.canOpenEmergencyPass)
                .accessibilityIdentifier("instagram.emergencyPass")
                .accessibilityHint(InstagramPresetCopy.emergencyPassButtonHint)
                if let queued = status.queued {
                    Text("Turning off at \(queued.formatted()). The preset stays saved until you delete it.")
                } else if status.id == nil || status.disabled {
                    Button {
                        let prior = InstagramPresetSnapshot(status)
                        let latest = pollStatus()
                        let encoded = FlintInstagram.selected(effectiveSelection) != nil
                            ? (try? JSONEncoder().encode(effectiveSelection))
                            : nil
                        guard let review = InstagramPresetConfirmation.prepareEnable(
                            prior: prior,
                            latest: latest,
                            boundary: FlintInstagram.boundary(),
                            encodedSelection: encoded
                        ) else {
                            _ = feedback.recordReviewInterruption()
                            deliver(
                                feedback.scheduleNoticeFocus(
                                    .interrupted(.review),
                                    deferUntilModalDismissed: isModalPresented
                                )
                            )
                            return
                        }
                        confirmation = review
                    } label: {
                        Text("Review and enable")
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(!canEnable || feedback.isInteractionDisabled)
                    .accessibilityHint(
                        InstagramPresetActionHints.reviewAndEnableHint(
                            permitsSetup: status.access.permitsSetup,
                            hasSelectedApp: FlintInstagram.selected(effectiveSelection) != nil,
                            canEnable: canEnable,
                            interactionDisabled: feedback.isInteractionDisabled
                        )
                    )
                } else if let owner = status.id {
                    Button {
                        let latest = pollStatus()
                        guard let review = InstagramPresetConfirmation.prepareDisable(
                            owner: owner,
                            latest: latest,
                            boundary: FlintInstagram.boundary()
                        ) else {
                            _ = feedback.recordReviewInterruption()
                            deliver(
                                feedback.scheduleNoticeFocus(
                                    .interrupted(.review),
                                    deferUntilModalDismissed: isModalPresented
                                )
                            )
                            return
                        }
                        confirmation = review
                    } label: {
                        Text("Disable at next boundary")
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(!status.access.permitsSetup || feedback.isInteractionDisabled)
                    .accessibilityHint(
                        InstagramPresetActionHints.disableAtBoundaryHint(
                            permitsSetup: status.access.permitsSetup,
                            interactionDisabled: feedback.isInteractionDisabled
                        )
                    )
                }
                if let owner = status.id {
                    RuleDeletionActionRow(
                        presentation: deletionGuard.presentation(
                            itemName: "Instagram preset",
                            itemType: "instagram",
                            stableID: owner.uuidString
                        )
                    ) {
                        let latest = pollStatus()
                        if deletionGuard.status == .allowed && latest.id == owner && latest.disabled {
                            deletePreset(id: owner)
                        } else if latest.id == owner {
                            deletionGuard.refresh()
                            activeSheet = .deletionGuard
                        } else {
                            _ = feedback.recordReviewInterruption()
                            deliver(
                                feedback.scheduleNoticeFocus(
                                    .interrupted(.review),
                                    deferUntilModalDismissed: isModalPresented
                                )
                            )
                        }
                    }
                    .disabled(feedback.isInteractionDisabled)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                }
                ForEach(feedback.notices(in: .hardcoreSection), id: \.self) { notice in
                    noticeText(notice)
                }
            }
        }
        .flintForm()
        .navigationTitle("Instagram preset")
        .familyActivityPicker(isPresented: $picking, selection: $selection)
        .sheet(item: $activeSheet, onDismiss: {
            deliver(feedback.consumePendingModalFeedback(modalPresented: isModalPresented))
            refreshAutomatically()
            deletionGuard.refresh()
        }) { sheet in
            switch sheet {
            case .deletionGuard:
                RuleDeletionGuardSheet(
                    presentation: deletionGuard.presentation(
                        itemName: "Instagram preset",
                        itemType: "instagram",
                        stableID: status.id?.uuidString ?? "instagram"
                    ),
                    onCheckAgain: {
                        refreshAutomatically()
                        deletionGuard.refresh()
                    },
                    onOpenEmergencyPass: { activeSheet = nil },
                    onDismiss: { activeSheet = nil }
                )
            case .emergencyPass:
                EmergencyPassSheet(
                    onKeep: { activeSheet = nil },
                    onApplied: {
                        refreshAfterPassApplied()
                        deletionGuard.refresh()
                    }
                )
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            pollStatusIfIdle()
            deletionGuard.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                pollStatusIfIdle()
            }
        }
        .onAppear {
            refreshAutomatically()
            deletionGuard.refresh()
        }
        .onChange(of: picking) { open in
            guard !open else { return }
            let invalidAnnouncement = feedback.handlePickerDismissed(
                hasValidSelection: FlintInstagram.selected(selection) != nil,
                status: InstagramPresetSnapshot(status)
            )
            if invalidAnnouncement != nil {
                deliver(
                    feedback.scheduleNoticeFocus(
                        .invalidSelection,
                        deferUntilModalDismissed: isModalPresented
                    )
                )
            } else {
                deliver(feedback.consumePendingModalFeedback(modalPresented: isModalPresented))
            }
        }
        .onChange(of: confirmation) { review in
            guard review == nil else { return }
            deliver(feedback.consumePendingModalFeedback(modalPresented: isModalPresented))
        }
        .onChange(of: auth.status) { _ in pollStatusIfIdle() }
        .onChange(of: phase) {
            if $0 == .active {
                refreshAutomatically()
                deletionGuard.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
            refreshAutomatically()
            deletionGuard.refresh()
        }
        .onChange(of: deletionGuard.status) { guardStatus in
            if activeSheet == .deletionGuard && guardStatus == .allowed && status.disabled {
                activeSheet = nil
            }
        }
        .alert(item: $confirmation) { review in
            let enabling = review.operation.isEnabling
            return Alert(
                title: Text(enabling ? "Enable Hardcore?" : "Disable at next boundary?"),
                message: Text(
                    "No ordinary early exit before \(review.end.formatted()). " +
                    (enabling ? "Renews daily until disabled." : "Protection continues until then; the preset stays saved as off.")
                ),
                primaryButton: .default(Text(enabling ? "Enable Hardcore" : "Disable at boundary")) {
                    commitConfirmation(review)
                },
                secondaryButton: .cancel()
            )
        }
    }

    private func noticeText(_ notice: InstagramPresetFeedbackState.Notice) -> some View {
        Text(notice.message)
            .foregroundStyle(notice.isError ? FlintBrand.danger : FlintBrand.emberText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(notice.accessibilityIdentifier)
            .accessibilityFocused($focusedNotice, equals: notice)
    }

    private func announce(_ message: String?) {
        guard let message, !message.isEmpty else { return }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func deliver(_ delivery: InstagramPresetFeedbackState.FeedbackDelivery) {
        if let notice = delivery.focusNotice {
            let generation = feedback.focusRequestGeneration
            Task { @MainActor in
                await Task.yield()
                guard !isModalPresented,
                      feedback.canApplyFocus(for: notice, generation: generation) else {
                    return
                }
                focusedNotice = notice
            }
        }
        announce(delivery.announcement)
    }

    private func apply(_ effect: InstagramPresetFeedbackState.StatusSyncEffect) {
        let closingModal = (effect.shouldClosePicker && picking) || (effect.shouldCloseConfirmation && confirmation != nil)
        if effect.shouldClosePicker { picking = false }
        if effect.shouldCloseConfirmation { confirmation = nil }
        deliver(
            feedback.resolveDelivery(
                for: effect,
                closingModal: closingModal,
                modalPresented: isModalPresented
            )
        )
    }

    private func pollStatusIfIdle() {
        guard !feedback.isInteractionDisabled else { return }
        _ = pollStatus()
    }

    @discardableResult
    private func pollStatus() -> InstagramPresetSnapshot {
        if auth.status != AuthorizationCenter.shared.authorizationStatus { auth.refresh() }
        let previous = InstagramPresetSnapshot(status)
        let latestStatus = FlintInstagram.status()
        let latest = InstagramPresetSnapshot(latestStatus)
        status = latestStatus
        let effect = feedback.applyStatusUpdate(
            previous: previous,
            latest: latest,
            isPicking: picking,
            confirmation: confirmation
        )
        apply(effect)
        return latest
    }

    private func refreshAutomatically() {
        guard let token = feedback.beginAutoRefresh() else { return }
        runReconcile(token: token, manual: false)
    }

    private func refreshAfterPassApplied() {
        guard let token = feedback.requestCoalescedAutoRefresh() else { return }
        runReconcile(token: token, manual: false)
    }

    private func checkAgain() {
        guard let token = feedback.beginManualCheck() else { return }
        runReconcile(token: token, manual: true)
    }

    private func runReconcile(token: Int, manual: Bool) {
        Task {
            await Task.detached(priority: .userInitiated) {
                FlintInstagram.reconcile()
            }.value
            if auth.status != AuthorizationCenter.shared.authorizationStatus { auth.refresh() }
            let previous = InstagramPresetSnapshot(status)
            let latestStatus = FlintInstagram.status()
            let latest = InstagramPresetSnapshot(latestStatus)
            let effect = manual
                ? feedback.finishManualCheck(
                    token: token,
                    previous: previous,
                    latest: latest,
                    isPicking: picking,
                    confirmation: confirmation,
                    at: Date(),
                    suppressAnnouncement: activeSheet != nil
                )
                : feedback.finishAutoRefresh(
                    token: token,
                    previous: previous,
                    latest: latest,
                    isPicking: picking,
                    confirmation: confirmation
                )
            if effect.applied {
                status = latestStatus
                deletionGuard.refresh()
                apply(effect)
                if manual, let followUpToken = feedback.beginCoalescedAutoRefreshIfNeeded() {
                    runReconcile(token: followUpToken, manual: false)
                }
            }
        }
    }

    private func commitConfirmation(_ review: InstagramPresetConfirmation) {
        let closingModal = confirmation != nil
        confirmation = nil
        switch feedback.evaluateConfirmationCommit(
            confirmationID: review.id,
            modalClosing: closingModal,
            modalPresented: isModalPresented
        ) {
        case .ignore:
            return
        case let .interruptedByManualCheck(delivery):
            deliver(delivery)
            return
        case .proceed:
            break
        }
        let latest = pollStatus()
        guard review.canCommit(against: latest, currentBoundary: FlintInstagram.boundary()) else {
            _ = feedback.recordReviewInterruption()
            deliver(
                feedback.scheduleNoticeFocus(
                    .interrupted(.review),
                    deferUntilModalDismissed: closingModal || isModalPresented
                )
            )
            return
        }
        let kind: InstagramPresetFeedbackState.MutationKind = review.operation.isEnabling ? .enable : .disable
        guard let token = feedback.beginMutation(kind) else { return }
        Task {
            let success: Bool
            switch review.operation {
            case .enable:
                guard let selectionData = review.selection else {
                    announce(feedback.finishMutation(token: token, kind: .enable, succeeded: false))
                    return
                }
                let expected: FlintInstagramEnableExpectation
                if let expectedID = review.expected.id {
                    guard review.expected.disabled else {
                        announce(feedback.finishMutation(token: token, kind: .enable, succeeded: false))
                        return
                    }
                    expected = .disabledPreset(id: expectedID)
                } else {
                    expected = .absent
                }
                let end = review.end
                success = await Task.detached(priority: .userInitiated) {
                    guard let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: selectionData) else {
                        return false
                    }
                    return FlintInstagram.enable(selection, confirmedEnd: end, expected: expected)
                }.value
            case let .disable(targetID):
                let end = review.end
                success = await Task.detached(priority: .userInitiated) {
                    FlintInstagram.disable(id: targetID, confirmedEnd: end) == .disabledOnly
                }.value
            }
            status = FlintInstagram.status()
            deletionGuard.refresh()
            announce(feedback.finishMutation(token: token, kind: kind, succeeded: success))
        }
    }

    private func deletePreset(id: UUID) {
        guard let token = feedback.beginMutation(.delete) else { return }
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                FlintInstagram.delete(id: id)
            }.value
            status = FlintInstagram.status()
            deletionGuard.refresh()
            if case let .deletionBlocked(blockers, nextOpportunity, hasOpenEnded) = outcome {
                deletionGuard.applyBlocked(
                    blockers: blockers,
                    nextOpportunity: nextOpportunity,
                    hasOpenEnded: hasOpenEnded
                )
            }
            let effect = feedback.finishDelete(token: token, outcome: outcome)
            if effect.opensDeletionGuard {
                activeSheet = .deletionGuard
            }
            announce(effect.announcement)
        }
    }
}

struct InstagramPresetCheckRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let feedback: InstagramPresetFeedbackState.CheckFeedback
    let checkAgain: () -> Void

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))

        layout {
            Button {
                checkAgain()
            } label: {
                Text("Check again")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44)
            .disabled(feedback.isChecking)
            .accessibilityHint("Refreshes the preset status without retrying a previous change.")
            .accessibilityIdentifier("instagram.checkAgain")

            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }

            if feedback.isVisible {
                HStack(spacing: 6) {
                    if feedback.isChecking {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    } else if let symbol = feedback.symbolName {
                        Image(systemName: symbol)
                            .font(.footnote)
                            .foregroundStyle(feedback.isWarning ? FlintBrand.emberText : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    if let label = feedback.inlineText {
                        Text(label)
                            .font(.footnote)
                            .foregroundStyle(feedback.isWarning ? FlintBrand.emberText : Color.secondary)
                            .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("instagram.checkAgain.status")
            }
        }
    }
}
