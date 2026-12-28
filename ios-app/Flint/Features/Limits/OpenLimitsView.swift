import SwiftUI
import FamilyControls
import FlintCore

@MainActor
final class OpenLimitsViewModel: ObservableObject {
    @Published private(set) var rules: [FlintOpenLimitRule] = []
    @Published private(set) var health = FlintArmingHealth()
    @Published private(set) var observation: FlintProtectionObservation?
    private let controller = FlintOpenLimitsController()

    init() {
        refresh()
    }

    func refresh() {
        rules = controller.rules()
        health = FlintGroupStore()?.loadArmingHealth() ?? FlintArmingHealth()
        observation = FlintProtectionObservation.load()
    }
    func save(_ rule: FlintOpenLimitRule, confirmation: FlintRuleConfirmation? = nil, creating: Bool = false) -> FlintRuleMutationResult {
        let result = controller.upsert(rule, confirmation: confirmation, creating: creating, origin: .interactive); refresh(); return result
    }
    func delete(_ rule: FlintOpenLimitRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        let result = controller.delete(rule.id, revision: rule.protection?.revision ?? 0, confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func toggle(_ rule: FlintOpenLimitRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        let result = controller.setEnabled(rule.id, !rule.enabled, revision: rule.protection?.revision ?? 0,
            confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func cancel(_ id: String, confirmation: FlintRuleConfirmation?) { controller.cancelPendingChange(id, confirmation: confirmation) }
    func cancelQueued(_ rule: FlintOpenLimitRule, expected: FlintRuleProtection) -> FlintRuleMutationResult {
        let result = controller.cancelQueuedChange(rule.id, expected: expected); refresh(); return result
    }
    func delete(_ rules: [FlintOpenLimitRule], confirmation: FlintRuleConfirmation?) -> FlintRuleMutationResult {
        let result = controller.deleteBatch(rules, confirmation: confirmation, origin: .interactive); refresh(); return result
    }
}

/// Daily open-credit quotas: cap how many 5-minute access credits an app or website can use per day.
struct OpenLimitsView: View {
    @StateObject private var vm = OpenLimitsViewModel()
    @StateObject private var flow = RuleMutationFlow()
    @State private var showAdd = false
    @State private var editing: FlintOpenLimitRule?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Open limits")
                        .flintTitle(30)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { showAdd = true } label: {
                        Image(systemName: "plus").font(.system(size: 18, weight: .bold))
                    }
                    .buttonStyle(CircleIconButtonStyle(size: 44, ember: true))
                    .accessibilityLabel("New open limit")
                }
                .padding(.top, 4)

                if vm.health.domains["openLimits"]?.failures.contains(where: { $0.activityName == "openLimits" }) == true {
                    FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                        Text("Saved Open Limits are unavailable. Existing protection was preserved.")
                            .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if vm.rules.isEmpty {
                    FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        Text("No open limits yet")
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                        Text("Choose how many access credits you can use each day for an app or website. Each accepted credit gives up to 5 minutes, ending sooner at the daily reset. Apps and sites stay blocked between credits.")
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

                Text("Each open credit lasts up to 5 minutes and resets daily in the rule’s saved time zone. Another active rule may prevent credit use.")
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
        .sheet(isPresented: $showAdd) { OpenLimitEditor(rule: nil) { vm.save($0, confirmation: $1, creating: true) } }
        .sheet(item: $editing) { rule in
            OpenLimitEditor(rule: rule, onDelete: { vm.delete(rule, confirmation: $0) }) { vm.save($0, confirmation: $1) }
        }
        .ruleMutationFlow(flow)
        .onAppear { vm.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in vm.refresh() }
    }

    private func row(_ rule: FlintOpenLimitRule) -> some View {
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Open limit")
        let creditLabel = "\(rule.opensAllowed) \(rule.opensAllowed == 1 ? "open" : "opens")/day"
        let total = FlintTokens.tokenCount(in: rule.selection)

        let editButton = Button { editing = rule } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(displayName)
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(rule.enabled ? FlintBrand.bone : FlintBrand.faint)
                        .fixedSize(horizontal: false, vertical: true)
                    FlintStatusPill(text: creditLabel, style: rule.enabled ? .ember : .quiet)
                }
                Text("\(rule.breakLevel.rawValue.capitalized) · Resets daily (\(rule.protection?.timeZoneID ?? TimeZone.current.identifier))")
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                if rule.protection?.requiresTierReview == true {
                    Text("Review migrated tier")
                        .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.emberText)
                }
                if rule.enabled {
                    Text(FlintRuleProtectionStatus.status(
                        enabled: rule.enabled,
                        activityName: rule.activityName,
                        domain: "openLimits",
                        health: vm.health,
                        observation: vm.observation,
                        authorized: AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime
                    ).label)
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.stone)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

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

            if let protection = rule.protection, protection.queuedChange != nil {
                QueuedRuleChangeView(protection: protection) {
                    flow.run(scope: rule.name, operation: { _ in vm.cancelQueued(rule, expected: protection) })
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        .contextMenu {
            Button(role: .destructive) {
                flow.run(scope: rule.name, operation: { vm.delete(rule, confirmation: $0) },
                         cancel: { vm.cancel(rule.id, confirmation: $0) })
            } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

struct OpenLimitEditor: View {
    @Environment(\.dismiss) private var dismiss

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
                    onCancel: { dismiss() },
                    onSave: { save() }
                )
                .padding(.top, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        Button { showPicker = true } label: {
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
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tokenCount == 0 ? "Choose apps and sites" : FlintDisplayText.itemCount(tokenCount))
                                        .font(FlintFont.text(17, weight: .bold, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.bone)
                                    Text(tokenCount == 0 ? "Apple’s picker" : "Tap to change")
                                        .font(FlintFont.text(13, relativeTo: .subheadline))
                                        .foregroundStyle(FlintBrand.mist)
                                }
                                Spacer(minLength: 8)
                                FlintChevron()
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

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
                            Stepper(value: $opensAllowed, in: 1...20, step: 1) {
                                HStack {
                                    Text("Opens per day")
                                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.bone)
                                    Spacer()
                                    Text("\(opensAllowed) \(opensAllowed == 1 ? "open" : "opens")")
                                        .font(FlintFont.display(18, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.emberText)
                                        .monospacedDigit()
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Break level")
                                .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                                .foregroundStyle(FlintBrand.bone)
                                .padding(.horizontal, 4)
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
    }

    private var tokenCount: Int {
        FlintTokens.tokenCount(in: selection)
    }

    @ViewBuilder private var footerNote: some View {
        if let issue = selectionIssue {
            Text(issue.message(for: .openLimit) + (issue == .emptySelection && !selection.categoryTokens.isEmpty
                ? " Open Limits require specific apps or websites; categories cannot be open-limited." : ""))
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
