import SwiftUI
import FamilyControls
import FlintCore

@MainActor
final class OpenLimitsViewModel: RuleReadSource {
    @Published private(set) var readFailed = false
    @Published private(set) var rules: [FlintOpenLimitRule] = []
    @Published private(set) var health = FlintArmingHealth()
    @Published private(set) var observation: FlintProtectionObservation?
    @Published private(set) var recovery: RuleRecoveryStatus?
    private var statusRequest = UUID()
    private let injectedController: FlintOpenLimitsController?
    private let loadPassStatus: @MainActor () async -> Result<FlintEmergencyPassStatus, FlintEmergencyPassError>
    private let now: () -> Date
    // Resolve live storage again on retry if the shared container was missing at launch.
    private var controller: FlintOpenLimitsController { injectedController ?? FlintOpenLimitsController() }

    init(
        controller: FlintOpenLimitsController? = nil,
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
        let saved = controller.rulesIfAvailable()
        readFailed = saved == nil
        rules = saved ?? []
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
    func save(_ rule: FlintOpenLimitRule, confirmation: FlintRuleConfirmation? = nil, creating: Bool = false) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.upsert(rule, confirmation: confirmation, creating: creating, origin: .interactive); refresh(); return result
    }
    func delete(_ rule: FlintOpenLimitRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.delete(rule.id, revision: rule.protection?.revision ?? 0, confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func toggle(_ rule: FlintOpenLimitRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.setEnabled(rule.id, !rule.enabled, revision: rule.protection?.revision ?? 0,
            confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func cancel(_ id: String, confirmation: FlintRuleConfirmation?) { controller.cancelPendingChange(id, confirmation: confirmation) }
    func cancelQueued(_ rule: FlintOpenLimitRule, expected: FlintRuleProtection) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.cancelQueuedChange(rule.id, expected: expected); refresh(); return result
    }
    func commitPendingEditDelays() {
        guard !readFailed else { return }
        _ = controller.commitPendingEditDelays()
        refresh()
    }
    func delete(_ rules: [FlintOpenLimitRule], confirmation: FlintRuleConfirmation?) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.deleteBatch(rules, confirmation: confirmation, origin: .interactive); refresh(); return result
    }
}

/// Daily open-credit quotas: cap how many 5-minute access credits an app or website can use per day.
struct OpenLimitsView: View {
    @StateObject private var vm = OpenLimitsViewModel()
    @StateObject private var flow = RuleMutationFlow()
    @State private var showAdd = false
    @State private var editing: FlintOpenLimitRule?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RuleListHeader(title: "Open limits", addLabel: "New open limit", isAvailable: !vm.readFailed) {
                    showAdd = true
                }
                if !vm.readFailed {
                    RuleRecoveryBanner(recovery: vm.effectiveRecovery, retry: vm.refresh)
                }

                if vm.readFailed {
                    RuleReadFailureCard(list: .openLimits, retry: vm.refresh)
                } else if vm.rules.isEmpty {
                    FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        Text("No open limits yet")
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                        Text("Choose how many times a day you can open an app or site. It stays blocked between opens.")
                            .flintSecondary(14)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Add an open limit") { showAdd = true }
                            .buttonStyle(EmberButtonStyle(height: 48))
                            .padding(.top, 10)
                    }
                } else {
                    VStack(spacing: 12) {
                        ForEach(vm.rules) { rule in
                            row(rule)
                        }
                    }
                }

                Text("Each open lasts up to 5 minutes or until midnight in the rule’s time zone. Your opens reset then. Other blocks still apply.")
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.stone)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
        .flintTabBarInset()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAdd) {
            OpenLimitEditor(rule: nil) { vm.save($0, confirmation: $1, creating: true) }
                .modifier(RuleEditorReadGuard(vm: vm, list: .openLimits, retry: vm.refresh))
        }
        .sheet(item: $editing) { rule in
            OpenLimitEditor(rule: rule, onDelete: { vm.delete(rule, confirmation: $0) }) { vm.save($0, confirmation: $1) }
                .modifier(RuleEditorReadGuard(vm: vm, list: .openLimits, retry: vm.refresh))
        }
        .ruleMutationFlow(flow)
        .task(id: vm.effectiveRecovery?.deadline) {
            guard let deadline = vm.effectiveRecovery?.deadline else { return }
            try? await Task.sleep(nanoseconds: UInt64(max(0.1, min(86_400, deadline.timeIntervalSinceNow)) * 1e9))
            if !Task.isCancelled { vm.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in vm.refresh() }
        .onAppear { vm.refresh() }
        .onChange(of: scenePhase) { if $0 == .active { vm.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in vm.refresh() }
    }

    static func subtitleText(breakLevel: BreakLevel, timeZoneID: String) -> String {
        let city = FlintTimeZoneFormatting.displayCityName(timeZoneID)
        let reset = city.isEmpty ? "Resets daily" : "Resets daily (\(city))"
        return "\(breakLevel.rawValue.capitalized) · \(reset)"
    }

    static func subtitleAccessibilityLabel(
        breakLevel: BreakLevel,
        timeZoneID: String,
        locale: Locale = .current
    ) -> String {
        let spokenZone = FlintTimeZoneFormatting.spokenName(timeZoneID, locale: locale)
        let reset = spokenZone.isEmpty ? "resets daily" : "resets daily in \(spokenZone)"
        return "\(breakLevel.rawValue.capitalized), \(reset)"
    }

    static func rowAccessibilityLabel(
        name: String,
        opensAllowed: Int,
        breakLevel: BreakLevel,
        timeZoneID: String,
        requiresTierReview: Bool,
        statusCaption: String?,
        locale: Locale = .current
    ) -> String {
        let unit = opensAllowed == 1 ? "open" : "opens"
        let spokenZone = FlintTimeZoneFormatting.spokenName(timeZoneID, locale: locale)
        let reset = spokenZone.isEmpty ? "Resets daily" : "Resets daily in \(spokenZone)"
        var parts = [
            name,
            "\(opensAllowed) \(unit) per day",
            breakLevel.rawValue.capitalized,
            reset,
        ]
        if requiresTierReview {
            parts.append("Review migrated tier")
        }
        if let statusCaption, !statusCaption.isEmpty {
            parts.append(statusCaption)
        }
        return parts.joined(separator: ", ")
    }

    private func row(_ rule: FlintOpenLimitRule) -> some View {
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Open limit")
        let creditLabel = "\(rule.opensAllowed) \(rule.opensAllowed == 1 ? "open" : "opens")/day"
        let timeZoneID = rule.protection?.timeZoneID ?? TimeZone.current.identifier
        let total = FlintTokens.tokenCount(in: rule.selection)
        let statusCaption: String? = rule.enabled
            ? RuleRecoveryStatus.caption(FlintRuleProtectionStatus.status(
                enabled: rule.enabled,
                activityName: rule.activityName,
                domain: "openLimits",
                health: vm.health,
                observation: vm.observation,
                authorized: AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime
            ), during: vm.effectiveRecovery)
            : nil

        let editButton = Button { editing = rule } label: {
            VStack(alignment: .leading, spacing: 6) {
                DailyLimitHeading(name: displayName, budget: creditLabel, enabled: rule.enabled)
                Text(Self.subtitleText(breakLevel: rule.breakLevel, timeZoneID: timeZoneID))
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Self.subtitleAccessibilityLabel(breakLevel: rule.breakLevel, timeZoneID: timeZoneID))
                if rule.protection?.requiresTierReview == true {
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
            opensAllowed: rule.opensAllowed,
            breakLevel: rule.breakLevel,
            timeZoneID: timeZoneID,
            requiresTierReview: rule.protection?.requiresTierReview == true,
            statusCaption: statusCaption
        ))
        .accessibilityHint("Opens open limit editor")

        let toggleControl = Toggle(
            "\(displayName) open limit",
            isOn: Binding(get: { rule.enabled }, set: { _ in
                flow.run(scope: rule.name, operation: { vm.toggle(rule, confirmation: $0) }, cancel: { vm.cancel(rule.id, confirmation: $0) })
            })
        )
        .toggleStyle(EmberToggleStyle(showsLabel: false))
        .fixedSize()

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

            if total > 0 {
                FlintAppIconStack(
                    targets: rule.selection.flintPickedTargets,
                    size: 28,
                    border: FlintBrand.card,
                    limit: 6,
                    totalCount: total
                )
            }

            if let protection = rule.protection,
               protection.queuedChange != nil || protection.pendingEditDelay != nil {
                QueuedRuleChangeView(
                    protection: protection,
                    ruleName: rule.name,
                    onCommitDelete: protection.pendingEditDelay?.status == .readyForHostDelete
                        ? { vm.commitPendingEditDelays() } : nil
                ) {
                    flow.run(scope: rule.name, operation: { _ in vm.cancelQueued(rule, expected: protection) })
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }
}

struct OpenLimitEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private let existingID: String?
    private let existingEnabled: Bool
    private let original: FlintOpenLimitRule?
    private let onDelete: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)?
    private let onSave: (FlintOpenLimitRule, FlintRuleConfirmation?) -> FlintRuleMutationResult
    @StateObject private var flow = RuleMutationFlow()

    @State private var name: String
    @State private var opensAllowed: Int
    @State private var breakLevel: BreakLevel
    @State private var selection: FamilyActivitySelection
    @State private var showPicker = false
    @StateObject private var deletionGuard = RuleDeletionGuardMonitor()
    @State private var showDeletionGuardSheet = false
    @Environment(\.scenePhase) private var scenePhase

    init(
        rule: FlintOpenLimitRule?,
        onDelete: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)? = nil,
        onSave: @escaping (FlintOpenLimitRule, FlintRuleConfirmation?) -> FlintRuleMutationResult
    ) {
        self.existingID = rule?.id
        self.existingEnabled = rule?.enabled ?? true
        self.original = rule
        self.onDelete = rule == nil ? nil : onDelete
        self.onSave = onSave
        _name = State(initialValue: rule?.name ?? "")
        _opensAllowed = State(initialValue: rule?.opensAllowed ?? 3)
        _breakLevel = State(initialValue: rule?.breakLevel ?? .easy)
        _selection = State(initialValue: rule?.selection ?? FamilyActivitySelection())
    }

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            VStack(spacing: 0) {
                FlintEditorHeader(
                    title: existingID == nil ? "New open limit" : "Open limit",
                    canSave: selectionIssue == nil,
                    disabledHint: selectionIssueMessage,
                    onCancel: { dismiss() },
                    onSave: { save() }
                )
                .padding(.top, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Button { showPicker = true } label: {
                                let textBlock = VStack(alignment: .leading, spacing: 2) {
                                    Text(tokenCount == 0 ? "Choose apps and sites" : FlintDisplayText.itemCount(tokenCount))
                                        .font(FlintFont.text(17, weight: .bold, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.bone)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(tokenCount == 0 ? "Apple’s picker" : "Tap to change")
                                        .font(FlintFont.text(13, relativeTo: .subheadline))
                                        .foregroundStyle(FlintBrand.mist)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Group {
                                    if typeSize.isAccessibilitySize {
                                        VStack(alignment: .leading, spacing: 10) {
                                            if tokenCount > 0 {
                                                FlintAppIconStack(
                                                    targets: selection.flintPickedTargets,
                                                    size: 40,
                                                    border: FlintBrand.card,
                                                    limit: 3,
                                                    totalCount: tokenCount
                                                )
                                            }
                                            textBlock
                                        }
                                    } else {
                                        HStack(spacing: 12) {
                                            if tokenCount > 0 {
                                                FlintAppIconStack(
                                                    targets: selection.flintPickedTargets,
                                                    size: 40,
                                                    border: FlintBrand.card,
                                                    limit: 3,
                                                    totalCount: tokenCount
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

                            PickerFreezeTip()
                                .padding(.horizontal, 4)
                        }

                        SavedRuleGroup(selection: $selection, context: .openLimit)

                        footerNote

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Name").font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist)
                            TextField("", text: $name, prompt: Text("Open limit").foregroundColor(FlintBrand.faint))
                                .accessibilityLabel("Name")
                                .font(FlintFont.text(22, weight: .bold, relativeTo: .title2))
                                .foregroundStyle(FlintBrand.bone)
                                .frame(minHeight: 44)
                                .overlay(alignment: .bottom) { FlintHairline(opacity: 0.2) }
                        }
                        .padding(.horizontal, 4)

                        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                            RuleCountControl(title: "Opens per day", value: $opensAllowed, range: 1...20, unit: .opens)
                            FlintHairline().padding(.vertical, 8)
                            Text(RuleResetDescription.message(timeZoneID: original?.protection?.timeZoneID))
                                .flintSecondary(14)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Break level")
                                .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                                .foregroundStyle(FlintBrand.bone)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 4)
                                .accessibilityAddTraits(.isHeader)
                            FlintSegmented(
                                options: [(BreakLevel.easy, "Easy"), (.harder, "Harder"), (.hardcore, "Hardcore")],
                                selection: $breakLevel
                            )
                        }

                        if let onDelete, let existingID {
                            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? (original?.name ?? "Open limit") : name
                            RuleDeletionActionRow(
                                presentation: deletionGuard.presentation(
                                    itemName: displayName,
                                    itemType: "openLimit",
                                    stableID: existingID
                                )
                            ) {
                                if deletionGuard.status == .allowed {
                                    flow.run(scope: displayName, operation: onDelete,
                                        cancel: { ticket in FlintOpenLimitsController().cancelPendingChange(existingID, confirmation: ticket) },
                                        onSaved: { dismiss() })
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
            if let existingID {
                let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (original?.name ?? "Open limit") : name
                RuleDeletionGuardSheet(
                    presentation: deletionGuard.presentation(
                        itemName: displayName,
                        itemType: "openLimit",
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
        .onChange(of: selectionIssueMessage) { message in
            if let message {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
    }

    private var tokenCount: Int {
        FlintTokens.tokenCount(in: selection)
    }

    static func selectionIssueMessage(
        issue: FlintSelectionIssue?,
        hasCategories: Bool
    ) -> String? {
        guard let issue else { return nil }
        let suffix = issue == .emptySelection && hasCategories
            ? " Open Limits require specific apps or websites; categories cannot be open-limited."
            : ""
        return issue.message(for: .openLimit) + suffix
    }

    static func selectionIssueMessage(
        applications: Int,
        webDomains: Int,
        categories: Int
    ) -> String? {
        selectionIssueMessage(
            issue: FlintSelectionValidation.issue(
                applications: applications,
                webDomains: webDomains,
                categories: categories,
                context: .openLimit
            ),
            hasCategories: categories > 0
        )
    }

    private var selectionIssueMessage: String? {
        Self.selectionIssueMessage(
            issue: selectionIssue,
            hasCategories: !selection.categoryTokens.isEmpty
        )
    }

    @ViewBuilder private var footerNote: some View {
        if let message = selectionIssueMessage {
            Text(message)
                .font(FlintFont.text(13, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.danger)
                .fixedSize(horizontal: false, vertical: true)
        } else if !selection.categoryTokens.isEmpty {
            Text("Categories stay saved but cannot use access credits. Choose individual apps or websites for up to 5 minutes per credit.")
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Apps and sites stay blocked between credits. Each accepted credit gives up to 5 minutes, ending sooner at the daily reset.")
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        guard selectionIssue == nil else { return }
        let rule = FlintOpenLimitRule(
            id: existingID ?? String(UUID().uuidString.prefix(8)),
            name: name.isEmpty ? "Open limit" : name,
            opensAllowed: opensAllowed,
            selection: selection,
            breakLevel: breakLevel,
            enabled: existingEnabled, protection: original?.protection ?? .init()
        )
        flow.run(scope: rule.name, operation: { onSave(rule, $0) },
            cancel: { ticket in if let existingID { FlintOpenLimitsController().cancelPendingChange(existingID, confirmation: ticket) } },
            onSaved: { dismiss() })
    }

    private var selectionIssue: FlintSelectionIssue? {
        FlintSelectionValidation.issue(for: selection, context: .openLimit)
    }
}
