import SwiftUI
import FamilyControls
import FlintCore
import UIKit

@MainActor
final class UsageCooldownsViewModel: RuleReadSource {
    struct CheckAgainOutcome: Equatable {
        let completedAt: Date
        let readFailed: Bool
        let errorMessage: String?
        let rules: [FlintUsageCooldownRule]
        let statuses: [String: FlintUsageCooldownRuleStatus]
        let capacity: FlintUsageCooldownRegistration.CapacityReport?
    }

    @Published private(set) var readFailed = false
    @Published private(set) var rules: [FlintUsageCooldownRule] = []
    @Published private(set) var statuses: [String: FlintUsageCooldownRuleStatus] = [:]
    @Published private(set) var capacity: FlintUsageCooldownRegistration.CapacityReport?
    @Published var errorMessage: String?
    @Published var busy = false

    private let controller: FlintUsageCooldownController
    private let reconcileAction: @Sendable () -> Void
    private var checkAgainTask: Task<Void, Never>?
    private var checkAgainToken: UUID?

    init(
        controller: FlintUsageCooldownController = FlintUsageCooldownController(),
        reconcileAction: @escaping @Sendable () -> Void = { _ = FlintUsageCooldownController().reconcile() }
    ) {
        self.controller = controller
        self.reconcileAction = reconcileAction
        refresh()
    }

    func refresh(at now: Date = Date()) {
        guard let loaded = controller.rulesIfAvailable() else {
            readFailed = true
            rules = []
            statuses = [:]
            capacity = nil
            return
        }
        readFailed = false
        rules = loaded
        let list = controller.statuses(for: loaded, at: now)
        statuses = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        capacity = controller.capacityReport()
    }

    func cancelCheckAgain() {
        checkAgainToken = nil
        checkAgainTask?.cancel()
        checkAgainTask = nil
        busy = false
    }

    func checkAgain(onFinished: (@MainActor (CheckAgainOutcome) -> Void)? = nil) {
        guard !busy else { return }
        errorMessage = nil
        if readFailed {
            let checkedAt = Date()
            refresh(at: checkedAt)
            if readFailed {
                onFinished?(
                    CheckAgainOutcome(
                        completedAt: checkedAt,
                        readFailed: true,
                        errorMessage: nil,
                        rules: rules,
                        statuses: statuses,
                        capacity: capacity
                    )
                )
                return
            }
        }
        busy = true
        let token = UUID()
        checkAgainToken = token
        let reconcileAction = self.reconcileAction
        checkAgainTask = Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                reconcileAction()
            }.value
            guard let self else { return }
            guard !Task.isCancelled, self.checkAgainToken == token else { return }
            let completedAt = Date()
            self.refresh(at: completedAt)
            self.busy = false
            self.checkAgainTask = nil
            self.checkAgainToken = nil
            onFinished?(
                CheckAgainOutcome(
                    completedAt: completedAt,
                    readFailed: self.readFailed,
                    errorMessage: nil,
                    rules: self.rules,
                    statuses: self.statuses,
                    capacity: self.capacity
                )
            )
        }
    }

    struct PendingEditDelayConfirmation: Identifiable {
        let id = UUID()
        let ruleName: String
        let duration: TimeInterval
        let action: FlintQueuedRuleChange.Action
        let commit: () -> Bool
    }

    @Published var pendingEditDelayConfirmation: PendingEditDelayConfirmation?

    func save(
        existingID: String?,
        name: String,
        selection: FamilyActivitySelection,
        usageMinutes: Int,
        cooldownMinutes: Int,
        confirmedEditDelay: Bool = false,
        presentConfirmationOnList: Bool = true
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        guard !readFailed else { return .failure(.stateUnavailable) }
        let result: Result<FlintUsageCooldownRule, FlintUsageCooldownError>
        if let existingID {
            result = controller.updateRule(
                id: existingID,
                name: name,
                selection: selection,
                usageMinutes: usageMinutes,
                cooldownMinutes: cooldownMinutes,
                origin: .interactive,
                confirmed: confirmedEditDelay
            )
        } else {
            result = controller.addRule(
                name: name,
                selection: selection,
                usageMinutes: usageMinutes,
                cooldownMinutes: cooldownMinutes
            )
        }
        refresh()
        if case let .failure(.editDelayRequired(duration, action)) = result, let existingID {
            errorMessage = nil
            if presentConfirmationOnList {
                pendingEditDelayConfirmation = PendingEditDelayConfirmation(
                    ruleName: FlintUsageCooldownRule.normalizedName(name),
                    duration: duration,
                    action: action
                ) { [weak self] in
                    guard let self else { return false }
                    if case .success = self.save(
                        existingID: existingID,
                        name: name,
                        selection: selection,
                        usageMinutes: usageMinutes,
                        cooldownMinutes: cooldownMinutes,
                        confirmedEditDelay: true,
                        presentConfirmationOnList: true
                    ) {
                        return true
                    }
                    return false
                }
            }
        } else if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
        return result
    }

    func setEnabled(_ rule: FlintUsageCooldownRule, enabled: Bool, confirmedEditDelay: Bool = false) {
        guard !readFailed else { return }
        let result = controller.setEnabled(id: rule.id, enabled: enabled, origin: .interactive, confirmed: confirmedEditDelay)
        refresh()
        if case let .failure(.editDelayRequired(duration, action)) = result {
            errorMessage = nil
            pendingEditDelayConfirmation = PendingEditDelayConfirmation(
                ruleName: rule.name,
                duration: duration,
                action: action
            ) { [weak self] in
                guard let self else { return false }
                let confirmedResult = self.controller.setEnabled(
                    id: rule.id, enabled: enabled, origin: .interactive, confirmed: true
                )
                self.refresh()
                if case let .failure(err) = confirmedResult {
                    self.errorMessage = err.localizedDescription
                    return false
                }
                self.errorMessage = nil
                return true
            }
        } else if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
    }

    func delete(
        _ rule: FlintUsageCooldownRule,
        confirmedEditDelay: Bool = false,
        presentConfirmationOnList: Bool = true
    ) -> Result<Void, FlintUsageCooldownError> {
        guard !readFailed else { return .failure(.stateUnavailable) }
        let result = controller.deleteRule(id: rule.id, origin: .interactive, confirmed: confirmedEditDelay)
        refresh()
        if case let .failure(.editDelayRequired(duration, action)) = result {
            errorMessage = nil
            if presentConfirmationOnList {
                pendingEditDelayConfirmation = PendingEditDelayConfirmation(
                    ruleName: rule.name,
                    duration: duration,
                    action: action
                ) { [weak self] in
                    guard let self else { return false }
                    if case .success = self.delete(rule, confirmedEditDelay: true, presentConfirmationOnList: true) {
                        return true
                    }
                    return false
                }
            }
        } else if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
        return result
    }

    @discardableResult
    func queueRemovalAfterCooldown(
        _ rule: FlintUsageCooldownRule,
        confirmedEditDelay: Bool = false,
        presentConfirmationOnList: Bool = true
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        guard !readFailed else { return .failure(.stateUnavailable) }
        let result = controller.queueRemovalAfterCooldown(id: rule.id, origin: .interactive, confirmed: confirmedEditDelay)
        refresh()
        if case let .failure(.editDelayRequired(duration, action)) = result {
            errorMessage = nil
            if presentConfirmationOnList {
                pendingEditDelayConfirmation = PendingEditDelayConfirmation(
                    ruleName: rule.name,
                    duration: duration,
                    action: action
                ) { [weak self] in
                    guard let self else { return false }
                    if case .success = self.queueRemovalAfterCooldown(
                        rule, confirmedEditDelay: true, presentConfirmationOnList: true
                    ) {
                        return true
                    }
                    return false
                }
            }
        } else if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
        return result
    }

    @discardableResult
    func cancelPendingEditDelay(_ rule: FlintUsageCooldownRule) -> Bool {
        guard !readFailed else { return false }
        let result = controller.cancelPendingEditDelay(id: rule.id, origin: .interactive)
        refresh()
        if case let .failure(err) = result {
            errorMessage = err.localizedDescription
            return false
        } else {
            errorMessage = nil
            return true
        }
    }

    func commitMaturedHostDeletes() {
        _ = controller.commitMaturedHostDeletes()
        refresh()
    }
}

/// Generic recurring cumulative-use cooldown rules (e.g. 5m use -> 25m lock, 10m use -> 15m lock).
/// Grouped by exact use/lock timing while keeping every individual rule independent.
struct UsageCooldownsView: View {
    @ObservedObject var auth: AuthorizationModel
    var initialEditingRuleID: String?
    var openAddOnAppear: Bool
    var readRecoveryGate: () -> FlintPassRecoveryGate

    @MainActor
    init(
        auth: AuthorizationModel? = nil,
        initialEditingRuleID: String? = nil,
        openAddOnAppear: Bool = false,
        readRecoveryGate: @escaping () -> FlintPassRecoveryGate = { FlintPassRecoveryGate.read() }
    ) {
        self.auth = auth ?? AuthorizationModel()
        self.initialEditingRuleID = initialEditingRuleID
        self.openAddOnAppear = openAddOnAppear
        self.readRecoveryGate = readRecoveryGate
    }

    @StateObject private var vm = UsageCooldownsViewModel()
    @State private var showAdd = false
    @State private var editing: FlintUsageCooldownRule?
    @State private var didConsumeInitialRoute = false
    @State private var now = Date()
    @State private var recoveryGate: FlintPassRecoveryGate = .enforcing
    @State private var isVisible = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var liveGate: FlintLiveProtectionGate {
        FlintLiveProtectionGate.evaluate(authorized: auth.isApproved, recoveryGate: recoveryGate)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RuleListHeader(title: "Usage cooldowns", addLabel: "New usage cooldown", isAvailable: !vm.readFailed) {
                    showAdd = true
                }

                if let statusSentence = liveGate.statusSentence {
                    let symbol: String = {
                        if case .suspendedRecovery = liveGate { return "shield.slash" }
                        return "exclamationmark.triangle"
                    }()
                    FlintCard(radius: 20, padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)) {
                        Label(statusSentence, systemImage: symbol)
                            .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let error = vm.errorMessage {
                    FlintCard(radius: 20, padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)) {
                        Text(error)
                            .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if vm.readFailed {
                    RuleReadFailureCard(list: .cooldowns) { refreshState() }
                } else if vm.rules.isEmpty {
                    FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        Text("No usage cooldowns yet")
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                        Text("Choose how long you can use an app and how long it stays blocked. The timer starts fresh after each cooldown.")
                            .flintSecondary(14)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Add a usage cooldown") { showAdd = true }
                            .buttonStyle(EmberButtonStyle(height: 48))
                            .padding(.top, 10)
                    }
                } else {
                    let grouped = FlintUsageCooldownTimingGroup.group(vm.rules)
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(grouped) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(group.heading)
                                    .flintEyebrow(FlintBrand.mist)
                                    .padding(.horizontal, 4)
                                    .accessibilityLabel(group.spokenHeading)
                                    .accessibilityAddTraits(.isHeader)

                                VStack(spacing: 12) {
                                    ForEach(group.rules) { rule in
                                        row(rule)
                                    }
                                }
                            }
                        }
                    }
                }

                FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                    if let cap = vm.capacity, !cap.fitsSingleTransition || !cap.fitsCurrentUnion {
                        Label("iOS may not be able to run every timer. Check again before adding another rule.",
                              systemImage: "exclamationmark.triangle")
                            .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 6)
                    }
                    Text("A cooldown ends automatically. You can’t pause or end it early. Other blocks keep their own end times.")
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("If you turned on App deletion protection (Hardcore & strict rules or any timed block), it also applies while a cooldown is locked.")
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                    if !vm.readFailed {
                        RuleEmergencyAccess(refresh: refreshState).padding(.top, 8)
                        Button(vm.busy ? "Checking…" : "Check again") { performManualCheckAgain() }
                            .buttonStyle(GhostButtonStyle(height: 44))
                            .disabled(vm.busy)
                            .padding(.top, 8)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
        .flintTabBarInset()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAdd) {
            UsageCooldownEditor(rule: nil) { name, selection, useMins, cooldownMins, confirmed in
                vm.save(existingID: nil, name: name, selection: selection,
                        usageMinutes: useMins, cooldownMinutes: cooldownMins,
                        confirmedEditDelay: confirmed, presentConfirmationOnList: false)
            }
            .modifier(RuleEditorReadGuard(vm: vm, list: .cooldowns, retry: refreshState))
        }
        .sheet(item: $editing) { rule in
            UsageCooldownEditor(
                rule: rule,
                status: vm.statuses[rule.id],
                liveGate: liveGate,
                onQueueRemoval: { confirmed in
                    vm.queueRemovalAfterCooldown(rule, confirmedEditDelay: confirmed, presentConfirmationOnList: false)
                },
                onDelete: { confirmed in
                    vm.delete(rule, confirmedEditDelay: confirmed, presentConfirmationOnList: false)
                }
            ) { name, selection, useMins, cooldownMins, confirmed in
                vm.save(existingID: rule.id, name: name, selection: selection,
                        usageMinutes: useMins, cooldownMinutes: cooldownMins,
                        confirmedEditDelay: confirmed, presentConfirmationOnList: false)
            }
            .modifier(RuleEditorReadGuard(vm: vm, list: .cooldowns, retry: refreshState))
        }
        .sheet(item: $vm.pendingEditDelayConfirmation) { confirmation in
            UsageCooldownEditDelayConfirmSheet(
                confirmation: confirmation,
                onConfirm: {
                    vm.pendingEditDelayConfirmation = nil
                    if confirmation.commit() {
                        UIAccessibility.post(
                            notification: .announcement,
                            argument: "Edit Delay started for \(confirmation.ruleName). Ready in \(FlintEditDelayFormatting.spokenRemaining(confirmation.duration))."
                        )
                    }
                },
                onCancel: {
                    vm.pendingEditDelayConfirmation = nil
                }
            )
        }
        .onAppear {
            isVisible = true
            refreshState()
        }
        .onDisappear {
            isVisible = false
            vm.cancelCheckAgain()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                refreshState()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
            refreshState()
        }
        .task(id: expiryRefreshDate) {
            guard let target = expiryRefreshDate else { return }
            let delay = max(0.1, target.timeIntervalSinceNow)
            let nanos = UInt64(min(delay, 86_400) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            refreshState()
        }
    }

    private var expiryRefreshDate: Date? {
        FlintExpiryRefreshSchedule.nextRefreshDate(
            now: now,
            recoveryGate: recoveryGate,
            cooldownEnds: FlintUsageCooldownSummary.rawExpiryDates(in: Array(vm.statuses.values))
        )
    }

    private func refreshState() {
        now = Date()
        auth.refresh()
        recoveryGate = readRecoveryGate()
        vm.refresh(at: now)
        guard !didConsumeInitialRoute, !vm.readFailed else { return }
        didConsumeInitialRoute = true
        if let targetID = initialEditingRuleID {
            editing = vm.rules.first { $0.id == targetID }
        } else if openAddOnAppear {
            showAdd = true
        }
    }

    private func performManualCheckAgain() {
        vm.checkAgain { outcome in
            guard isVisible else { return }
            now = outcome.completedAt
            auth.refresh()
            recoveryGate = readRecoveryGate()
            let announcement = UsageCooldownAccessibilityHelpers.checkAgainAnnouncement(
                readFailed: outcome.readFailed,
                errorMessage: outcome.errorMessage,
                liveGate: liveGate,
                rules: outcome.rules,
                statuses: outcome.statuses,
                capacity: outcome.capacity
            )
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
    }

    private func row(_ rule: FlintUsageCooldownRule) -> some View {
        let status = vm.statuses[rule.id]
        let rowState = FlintUsageCooldownRowState.resolve(rule: rule, status: status, liveGate: liveGate)
        let locksToggle = FlintUsageCooldownRowState.locksToggle(rule: rule, status: status)
        let showsDisableAfterCooldown = FlintUsageCooldownRowState.showsDisableAfterCooldown(
            rule: rule,
            status: status,
            liveGate: liveGate
        )
        let queuedForRemoval = rule.removeAfterCooldown || status?.removeAfterCooldown == true
        let liveCooling = rowState.tone == .active
        let selection = (try? JSONDecoder().decode(FamilyActivitySelection.self, from: rule.selectionData))
            ?? FamilyActivitySelection()
        let total = selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Usage cooldown")

        let rowIcon = Group {
            if !selection.flintPickedTargets.isEmpty {
                FlintAppIconStack(
                    targets: selection.flintPickedTargets,
                    size: 36,
                    border: FlintBrand.card,
                    limit: 2,
                    resting: liveCooling,
                    totalCount: total
                )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(liveCooling ? FlintBrand.ember.opacity(0.16) : (rowState.tone == .issue ? FlintBrand.danger.opacity(0.14) : FlintBrand.bone(0.06)))
                    Image(systemName: liveCooling ? "lock.fill" : (rowState.tone == .issue ? "exclamationmark.triangle" : "timer"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(liveCooling ? FlintBrand.emberText : (rowState.tone == .issue ? FlintBrand.danger : FlintBrand.mist))
                }
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            }
        }

        let rowText = VStack(alignment: .leading, spacing: 4) {
            Text(displayName)
                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(rule.enabled ? FlintBrand.bone : FlintBrand.faint)
                .fixedSize(horizontal: false, vertical: true)
            FlintStatusPill(
                text: rowState.badgeText,
                style: liveCooling ? .emberStrong : .quiet
            )
            Text(rowState.detailText)
                .font(FlintFont.text(12, relativeTo: .caption))
                .foregroundStyle(rowState.tone == .issue ? FlintBrand.danger : FlintBrand.stone)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        let editButton = Button { editing = rule } label: {
            Group {
                if UsageCooldownAccessibilityHelpers.stacksIconBesideTextVertically(for: typeSize) {
                    VStack(alignment: .leading, spacing: 10) {
                        rowIcon
                        rowText
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        rowIcon
                        rowText
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FlintVoiceOverCopy.cooldownRow(rawName: rule.name, state: rowState, itemCount: total))
        .accessibilityHint("Opens usage cooldown editor")

        let toggleControl = Toggle(
            "\(displayName) usage cooldown",
            isOn: Binding(
                get: { rule.enabled },
                set: { vm.setEnabled(rule, enabled: $0) }
            )
        )
        .toggleStyle(EmberToggleStyle(showsLabel: false))
        .fixedSize()
        .disabled(locksToggle)
        .accessibilityHint(
            UsageCooldownAccessibilityHelpers.toggleAccessibilityHint(
                locksToggle: locksToggle,
                tone: rowState.tone,
                showsDisableAfterCooldown: showsDisableAfterCooldown,
                queuedForRemoval: queuedForRemoval
            )
        )

        return VStack(alignment: .leading, spacing: 10) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    editButton
                    HStack {
                        Text(rule.enabled ? "Enabled" : "Off")
                            .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.mist)
                            .accessibilityHidden(true)
                        Spacer()
                        toggleControl
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    editButton
                    toggleControl
                }
            }

            if showsDisableAfterCooldown {
                Button("Disable after cooldown ends") {
                    vm.queueRemovalAfterCooldown(rule)
                }
                .buttonStyle(GhostButtonStyle(tint: FlintBrand.mist, height: 44))
            }

            if let pendingDelay = rule.pendingEditDelay {
                PendingEditDelayCard(
                    ruleName: displayName,
                    pending: pendingDelay,
                    activeOccurrenceEnd: status?.cooldownEnd,
                    onCommitDelete: pendingDelay.status == .readyForHostDelete ? {
                        vm.commitMaturedHostDeletes()
                    } : nil,
                    onCancel: {
                        vm.cancelPendingEditDelay(rule)
                    }
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(liveCooling ? FlintBrand.emberText.opacity(0.65) : FlintBrand.border, lineWidth: liveCooling ? 1.5 : 1)
        )
    }
}

private struct UsageCooldownEditDelayConfirmSheet: View {
    let confirmation: UsageCooldownsViewModel.PendingEditDelayConfirmation
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        let durationLabel = FlintEditDelayDuration.label(for: confirmation.duration)
        let adjective = FlintEditDelayDuration.adjectiveLabel(for: confirmation.duration)
        let verb = confirmation.action == .delete ? "delete" : (confirmation.action == .turnOff ? "turn off" : "update")
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    FlintSheetGrabber()
                    Text("Wait \(durationLabel) to \(verb) “\(confirmation.ruleName)”?")
                        .flintTitle(26)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Your rule stays intact until the \(adjective) delay finishes. If you change your mind, you can cancel anytime.")
                        .flintSecondary(15)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 10) {
                        Button("Start \(adjective) delay") {
                            onConfirm()
                        }
                        .buttonStyle(BoneButtonStyle())
                        .accessibilityIdentifier("editDelay.cooldownConfirm.start")

                        Button("Keep rule as is") {
                            onCancel()
                        }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("editDelay.cooldownConfirm.cancel")
                    }
                    .padding(.top, 8)
                }
                .padding(20)
            }
        }
        .presentationDragIndicator(.hidden)
    }
}

struct UsageCooldownEditor: View {
    @Environment(\.dismiss) private var dismiss

    private let existing: FlintUsageCooldownRule?
    private let status: FlintUsageCooldownRuleStatus?
    private let liveGate: FlintLiveProtectionGate
    private let onQueueRemoval: ((Bool) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError>)?
    private let onDelete: ((Bool) -> Result<Void, FlintUsageCooldownError>)?
    private let onSave: (String, FamilyActivitySelection, Int, Int, Bool) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError>

    @State private var name: String
    @State private var cycle: CooldownCycle
    @State private var selection: FamilyActivitySelection
    @State private var showPicker = false
    @State private var errorState = UsageCooldownEditorErrorState()
    @State private var isVisible = false
    @StateObject private var deletionGuard = RuleDeletionGuardMonitor()
    @State private var showDeletionGuardSheet = false
    @State private var pendingDeletionGuardAfterConfirm = false
    @State private var editDelayConfirmation: UsageCooldownsViewModel.PendingEditDelayConfirmation?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        rule: FlintUsageCooldownRule?,
        status: FlintUsageCooldownRuleStatus? = nil,
        liveGate: FlintLiveProtectionGate = .enforcing,
        onQueueRemoval: ((Bool) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError>)? = nil,
        onDelete: ((Bool) -> Result<Void, FlintUsageCooldownError>)? = nil,
        onSave: @escaping (String, FamilyActivitySelection, Int, Int, Bool) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError>
    ) {
        self.existing = rule
        self.status = status
        self.liveGate = liveGate
        self.onQueueRemoval = onQueueRemoval
        self.onDelete = onDelete
        self.onSave = onSave
        _name = State(initialValue: rule?.name ?? "")
        _cycle = State(initialValue: CooldownCycle(usage: rule?.usageMinutes ?? 10, block: rule?.cooldownMinutes ?? 15))
        let decoded = rule.flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0.selectionData) }
        _selection = State(initialValue: decoded ?? FamilyActivitySelection())
    }

    private var editorState: FlintUsageCooldownEditorState {
        FlintUsageCooldownEditorState.resolve(rule: existing, status: status, liveGate: liveGate)
    }

    private var editsLocked: Bool {
        editorState.editsLocked
    }
    private var selectionCount: Int {
        selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
    }

    private var selectionIssue: FlintSelectionIssue? { FlintSelectionValidation.issue(for: selection) }

    private var canSave: Bool { !editsLocked && selectionIssue == nil && cycle.valid }

    private var saveDisabledHint: String? {
        Self.saveDisabledHint(
            editsLocked: editsLocked,
            lockBannerMessage: editorState.banner?.message,
            selectionIssue: selectionIssue,
            cycleValid: cycle.valid
        )
    }

    static func saveDisabledHint(
        editsLocked: Bool,
        lockBannerMessage: String?,
        selectionIssue: FlintSelectionIssue?,
        cycleValid: Bool
    ) -> String? {
        if editsLocked {
            return lockBannerMessage ?? "Edits are locked while this cooldown is active."
        }
        if let selectionIssue {
            return selectionIssue.message
        }
        if !cycleValid {
            return "Choose a valid use and block duration before saving."
        }
        return nil
    }

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            VStack(spacing: 0) {
                FlintEditorHeader(
                    title: existing == nil ? "New cooldown" : "Usage cooldown",
                    canSave: canSave,
                    disabledHint: saveDisabledHint,
                    onCancel: { dismiss() },
                    onSave: { save() }
                )
                .padding(.top, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        if let banner = editorState.banner {
                            if banner.style == .active {
                                FlintEmberCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                                    editorBannerContent(banner)
                                }
                            } else {
                                FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                                    editorBannerContent(banner)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            pickerButton
                            if !editsLocked {
                                PickerFreezeTip()
                                    .padding(.horizontal, 4)
                            }
                        }

                        if !editsLocked {
                            SavedRuleGroup(selection: $selection)
                            if let selectionIssue, selectionCount > 0 {
                                Text(selectionIssue.message)
                                    .font(FlintFont.text(14))
                                    .foregroundStyle(FlintBrand.danger)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Name").font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist)
                            TextField("", text: $name, prompt: Text("Rule name").foregroundColor(FlintBrand.faint))
                                .accessibilityLabel("Name")
                                .font(FlintFont.text(22, weight: .bold, relativeTo: .title2))
                                .foregroundStyle(FlintBrand.bone)
                                .frame(minHeight: 44)
                                .overlay(alignment: .bottom) { FlintHairline(opacity: 0.2) }
                                .disabled(editsLocked)
                        }
                        .padding(.horizontal, 4)

                        if existing == nil && !editsLocked {
                            CooldownChoices(cycle: $cycle)
                        }

                        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                            RuleCountControl(title: "Use for", value: $cycle.usage, range: CooldownCycle.usageRange)
                            FlintHairline().padding(.vertical, 6)
                            RuleCountControl(title: "Block for", value: $cycle.block, range: CooldownCycle.blockRange)
                        }
                        .disabled(editsLocked)

                        Text("Time adds up across visits. All apps and sites in this rule share one timer. For separate timers, create a rule for each app.")
                            .flintSecondary(14)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Once a cooldown starts, there are no breaks or early stops. The timer resets when the block ends.")
                            .flintSecondary(14)
                            .fixedSize(horizontal: false, vertical: true)

                        if let errorMessage = errorState.errorMessage {
                            Text(errorMessage)
                                .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                                .foregroundStyle(FlintBrand.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if let onDelete, let existing {
                            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? existing.name : name
                            RuleDeletionActionRow(
                                presentation: deletionGuard.presentation(
                                    itemName: displayName,
                                    itemType: "cooldown",
                                    stableID: existing.id
                                )
                            ) {
                                if deletionGuard.status == .allowed {
                                    switch onDelete(false) {
                                    case .success:
                                        errorState.clear()
                                        dismiss()
                                    case let .failure(.editDelayRequired(duration, action)):
                                        errorState.clear()
                                        pendingDeletionGuardAfterConfirm = false
                                        editDelayConfirmation = .init(
                                            ruleName: displayName,
                                            duration: duration,
                                            action: action
                                        ) {
                                            switch onDelete(true) {
                                            case .success:
                                                errorState.clear()
                                                dismiss()
                                                return true
                                            case let .failure(.deletionBlocked(blockers, nextOpportunity, hasOpenEnded)):
                                                errorState.clear()
                                                deletionGuard.applyBlocked(
                                                    blockers: blockers,
                                                    nextOpportunity: nextOpportunity,
                                                    hasOpenEnded: hasOpenEnded
                                                )
                                                pendingDeletionGuardAfterConfirm = true
                                                return false
                                            case let .failure(err):
                                                reportError(err.localizedDescription)
                                                return false
                                            }
                                        }
                                    case let .failure(.deletionBlocked(blockers, nextOpportunity, hasOpenEnded)):
                                        errorState.clear()
                                        deletionGuard.applyBlocked(
                                            blockers: blockers,
                                            nextOpportunity: nextOpportunity,
                                            hasOpenEnded: hasOpenEnded
                                        )
                                        showDeletionGuardSheet = true
                                    case let .failure(err):
                                        reportError(err.localizedDescription)
                                    }
                                } else {
                                    showDeletionGuardSheet = true
                                }
                            }
                            .padding(.top, 8)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                }
            }
        }
        .familyActivityPicker(isPresented: $showPicker, selection: $selection)
        .sheet(isPresented: $showDeletionGuardSheet) {
            if let existing {
                let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? existing.name : name
                RuleDeletionGuardSheet(
                    presentation: deletionGuard.presentation(
                        itemName: displayName,
                        itemType: "cooldown",
                        stableID: existing.id
                    ),
                    onCheckAgain: { deletionGuard.refresh() },
                    onOpenEmergencyPass: { dismiss() },
                    onDismiss: { showDeletionGuardSheet = false }
                )
            }
        }
        .sheet(
            item: $editDelayConfirmation,
            onDismiss: {
                if pendingDeletionGuardAfterConfirm {
                    pendingDeletionGuardAfterConfirm = false
                    showDeletionGuardSheet = true
                }
            }
        ) { confirmation in
            UsageCooldownEditDelayConfirmSheet(
                confirmation: confirmation,
                onConfirm: {
                    editDelayConfirmation = nil
                    if confirmation.commit() {
                        UIAccessibility.post(
                            notification: .announcement,
                            argument: "Edit Delay started for \(confirmation.ruleName). Ready in \(FlintEditDelayFormatting.spokenRemaining(confirmation.duration))."
                        )
                    }
                },
                onCancel: {
                    editDelayConfirmation = nil
                }
            )
        }
        .onAppear {
            isVisible = true
            deletionGuard.refresh()
        }
        .onDisappear {
            isVisible = false
        }
        .onChange(of: scenePhase) { if $0 == .active { deletionGuard.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in deletionGuard.refresh() }
        .onChange(of: deletionGuard.status) { status in
            if showDeletionGuardSheet && status == .allowed { showDeletionGuardSheet = false }
        }
    }

    private var pickerButton: some View {
        let pickerText = VStack(alignment: .leading, spacing: 2) {
            Text(selectionCount == 0 ? "Choose apps and sites" : FlintDisplayText.itemCount(selectionCount))
                .font(FlintFont.text(17, weight: .bold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
            Text(selectionCount == 0 ? "Apple’s picker" : "Tap to change")
                .font(FlintFont.text(13, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        return Button { showPicker = true } label: {
            Group {
                if UsageCooldownAccessibilityHelpers.stacksIconBesideTextVertically(for: typeSize) {
                    VStack(alignment: .leading, spacing: 10) {
                        if selectionCount > 0 {
                            FlintAppIconStack(
                                targets: selection.flintPickedTargets,
                                size: 40,
                                border: FlintBrand.card,
                                limit: 3,
                                totalCount: selectionCount
                            )
                        }
                        HStack(alignment: .center, spacing: 8) {
                            pickerText
                            FlintChevron()
                        }
                    }
                } else {
                    HStack(spacing: 12) {
                        if selectionCount > 0 {
                            FlintAppIconStack(
                                targets: selection.flintPickedTargets,
                                size: 40,
                                border: FlintBrand.card,
                                limit: 3,
                                totalCount: selectionCount
                            )
                        }
                        pickerText
                        FlintChevron()
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(editsLocked)
        .accessibilityElement(children: .combine)
        .accessibilityHint(UsageCooldownAccessibilityHelpers.pickerAccessibilityHint(editsLocked: editsLocked))
    }

    @ViewBuilder
    private func editorBannerContent(_ banner: FlintUsageCooldownEditorState.Banner) -> some View {
        Text(banner.title)
            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
            .foregroundStyle(banner.style == .issue ? FlintBrand.danger : FlintBrand.emberText)
        Text(banner.message)
            .flintSecondary(13)
            .fixedSize(horizontal: false, vertical: true)
        if let onQueueRemoval, let existing, banner.showsDisableAfterCooldown {
            Button("Disable after cooldown ends") {
                switch onQueueRemoval(false) {
                case .success:
                    errorState.clear()
                    dismiss()
                case let .failure(.editDelayRequired(duration, action)):
                    errorState.clear()
                    editDelayConfirmation = .init(
                        ruleName: existing.name,
                        duration: duration,
                        action: action
                    ) {
                        switch onQueueRemoval(true) {
                        case .success:
                            errorState.clear()
                            dismiss()
                            return true
                        case let .failure(err):
                            reportError(err.localizedDescription)
                            return false
                        }
                    }
                case let .failure(err):
                    reportError(err.localizedDescription)
                }
            }
            .buttonStyle(GhostButtonStyle(height: 44))
            .padding(.top, 4)
        }
    }

    private func reportError(_ rawMessage: String) {
        guard let event = errorState.recordError(rawMessage, isVisible: isVisible) else { return }
        UIAccessibility.post(notification: .announcement, argument: event.message)
    }

    private func save() {
        guard canSave else { return }
        switch onSave(name, selection, cycle.usage, cycle.block, false) {
        case .success:
            errorState.clear()
            dismiss()
        case let .failure(.editDelayRequired(duration, action)):
            errorState.clear()
            let displayName = FlintUsageCooldownRule.normalizedName(name)
            editDelayConfirmation = .init(
                ruleName: displayName,
                duration: duration,
                action: action
            ) {
                switch onSave(name, selection, cycle.usage, cycle.block, true) {
                case .success:
                    errorState.clear()
                    dismiss()
                    return true
                case let .failure(err):
                    reportError(err.localizedDescription)
                    return false
                }
            }
        case let .failure(err):
            reportError(err.localizedDescription)
        }
    }
}

/// Tracks editor validation/save/delete error state with a monotonic event nonce so repeated
/// identical failures always produce a fresh VoiceOver announcement while visible.
struct UsageCooldownEditorErrorState: Equatable {
    struct Event: Equatable {
        let nonce: UInt64
        let message: String
    }

    private(set) var errorMessage: String?
    private(set) var lastEvent: Event?
    private var nextNonce: UInt64 = 0

    @discardableResult
    mutating func recordError(_ rawMessage: String?, isVisible: Bool = true) -> Event? {
        errorMessage = rawMessage
        guard isVisible,
              let announcement = UsageCooldownAccessibilityHelpers.editorErrorAnnouncement(rawMessage) else {
            return nil
        }
        nextNonce &+= 1
        let event = Event(nonce: nextNonce, message: announcement)
        lastEvent = event
        return event
    }

    mutating func clear() {
        errorMessage = nil
    }
}

enum UsageCooldownAccessibilityHelpers {
    static func pickerAccessibilityHint(editsLocked: Bool) -> String {
        editsLocked ? "Edits are locked." : "Opens Apple’s picker"
    }

    static func stacksIconBesideTextVertically(for typeSize: DynamicTypeSize) -> Bool {
        typeSize.isAccessibilitySize
    }

    static func toggleAccessibilityHint(
        locksToggle: Bool,
        tone: FlintUsageCooldownRowState.Tone,
        showsDisableAfterCooldown: Bool,
        queuedForRemoval: Bool = false
    ) -> String {
        guard locksToggle else { return "" }
        let isActivelyCooling = (tone == .active)
        if showsDisableAfterCooldown {
            return isActivelyCooling
                ? "Locked while cooldown is active. Use Disable after cooldown ends below."
                : "Locked while cooldown timer is running. Use Disable after cooldown ends below."
        }
        if queuedForRemoval {
            return isActivelyCooling
                ? "Locked while cooldown is active. Set to disable after cooldown ends."
                : "Locked while a cooldown timer may still be running. Set to disable after cooldown ends."
        }
        return isActivelyCooling
            ? "Locked while cooldown is active."
            : "Locked while a cooldown timer may still be running."
    }

    static func checkAgainAnnouncement(
        readFailed: Bool,
        errorMessage: String?,
        liveGate: FlintLiveProtectionGate,
        rules: [FlintUsageCooldownRule],
        statuses: [String: FlintUsageCooldownRuleStatus],
        capacity: FlintUsageCooldownRegistration.CapacityReport?
    ) -> String {
        if readFailed {
            return "Couldn’t read saved usage cooldowns. Try again."
        }
        if let trimmedError = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedError.isEmpty {
            return trimmedError
        }
        if let statusSentence = liveGate.statusSentence {
            return statusSentence
        }
        let capacityWarning = capacity.map { !$0.fitsSingleTransition || !$0.fitsCurrentUnion } ?? false
        if rules.isEmpty {
            let base = "Checked usage cooldowns. No usage cooldowns set."
            return capacityWarning ? "\(base) iOS may not be able to run every timer." : base
        }

        let states = rules.map { rule in
            (rule: rule, state: FlintUsageCooldownRowState.resolve(
                rule: rule,
                status: statuses[rule.id],
                liveGate: liveGate
            ))
        }
        let issueCount = states.filter { $0.state.tone == .issue }.count
        let coolingCount = states.filter { $0.state.tone == .active }.count
        let enabledCount = states.filter { $0.rule.enabled }.count

        if issueCount > 0 {
            let base = issueCount == 1
                ? "Usage cooldowns checked. 1 cooldown needs attention."
                : "Usage cooldowns checked. \(issueCount) cooldowns need attention."
            return capacityWarning ? "\(base) iOS may not be able to run every timer." : base
        }
        if capacityWarning {
            return "Usage cooldowns checked. iOS may not be able to run every timer."
        }
        if coolingCount > 0 {
            return coolingCount == 1
                ? "Usage cooldowns checked. 1 cooldown is active."
                : "Usage cooldowns checked. \(coolingCount) cooldowns are active."
        }
        if enabledCount > 0 {
            return enabledCount == 1
                ? "Usage cooldowns checked. 1 cooldown is tracking usage."
                : "Usage cooldowns checked. \(enabledCount) cooldowns are tracking usage."
        }
        return "Usage cooldowns checked. All cooldowns are off."
    }

    static func editorErrorAnnouncement(_ message: String?) -> String? {
        guard let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
