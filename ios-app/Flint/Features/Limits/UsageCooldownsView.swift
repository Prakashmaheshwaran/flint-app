import SwiftUI
import FamilyControls
import FlintCore

@MainActor
final class UsageCooldownsViewModel: ObservableObject {
    @Published private(set) var readFailed = false
    @Published private(set) var rules: [FlintUsageCooldownRule] = []
    @Published private(set) var statuses: [String: FlintUsageCooldownRuleStatus] = [:]
    @Published private(set) var capacity: FlintUsageCooldownRegistration.CapacityReport?
    @Published var errorMessage: String?
    @Published var busy = false

    private let controller: FlintUsageCooldownController

    init(controller: FlintUsageCooldownController = FlintUsageCooldownController()) {
        self.controller = controller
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

    func checkAgain() {
        guard !busy else { return }
        if readFailed {
            refresh()
            return
        }
        busy = true
        errorMessage = nil
        Task {
            await Task.detached(priority: .userInitiated) {
                _ = FlintUsageCooldownController().reconcile()
            }.value
            refresh()
            busy = false
        }
    }

    func save(
        existingID: String?,
        name: String,
        selection: FamilyActivitySelection,
        usageMinutes: Int,
        cooldownMinutes: Int
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        guard !readFailed else { return .failure(.stateUnavailable) }
        let result: Result<FlintUsageCooldownRule, FlintUsageCooldownError>
        if let existingID {
            result = controller.updateRule(
                id: existingID,
                name: name,
                selection: selection,
                usageMinutes: usageMinutes,
                cooldownMinutes: cooldownMinutes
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
        if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
        return result
    }

    func setEnabled(_ rule: FlintUsageCooldownRule, enabled: Bool) {
        guard !readFailed else { return }
        let result = controller.setEnabled(id: rule.id, enabled: enabled)
        refresh()
        if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
    }

    func delete(_ rule: FlintUsageCooldownRule) -> Result<Void, FlintUsageCooldownError> {
        guard !readFailed else { return .failure(.stateUnavailable) }
        let result = controller.deleteRule(id: rule.id)
        refresh()
        if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
        return result
    }

    func queueRemovalAfterCooldown(_ rule: FlintUsageCooldownRule) {
        guard !readFailed else { return }
        let result = controller.queueRemovalAfterCooldown(id: rule.id)
        refresh()
        if case let .failure(err) = result {
            errorMessage = err.localizedDescription
        } else {
            errorMessage = nil
        }
    }
}

struct CooldownReadFailureCard: View {
    let retry: () -> Void

    var body: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            Label("Cooldowns unavailable", systemImage: "exclamationmark.triangle")
                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.emberText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Flint can’t read your saved cooldowns right now. Blocks may still be active. Try again before making changes.")
                .flintSecondary(14)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again", action: retry)
                .buttonStyle(GhostButtonStyle(height: 44))
                .accessibilityLabel("Reload saved cooldowns")
                .padding(.top, 8)
        }
    }
}

/// Keep the editor and its draft mounted while saved data is temporarily unavailable.
private struct CooldownEditorReadGuard: ViewModifier {
    @ObservedObject var vm: UsageCooldownsViewModel
    let retry: () -> Void
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .disabled(vm.readFailed)
            .accessibilityHidden(vm.readFailed)
            .overlay {
                if vm.readFailed {
                    ScrollView {
                        VStack(spacing: 12) {
                            CooldownReadFailureCard(retry: retry)
                            Button("Close without saving", role: .destructive) { dismiss() }
                                .frame(minHeight: 44)
                        }
                        .padding(20)
                    }
                    .background(FlintBrand.ground.ignoresSafeArea())
                }
            }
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var liveGate: FlintLiveProtectionGate {
        FlintLiveProtectionGate.evaluate(authorized: auth.status == .approved, recoveryGate: recoveryGate)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Usage cooldowns")
                            .flintTitle(30)
                            .minimumScaleFactor(0.8)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Button { showAdd = true } label: {
                            Label("Add", systemImage: "plus")
                                .font(FlintFont.text(15, weight: .semibold, relativeTo: .subheadline))
                        }
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                        .accessibilityLabel("New usage cooldown")
                        .disabled(vm.readFailed)
                    }
                    .padding(.top, 4)
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        Text("Usage cooldowns")
                            .flintTitle(30)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { showAdd = true } label: {
                            Image(systemName: "plus").font(.system(size: 18, weight: .bold))
                        }
                        .buttonStyle(CircleIconButtonStyle(size: 44, ember: true))
                        .accessibilityLabel("New usage cooldown")
                        .disabled(vm.readFailed)
                    }
                    .padding(.top, 4)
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
                    CooldownReadFailureCard { refreshState() }
                } else if vm.rules.isEmpty {
                    FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        Text("No usage cooldowns yet")
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                        Text("Set a recurring cumulative use budget followed by a strict cooldown lock. Each rule tracks usage independently and repeats after its cooldown ends.")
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
                    if let cap = vm.capacity {
                        Text("iOS monitor slots in use: \(cap.unrelatedCount + cap.steadyOwnedCount)/\(cap.limit) steady (\(cap.unrelatedCount + cap.singleTransitionPeak)/\(cap.limit) peak).")
                            .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Cooldowns end automatically. You can’t pause or stop one early. If available, use Emergency Pass in You. Other blocks keep their own end times.")
                        .font(FlintFont.text(12, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.stone)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                    if !vm.readFailed {
                        Button(vm.busy ? "Checking…" : "Check again") { vm.checkAgain() }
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
            UsageCooldownEditor(rule: nil) { name, selection, useMins, cooldownMins in
                vm.save(existingID: nil, name: name, selection: selection,
                        usageMinutes: useMins, cooldownMinutes: cooldownMins)
            }
            .modifier(CooldownEditorReadGuard(vm: vm, retry: refreshState))
        }
        .sheet(item: $editing) { rule in
            UsageCooldownEditor(
                rule: rule,
                status: vm.statuses[rule.id],
                liveGate: liveGate,
                onQueueRemoval: { vm.queueRemovalAfterCooldown(rule) },
                onDelete: { vm.delete(rule) }
            ) { name, selection, useMins, cooldownMins in
                vm.save(existingID: rule.id, name: name, selection: selection,
                        usageMinutes: useMins, cooldownMinutes: cooldownMins)
            }
            .modifier(CooldownEditorReadGuard(vm: vm, retry: refreshState))
        }
        .onAppear {
            refreshState()
            guard !didConsumeInitialRoute else { return }
            didConsumeInitialRoute = true
            guard !vm.readFailed else { return }
            if let targetID = initialEditingRuleID,
               let match = vm.rules.first(where: { $0.id == targetID }) {
                editing = match
            } else if openAddOnAppear {
                showAdd = true
            }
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
        let liveCooling = rowState.tone == .active
        let selection = (try? JSONDecoder().decode(FamilyActivitySelection.self, from: rule.selectionData))
            ?? FamilyActivitySelection()
        let total = selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Usage cooldown")

        let editButton = Button { editing = rule } label: {
            HStack(alignment: .top, spacing: 12) {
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

                VStack(alignment: .leading, spacing: 4) {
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

struct UsageCooldownEditor: View {
    @Environment(\.dismiss) private var dismiss

    private let existing: FlintUsageCooldownRule?
    private let status: FlintUsageCooldownRuleStatus?
    private let liveGate: FlintLiveProtectionGate
    private let onQueueRemoval: (() -> Void)?
    private let onDelete: (() -> Result<Void, FlintUsageCooldownError>)?
    private let onSave: (String, FamilyActivitySelection, Int, Int) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError>

    @State private var name: String
    @State private var usageMinutes: Int
    @State private var cooldownMinutes: Int
    @State private var selection: FamilyActivitySelection
    @State private var showPicker = false
    @State private var errorMessage: String?
    @StateObject private var deletionGuard = RuleDeletionGuardMonitor()
    @State private var showDeletionGuardSheet = false
    @Environment(\.scenePhase) private var scenePhase

    init(
        rule: FlintUsageCooldownRule?,
        status: FlintUsageCooldownRuleStatus? = nil,
        liveGate: FlintLiveProtectionGate = .enforcing,
        onQueueRemoval: (() -> Void)? = nil,
        onDelete: (() -> Result<Void, FlintUsageCooldownError>)? = nil,
        onSave: @escaping (String, FamilyActivitySelection, Int, Int) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError>
    ) {
        self.existing = rule
        self.status = status
        self.liveGate = liveGate
        self.onQueueRemoval = onQueueRemoval
        self.onDelete = onDelete
        self.onSave = onSave
        _name = State(initialValue: rule?.name ?? "")
        _usageMinutes = State(initialValue: rule?.usageMinutes ?? 10)
        _cooldownMinutes = State(initialValue: rule?.cooldownMinutes ?? 15)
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

    private var canSave: Bool {
        !editsLocked
            && selectionCount > 0
            && FlintShieldLimits.withinCap(selection.applicationTokens.count)
            && FlintShieldLimits.withinCap(selection.webDomainTokens.count)
            && (FlintUsageCooldownRule.minUsageMinutes...FlintUsageCooldownRule.maxUsageMinutes).contains(usageMinutes)
            && (FlintUsageCooldownRule.minCooldownMinutes...FlintUsageCooldownRule.maxCooldownMinutes).contains(cooldownMinutes)
    }

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            VStack(spacing: 0) {
                FlintEditorHeader(
                    title: existing == nil ? "New cooldown" : "Usage cooldown",
                    canSave: canSave,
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

                        Button { showPicker = true } label: {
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
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(selectionCount == 0 ? "Choose apps and sites" : FlintDisplayText.itemCount(selectionCount))
                                        .font(FlintFont.text(17, weight: .bold, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.bone)
                                    Text(selectionCount == 0 ? "Apple’s picker" : "Tap to change")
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
                        .disabled(editsLocked)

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

                        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                            Stepper(value: $usageMinutes,
                                    in: FlintUsageCooldownRule.minUsageMinutes...FlintUsageCooldownRule.maxUsageMinutes) {
                                HStack {
                                    Text("Use budget")
                                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.bone)
                                    Spacer()
                                    Text("\(usageMinutes) min")
                                        .font(FlintFont.display(18, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.emberText)
                                        .monospacedDigit()
                                }
                            }
                            .disabled(editsLocked)

                            FlintHairline().padding(.vertical, 6)

                            Stepper(value: $cooldownMinutes,
                                    in: FlintUsageCooldownRule.minCooldownMinutes...FlintUsageCooldownRule.maxCooldownMinutes) {
                                HStack {
                                    Text("Cooldown lock")
                                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.bone)
                                    Spacer()
                                    Text("\(cooldownMinutes) min")
                                        .font(FlintFont.display(18, relativeTo: .headline))
                                        .foregroundStyle(FlintBrand.emberText)
                                        .monospacedDigit()
                                }
                            }
                            .disabled(editsLocked)
                        }

                        Text("Cumulative foreground use across opens triggers the cooldown. Once locked, no ordinary early exit or break is available; a fresh cycle begins after the cooldown ends.")
                            .font(FlintFont.text(13, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.stone)
                            .fixedSize(horizontal: false, vertical: true)

                        if let errorMessage {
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
                                    switch onDelete() {
                                    case .success:
                                        dismiss()
                                    case let .failure(.deletionBlocked(blockers, nextOpportunity, hasOpenEnded)):
                                        deletionGuard.applyBlocked(
                                            blockers: blockers,
                                            nextOpportunity: nextOpportunity,
                                            hasOpenEnded: hasOpenEnded
                                        )
                                        showDeletionGuardSheet = true
                                    case let .failure(err):
                                        errorMessage = err.localizedDescription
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
        .onAppear { deletionGuard.refresh() }
        .onChange(of: scenePhase) { if $0 == .active { deletionGuard.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in deletionGuard.refresh() }
        .onChange(of: deletionGuard.status) { status in
            if showDeletionGuardSheet && status == .allowed { showDeletionGuardSheet = false }
        }
    }

    @ViewBuilder
    private func editorBannerContent(_ banner: FlintUsageCooldownEditorState.Banner) -> some View {
        Text(banner.title)
            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
            .foregroundStyle(banner.style == .issue ? FlintBrand.danger : FlintBrand.emberText)
        Text(banner.message)
            .flintSecondary(13)
            .fixedSize(horizontal: false, vertical: true)
        if let onQueueRemoval, banner.showsDisableAfterCooldown {
            Button("Disable after cooldown ends") {
                onQueueRemoval()
                dismiss()
            }
            .buttonStyle(GhostButtonStyle(height: 44))
            .padding(.top, 4)
        }
    }

    private func save() {
        switch onSave(name, selection, usageMinutes, cooldownMinutes) {
        case .success: dismiss()
        case let .failure(err): errorMessage = err.localizedDescription
        }
    }
}
