import SwiftUI
import FamilyControls
import FlintCore

@MainActor
final class LimitsViewModel: RuleReadSource {
    @Published private(set) var readFailed = false
    @Published private(set) var limits: [FlintLimitRule] = []
    @Published private(set) var health = FlintArmingHealth()
    @Published private(set) var observation: FlintProtectionObservation?
    @Published private(set) var recovery: RuleRecoveryStatus?
    private var statusRequest = UUID()
    private let injectedController: FlintLimitsController?
    private let loadPassStatus: @MainActor () async -> Result<FlintEmergencyPassStatus, FlintEmergencyPassError>
    private let now: () -> Date
    // Resolve live storage again on retry if the shared container was missing at launch.
    private var controller: FlintLimitsController { injectedController ?? FlintLimitsController() }

    init(
        controller: FlintLimitsController? = nil,
        loadPassStatus: @escaping @MainActor () async -> Result<FlintEmergencyPassStatus, FlintEmergencyPassError> = {
            await FlintEmergencyPassController.displayStatus()
        },
        now: @escaping () -> Date = Date.init
    ) {
        injectedController = controller
        self.loadPassStatus = loadPassStatus
        self.now = now
        refresh()
    }

    var effectiveRecovery: RuleRecoveryStatus? {
        RuleRecoveryStatus.resolved(recovery, at: now())
    }

    func refresh() {
        let saved = controller.limitsIfAvailable()
        readFailed = saved == nil
        limits = saved ?? []
        health = FlintGroupStore()?.loadArmingHealth() ?? FlintArmingHealth()
        observation = FlintProtectionObservation.load()
        let id = UUID()
        statusRequest = id
        recovery = nil
        Task { [weak self] in
            guard let self else { return }
            let result = await self.loadPassStatus()
            guard self.statusRequest == id else { return }
            self.recovery = RuleRecoveryStatus(try? result.get(), now: self.now())
        }
    }
    func save(_ limit: FlintLimitRule, confirmation: FlintRuleConfirmation? = nil, creating: Bool = false) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.upsert(limit, confirmation: confirmation, creating: creating, origin: .interactive); refresh(); return result
    }
    func delete(_ limit: FlintLimitRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.delete(limit.id, revision: limit.protection?.revision ?? 0, confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func toggle(_ limit: FlintLimitRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.setEnabled(limit.id, !limit.enabled, revision: limit.protection?.revision ?? 0,
            confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func cancel(_ id: String, confirmation: FlintRuleConfirmation?) { controller.cancelPendingChange(id, confirmation: confirmation) }
    func cancelQueued(_ rule: FlintLimitRule, expected: FlintRuleProtection) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.cancelQueuedChange(rule.id, expected: expected); refresh(); return result
    }
    func commitPendingEditDelays() {
        guard !readFailed else { return }
        _ = controller.commitPendingEditDelays()
        refresh()
    }
}

/// Daily time limits: per-selection daily minute budgets, distinct from recurring cooldowns and open caps.
struct LimitsView: View {
    var destination: DailyLimitDestination = .list
    @State private var didOpenDestination = false
    @StateObject private var vm = LimitsViewModel()
    @StateObject private var flow = RuleMutationFlow()
    @State private var showAdd = false
    @State private var editing: FlintLimitRule?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RuleListHeader(title: "App limits", addLabel: "New time limit", isAvailable: !vm.readFailed) {
                    showAdd = true
                }
                if !vm.readFailed {
                    RuleRecoveryBanner(recovery: vm.effectiveRecovery, retry: vm.refresh)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Daily minute budgets")
                        .flintEyebrow(FlintBrand.mist)
                        .padding(.horizontal, 4)
                        .accessibilityAddTraits(.isHeader)

                    if vm.readFailed {
                        RuleReadFailureCard(list: .timeLimits, retry: refreshAndOpen)
                    } else if vm.limits.isEmpty {
                        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                            Text("No time limits yet")
                                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                                .foregroundStyle(FlintBrand.bone)
                            Text("Choose how many minutes to spend in an app, category or website each day.")
                                .flintSecondary(14)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Add a time limit") { showAdd = true }
                                .buttonStyle(EmberButtonStyle(height: 48))
                                .padding(.top, 10)
                        }
                    } else {
                        VStack(spacing: 12) {
                            ForEach(vm.limits) { limit in row(limit) }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Other limit types")
                        .flintEyebrow(FlintBrand.mist)
                        .padding(.horizontal, 4)
                        .accessibilityAddTraits(.isHeader)

                    VStack(spacing: 0) {
                        NavigationLink { UsageCooldownsView() } label: {
                            FlintRow(
                                title: "Usage cooldowns",
                                subtitle: "Use an app for a set time, then block it until the next cycle",
                                chevron: true
                            )
                        }
                        .buttonStyle(.plain)

                        NavigationLink { OpenLimitsView() } label: {
                            FlintRow(
                                title: "Open limits",
                                subtitle: "Cap opens per day instead of minutes",
                                chevron: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))

                    Text("Daily limits reset at midnight in the rule’s saved time zone. Other blocks can still apply.")
                        .font(FlintFont.text(12, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.stone)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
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
            LimitEditor(limit: nil) { vm.save($0, confirmation: $1, creating: true) }
                .modifier(RuleEditorReadGuard(vm: vm, list: .timeLimits, retry: vm.refresh))
        }
        .sheet(item: $editing) { limit in
            LimitEditor(limit: limit, onDelete: { vm.delete(limit, confirmation: $0) }) { vm.save($0, confirmation: $1) }
                .modifier(RuleEditorReadGuard(vm: vm, list: .timeLimits, retry: vm.refresh))
        }
        .ruleMutationFlow(flow)
        .task(id: vm.effectiveRecovery?.deadline) {
            guard let deadline = vm.effectiveRecovery?.deadline else { return }
            try? await Task.sleep(nanoseconds: UInt64(max(0.1, min(86_400, deadline.timeIntervalSinceNow)) * 1e9))
            if !Task.isCancelled { vm.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in vm.refresh() }
        .onAppear { refreshAndOpen() }
        .onChange(of: scenePhase) { if $0 == .active { refreshAndOpen() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in refreshAndOpen() }
    }

    private func refreshAndOpen() {
        vm.refresh()
        guard !didOpenDestination,
              let route = destination.resolve(in: vm.readFailed ? nil : vm.limits) else { return }
        didOpenDestination = true
        switch route {
        case .list: break
        case .create: showAdd = true
        case let .edit(id): editing = vm.limits.first { $0.id == id }
        }
    }

    static func subtitleAccessibilityLabel(breakLevel: BreakLevel) -> String {
        "Resets daily, \(breakLevel.rawValue.capitalized)"
    }

    static func rowAccessibilityLabel(
        name: String,
        thresholdMinutes: Int,
        breakLevel: BreakLevel,
        requiresTierReview: Bool,
        statusCaption: String?
    ) -> String {
        let unit = thresholdMinutes == 1 ? "minute" : "minutes"
        var parts = [
            name,
            "\(thresholdMinutes) \(unit) per day",
            "Resets daily",
            breakLevel.rawValue.capitalized,
        ]
        if requiresTierReview {
            parts.append("Review migrated tier")
        }
        if let statusCaption, !statusCaption.isEmpty {
            parts.append(statusCaption)
        }
        return parts.joined(separator: ", ")
    }

    private func row(_ limit: FlintLimitRule) -> some View {
        let active = limit.enabled
        let displayName = FlintDisplayText.trimmedName(limit.name, fallback: "Daily limit")
        let total = limit.selection.applicationTokens.count + limit.selection.categoryTokens.count + limit.selection.webDomainTokens.count
        let statusCaption: String? = active
            ? RuleRecoveryStatus.caption(FlintRuleProtectionStatus.status(
                enabled: limit.enabled,
                activityName: limit.activityName,
                domain: "limits",
                health: vm.health,
                observation: vm.observation,
                authorized: AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime
            ), during: vm.effectiveRecovery)
            : nil

        let editButton = Button { editing = limit } label: {
            VStack(alignment: .leading, spacing: 6) {
                DailyLimitHeading(name: displayName, budget: "\(limit.thresholdMinutes) min/day", enabled: active)
                Text("Resets daily · \(limit.breakLevel.rawValue.capitalized)")
                    .font(FlintFont.text(13, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Self.subtitleAccessibilityLabel(breakLevel: limit.breakLevel))
                if limit.protection?.requiresTierReview == true {
                    Text("Review migrated tier")
                        .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let statusCaption {
                    Text(statusCaption)
                        .font(FlintFont.text(12, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.stone)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.rowAccessibilityLabel(
            name: displayName,
            thresholdMinutes: limit.thresholdMinutes,
            breakLevel: limit.breakLevel,
            requiresTierReview: limit.protection?.requiresTierReview == true,
            statusCaption: statusCaption
        ))
        .accessibilityHint("Opens time limit editor")

        let toggleControl = Toggle(
            "\(displayName) daily limit",
            isOn: Binding(get: { limit.enabled }, set: { _ in
                flow.run(scope: limit.name, operation: { vm.toggle(limit, confirmation: $0) },
                         cancel: { vm.cancel(limit.id, confirmation: $0) })
            })
        )
        .toggleStyle(EmberToggleStyle(showsLabel: false))
        .fixedSize()

        return VStack(alignment: .leading, spacing: 10) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    editButton
                    HStack {
                        Text(active ? "Enabled" : "Off")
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
            if total > 0 {
                FlintAppIconStack(
                    targets: limit.selection.flintPickedTargets,
                    size: 28,
                    border: FlintBrand.card,
                    limit: 6,
                    totalCount: total
                )
            }
            if let protection = limit.protection,
               protection.queuedChange != nil || protection.pendingEditDelay != nil {
                QueuedRuleChangeView(
                    protection: protection,
                    ruleName: limit.name,
                    onCommitDelete: protection.pendingEditDelay?.status == .readyForHostDelete
                        ? { vm.commitPendingEditDelays() } : nil
                ) {
                    flow.run(scope: limit.name, operation: { _ in vm.cancelQueued(limit, expected: protection) })
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }
}

/// App limit editor: selection, daily minute allowance dial, and strictness tier.
struct LimitEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private let existingID: String?
    private let existingEnabled: Bool
    private let original: FlintLimitRule?
    private let onSave: (FlintLimitRule, FlintRuleConfirmation?) -> FlintRuleMutationResult
    private let onDelete: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)?
    @StateObject private var flow = RuleMutationFlow()

    @State private var name: String
    @State private var minutes: Int
    @State private var breakLevel: BreakLevel
    @State private var selection: FamilyActivitySelection
    @State private var showPicker = false
    @StateObject private var deletionGuard = RuleDeletionGuardMonitor()
    @State private var showDeletionGuardSheet = false
    @Environment(\.scenePhase) private var scenePhase

    init(limit: FlintLimitRule?, initialSelection: FamilyActivitySelection? = nil,
         onDelete: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)? = nil,
         onSave: @escaping (FlintLimitRule, FlintRuleConfirmation?) -> FlintRuleMutationResult) {
        self.existingID = limit?.id
        self.existingEnabled = limit?.enabled ?? true
        self.original = limit
        self.onSave = onSave
        self.onDelete = limit == nil ? nil : onDelete
        _name = State(initialValue: limit?.name ?? "")
        _minutes = State(initialValue: limit?.thresholdMinutes ?? 30)
        _breakLevel = State(initialValue: limit?.breakLevel ?? .easy)
        _selection = State(initialValue: limit?.selection ?? initialSelection ?? FamilyActivitySelection())
    }

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            VStack(spacing: 0) {
                FlintEditorHeader(
                    title: "App limit",
                    canSave: selectionIssue == nil,
                    disabledHint: selectionIssue?.message,
                    onCancel: { dismiss() },
                    onSave: { save() }
                )
                .padding(.top, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        Button { showPicker = true } label: {
                            let textBlock = VStack(alignment: .leading, spacing: 2) {
                                Text(selectionCount == 0 ? "Choose apps and sites" : FlintDisplayText.itemCount(selectionCount))
                                    .font(FlintFont.text(17, weight: .bold, relativeTo: .headline))
                                    .foregroundStyle(FlintBrand.bone)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(selectionCount == 0 ? "Apple’s picker" : "Tap to change")
                                    .font(FlintFont.text(12))
                                    .foregroundStyle(FlintBrand.mist)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Group {
                                if typeSize.isAccessibilitySize {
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
                                        textBlock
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
                                        textBlock
                                        Spacer(minLength: 8)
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
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Opens Apple’s picker")
                        .padding(.top, 16)

                        PickerFreezeTip()
                            .padding(.horizontal, 4)
                            .padding(.top, 8)

                        SavedRuleGroup(selection: $selection)
                            .padding(.top, 4)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Name").font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist)
                            TextField("", text: $name, prompt: Text("Social").foregroundColor(FlintBrand.faint))
                                .accessibilityLabel("Name")
                                .font(FlintFont.text(24, weight: .bold, relativeTo: .title2))
                                .foregroundStyle(FlintBrand.bone)
                                .frame(minHeight: 44)
                                .overlay(alignment: .bottom) { FlintHairline(opacity: 0.2) }
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 16)

                        if let issue = selectionIssue {
                            Text(issue.message).font(FlintFont.text(13))
                                .foregroundStyle(FlintBrand.danger)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }

                        FlintCard {
                            RuleCountControl(title: "Daily allowance", value: $minutes, range: 5...480, step: 5)
                            FlintHairline().padding(.vertical, 8)
                            DailyBudgetPreview(minutes: minutes, timeZoneID: original?.protection?.timeZoneID)
                        }
                        .padding(.top, 16)

                        if let original, original.selection == selection {
                            RuleCompanion(source: .dailyLimit(original)).padding(.top, 16)
                        }

                        Text("When time runs out")
                            .font(FlintFont.text(14, weight: .semibold))
                            .foregroundStyle(FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                            .padding(.top, 20)
                            .accessibilityAddTraits(.isHeader)
                        FlintSegmented(options: [(BreakLevel.easy, "Easy"), (.harder, "Harder"), (.hardcore, "Hardcore")],
                                       selection: $breakLevel)
                            .padding(.top, 10)

                        if let onDelete, let existingID {
                            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? (original?.name ?? "Limit") : name
                            RuleDeletionActionRow(
                                presentation: deletionGuard.presentation(
                                    itemName: displayName,
                                    itemType: "limit",
                                    stableID: existingID
                                )
                            ) {
                                if deletionGuard.status == .allowed {
                                    flow.run(scope: displayName, operation: onDelete,
                                        cancel: { ticket in FlintLimitsController().cancelPendingChange(existingID, confirmation: ticket) },
                                        onSaved: { dismiss() })
                                } else {
                                    showDeletionGuardSheet = true
                                }
                            }
                            .padding(.top, 24)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 32)
                }
            }
            .padding(.horizontal, 20)
        }
        .familyActivityPicker(isPresented: $showPicker, selection: $selection)
        .sheet(isPresented: $showDeletionGuardSheet) {
            if let existingID {
                let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (original?.name ?? "Limit") : name
                RuleDeletionGuardSheet(
                    presentation: deletionGuard.presentation(
                        itemName: displayName,
                        itemType: "limit",
                        stableID: existingID
                    ),
                    onCheckAgain: { deletionGuard.refresh() },
                    onOpenEmergencyPass: { dismiss() },
                    onDismiss: { showDeletionGuardSheet = false }
                )
            }
        }
        .ruleMutationFlow(flow)
        .onAppear { deletionGuard.refresh() }
        .onChange(of: scenePhase) { if $0 == .active { deletionGuard.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in deletionGuard.refresh() }
        .onChange(of: deletionGuard.status) { status in
            if showDeletionGuardSheet && status == .allowed { showDeletionGuardSheet = false }
        }
        .onChange(of: selectionIssue) { issue in
            if let issue {
                UIAccessibility.post(notification: .announcement, argument: issue.message)
            }
        }
    }

    private var selectionCount: Int {
        selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
    }

    private func save() {
        guard selectionIssue == nil else { return }
        let limit = FlintLimitRule(
            id: existingID ?? String(UUID().uuidString.prefix(8)),
            name: name.isEmpty ? "Limit" : name,
            thresholdMinutes: minutes,
            selection: selection,
            breakLevel: breakLevel,
            enabled: existingEnabled, protection: original?.protection ?? .init()
        )
        flow.run(scope: limit.name, operation: { onSave(limit, $0) },
            cancel: { ticket in if let existingID { FlintLimitsController().cancelPendingChange(existingID, confirmation: ticket) } },
            onSaved: { dismiss() })
    }

    private var selectionIssue: FlintSelectionIssue? {
        FlintSelectionValidation.issue(for: selection)
    }
}
