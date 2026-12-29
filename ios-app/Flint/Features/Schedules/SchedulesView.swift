import SwiftUI
import FamilyControls
import FlintCore

@MainActor
final class SchedulesViewModel: RuleReadSource {
    @Published private(set) var readFailed = false
    @Published private(set) var retry = RetryFeedback()
    @Published private(set) var rules: [FlintScheduleRule] = []
    @Published private(set) var timeline = ScheduleTimeline()
    @Published private(set) var listFailure: String?
    /// Enabled rules iOS would not register — shown, never swallowed. See `armFailuresSection`.
    @Published private(set) var armFailures: [FlintScheduleArmFailure] = []
    @Published private(set) var health = FlintArmingHealth()
    @Published private(set) var observation: FlintProtectionObservation?
    private let injectedController: FlintSchedulesController?
    // Resolve live storage again on retry if the shared container was missing at launch.
    private var controller: FlintSchedulesController { injectedController ?? FlintSchedulesController() }

    init(controller: FlintSchedulesController? = nil) {
        injectedController = controller
        refresh()
    }

    func retrySchedules() {
        #if DEBUG
        let details = FlintStorageDiagnostics.capture { reloadSchedules() }
        if listFailure != nil { retry.storageDetails = details }
        #else
        reloadSchedules()
        #endif
    }

    private func reloadSchedules() {
        controller.reload()
        refresh(reportRetry: true)
    }

    func refresh(armFailures: [FlintScheduleArmFailure]? = nil, reportRetry: Bool = false) {
        retry.clear()
        let saved = controller.rulesIfAvailable()
        readFailed = saved == nil
        rules = saved ?? []
        timeline = ScheduleTimeline(rules: rules)
        health = FlintGroupStore()?.loadArmingHealth() ?? FlintArmingHealth()
        listFailure = health.scheduleListFailure(readFailed: saved == nil)
        if reportRetry {
            retry.report(TodayView.retryOutcome(readFailed: saved == nil, health: health))
        }
        observation = FlintProtectionObservation.load()
        if let armFailures {
            self.armFailures = armFailures
        } else {
            self.armFailures = rules.compactMap { rule in
                guard rule.enabled,
                      health.domains["schedules"]?.failures.contains(where: { $0.activityName == rule.monitorName }) == true
                else { return nil }
                return FlintScheduleArmFailure(ruleID: rule.id, ruleName: rule.name, issue: rule.schedule.issues.first,
                    selectionIssue: FlintSelectionValidation.armIssue(for: rule.selection,
                        context: rule.allowListMode ? .allowList : .blockList),
                    selectionContext: rule.allowListMode ? .allowList : .blockList,
                    registrationReason: health.domains["schedules"]?.failures.first(where: {
                        $0.activityName == rule.monitorName
                    })?.reason)
            }
        }
    }

    func save(_ rule: FlintScheduleRule, confirmation: FlintRuleConfirmation? = nil, creating: Bool = false) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.upsert(rule, confirmation: confirmation, creating: creating, origin: .interactive); refresh(); return result
    }
    func delete(_ rule: FlintScheduleRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.delete(rule.id, revision: rule.protection?.revision ?? 0, confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func toggle(_ rule: FlintScheduleRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.setEnabled(rule.id, !rule.enabled, revision: rule.protection?.revision ?? 0,
            confirmation: confirmation, origin: .interactive); refresh(); return result
    }
    func cancel(_ id: String, confirmation: FlintRuleConfirmation?) { controller.cancelPendingChange(id, confirmation: confirmation) }
    func cancelQueued(_ rule: FlintScheduleRule, expected: FlintRuleProtection) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.cancelQueuedChange(rule.id, expected: expected); refresh(); return result
    }
    func skipNextOccurrence(_ rule: FlintScheduleRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.skipNextOccurrence(
            rule.id,
            revision: rule.protection?.revision ?? 0,
            confirmation: confirmation,
            origin: .interactive
        )
        refresh()
        return result
    }
    func cancelSkippedOccurrence(_ rule: FlintScheduleRule, confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        guard !readFailed else { return .unavailable }
        let result = controller.cancelSkippedOccurrence(
            rule.id,
            revision: rule.protection?.revision ?? 0,
            confirmation: confirmation,
            origin: .interactive
        )
        refresh()
        return result
    }
    func commitPendingEditDelays() {
        guard !readFailed else { return }
        _ = controller.commitPendingEditDelays()
        refresh()
    }
    func rebaseIdleTimeZone(
        ruleIDs: [String],
        to targetTimeZone: TimeZone = .current,
        confirmImmediateHardcore: Bool = false
    ) -> FlintTimeZoneRebaseOutcome {
        guard !readFailed else { return .unavailable }
        let outcome = controller.rebaseIdleTimeZone(
            ruleIDs: ruleIDs,
            to: targetTimeZone,
            origin: .interactive,
            confirmImmediateHardcore: confirmImmediateHardcore
        )
        refresh()
        return outcome
    }
}

/// The Rules tab: resting rail, full-width adaptive schedules, timing-grouped usage cooldowns,
/// daily limits, adaptive groups, additional controls, and templates.
struct RulesView: View {
    @ObservedObject var auth: AuthorizationModel
    var readRecoveryGate: () -> FlintPassRecoveryGate

    @MainActor
    init(
        auth: AuthorizationModel? = nil,
        readRecoveryGate: @escaping () -> FlintPassRecoveryGate = { FlintPassRecoveryGate.read() }
    ) {
        self.auth = auth ?? AuthorizationModel()
        self.readRecoveryGate = readRecoveryGate
    }

    @StateObject private var vm = SchedulesViewModel()
    @StateObject private var flow = RuleMutationFlow()
    @State private var showAdd = false
    @State private var showWeek = false
    @State private var editing: FlintScheduleRule?
    @State private var duplicating: DuplicatedScheduleDraft?
    @State private var pendingDuplicateFromEditor: FlintScheduleRule?
    @State private var duplicateFailure: ScheduleDuplication.Problem?
    @State private var confirmingSkipRule: FlintScheduleRule?
    @State private var startingTemplate: FlintRoutinePreset?
    @State private var now = Date()
    @State private var sleep: FlintSleepConfig?
    @State private var limits: [FlintLimitRule]?
    @State private var openLimits: [FlintOpenLimitRule]?
    @State private var openLimitCount: Int?
    @State private var limitReadFailed = false
    @State private var groupReadFailed = false
    @State private var cooldownReadFailed = false
    @State private var cooldownRules: [FlintUsageCooldownRule] = []
    @State private var cooldownStatuses: [String: FlintUsageCooldownRuleStatus] = [:]
    @State private var groups: [FlintAppGroup] = []
    @State private var activeSession = FlintSessionController().activeSession
    @State private var restingSelection: FamilyActivitySelection?
    @State private var recoveryGate: FlintPassRecoveryGate = .enforcing
    @State private var currentTimeZone: TimeZone = .current
    @State private var dismissedTimeZoneID: String? = FlintTravelTimeZoneDismissal.dismissedZoneID()
    @State private var editDelayState: FlintEditDelayReadState = .absent
    @State private var showTravelTimeZoneSheet = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var liveGate: FlintLiveProtectionGate {
        FlintLiveProtectionGate.evaluate(authorized: auth.isApproved, recoveryGate: recoveryGate)
    }

    private var travelTimeZoneSummary: FlintTravelTimeZoneSummary {
        FlintTravelTimeZoneSummary.evaluate(
            schedules: vm.readFailed ? nil : vm.rules,
            limits: limitReadFailed ? nil : limits,
            openLimits: openLimits,
            at: now,
            currentTimeZone: currentTimeZone
        )
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let gutter: CGFloat = geometry.size.width <= 380 ? 16 : 20
                let usableWidth = max(240, geometry.size.width - gutter * 2)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        header
                            .padding(.horizontal, gutter)

                        if !liveGate.isEnforcing {
                            liveGateBanner(liveGate)
                                .padding(.horizontal, gutter)
                        }

                        if liveGate.isEnforcing && (restingSummary.totalCount > 0 || activeSession != nil) {
                            restingSection(gutter: gutter)
                        }

                        if !vm.armFailures.isEmpty {
                            armFailures
                                .padding(.horizontal, gutter)
                        }

                        if case let .mismatch(mismatch) = travelTimeZoneSummary,
                           travelTimeZoneSummary.shouldShowBanner(dismissedZoneID: dismissedTimeZoneID) {
                            TravelTimeZoneBanner(
                                mismatch: mismatch,
                                onReview: { showTravelTimeZoneSheet = true },
                                onDismiss: {
                                    FlintTravelTimeZoneDismissal.dismiss(for: mismatch.currentTimeZoneID)
                                    dismissedTimeZoneID = mismatch.currentTimeZoneID
                                }
                            )
                            .padding(.horizontal, gutter)
                        }

                        schedulesSection
                            .padding(.horizontal, gutter)

                        usageCooldownsSection
                            .padding(.horizontal, gutter)

                        limitsSection
                            .padding(.horizontal, gutter)

                        if groupReadFailed {
                            RuleReadFailureCard(list: .groups, retry: refresh)
                                .padding(.horizontal, gutter)
                        } else if !groups.isEmpty {
                            groupsSection(usableWidth: usableWidth)
                                .padding(.horizontal, gutter)
                        }

                        alsoSection
                            .padding(.horizontal, gutter)

                        if !vm.readFailed {
                            templatesSection
                                .padding(.horizontal, gutter)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .background(FlintGroundBackground(fadeHeight: 220, glow: 0.11))
                .flintTabBarInset()
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showWeek, onDismiss: refresh) {
                ScheduleWeekView(vm: vm, refresh: refresh)
            }
            .sheet(isPresented: $showTravelTimeZoneSheet) {
                switch travelTimeZoneSummary {
                case let .mismatch(mismatch):
                    TravelTimeZoneSheet(
                        mismatch: mismatch,
                        editDelayState: editDelayState,
                        onRebase: { ids, target, confirmImmediateHardcore in
                            let outcome = vm.rebaseIdleTimeZone(
                                ruleIDs: ids,
                                to: target,
                                confirmImmediateHardcore: confirmImmediateHardcore
                            )
                            refresh()
                            return outcome
                        }
                    )
                case .aligned:
                    TravelTimeZoneAlignedSheet()
                case .unavailable:
                    TravelTimeZoneUnavailableSheet()
                }
            }
            .sheet(isPresented: $showAdd) {
                ScheduleEditor(rule: nil, onSave: { vm.save($0, confirmation: $1, creating: true) })
                    .modifier(RuleEditorReadGuard(vm: vm, list: .schedules, retry: refresh))
            }
            .sheet(item: $editing, onDismiss: {
                guard let source = pendingDuplicateFromEditor else { return }
                pendingDuplicateFromEditor = nil
                duplicate(source)
            }) { rule in
                ScheduleEditor(
                    rule: rule,
                    projection: vm.timeline[rule],
                    onSave: { vm.save($0, confirmation: $1) },
                    onDelete: { vm.delete(rule, confirmation: $0) },
                    onDuplicate: { source in pendingDuplicateFromEditor = source },
                    onSkipNext: { vm.skipNextOccurrence(rule, confirmation: $0) },
                    onCancelSkip: { vm.cancelSkippedOccurrence(rule, confirmation: $0) }
                )
                .modifier(RuleEditorReadGuard(vm: vm, list: .schedules, retry: refresh))
            }
            .sheet(item: $duplicating) { draft in
                ScheduleEditor(
                    rule: draft.rule,
                    asNew: true,
                    copiedFromSchedule: true,
                    onSave: { vm.save($0, confirmation: $1, creating: true) }
                )
                .modifier(RuleEditorReadGuard(vm: vm, list: .schedules, retry: refresh))
            }
            .sheet(item: $startingTemplate) { preset in
                ScheduleEditor(rule: preset.draftRule(), asNew: true, onSave: { vm.save($0, confirmation: $1, creating: true) })
                    .modifier(RuleEditorReadGuard(vm: vm, list: .schedules, retry: refresh))
            }
            .alert(
                duplicateFailure?.title ?? "Couldn’t duplicate schedule",
                isPresented: Binding(get: { duplicateFailure != nil }, set: { if !$0 { duplicateFailure = nil } })
            ) {
                Button("OK") { duplicateFailure = nil }
            } message: {
                Text(duplicateFailure?.message ?? "")
            }
            .alert(
                ScheduleSkipPresentation.confirmationTitle,
                isPresented: Binding(get: { confirmingSkipRule != nil }, set: { if !$0 { confirmingSkipRule = nil } }),
                presenting: confirmingSkipRule
            ) { target in
                Button(ScheduleSkipPresentation.cancelButtonTitle, role: .cancel) {
                    confirmingSkipRule = nil
                }
                Button(ScheduleSkipPresentation.confirmButtonTitle) {
                    confirmingSkipRule = nil
                    executeSkip(target)
                }
            } message: { target in
                if case let .eligible(next, resumes) = ScheduleSkipPresentation.eligibility(
                    for: target,
                    projection: vm.timeline[target],
                    now: now
                ) {
                    Text(ScheduleSkipPresentation.confirmationMessage(
                        ruleName: target.name,
                        next: next,
                        resumes: resumes,
                        now: now,
                        timeZone: ScheduleSkipPresentation.timeZone(for: target)
                    ))
                }
            }
            .onAppear(perform: refresh)
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    auth.refresh()
                    refresh()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
                auth.refresh()
                refresh()
            }
            .task(id: expiryRefreshDate) {
                guard let target = expiryRefreshDate else { return }
                let delay = max(0.1, target.timeIntervalSinceNow)
                let nanos = UInt64(min(delay, 86_400) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { return }
                auth.refresh()
                refresh()
            }
            .ruleMutationFlow(flow)
        }
    }

    private func refresh() {
        vm.refresh()
        now = vm.timeline.now
        recoveryGate = readRecoveryGate()
        sleep = FlintSleepRulesController().editorSnapshot()?.config
        let savedLimits = FlintLimitsController().limitsIfAvailable()
        limitReadFailed = savedLimits == nil
        limits = savedLimits
        let savedOpenLimits = FlintOpenLimitsController().rulesIfAvailable()
        openLimits = savedOpenLimits
        openLimitCount = savedOpenLimits?.count
        currentTimeZone = .current
        dismissedTimeZoneID = FlintTravelTimeZoneDismissal.dismissedZoneID()
        editDelayState = FlintEditDelayStore().readState()
        let cooldownController = FlintUsageCooldownController()
        let saved = cooldownController.rulesIfAvailable()
        cooldownReadFailed = saved == nil
        cooldownRules = saved ?? []
        let statuses = cooldownController.statuses(for: cooldownRules, at: now)
        cooldownStatuses = Dictionary(uniqueKeysWithValues: statuses.map { ($0.id, $0) })
        let savedGroups = FlintGroupStore()?.loadAppGroupsIfAvailable()
        groupReadFailed = savedGroups == nil
        groups = savedGroups ?? []
        activeSession = FlintSessionController().activeSession
        restingSelection = activeSession?.isAllowList == true
            ? nil : activeSession.flatMap { FlintGroupStore()?.loadSessionSelection(sessionID: $0.id) }
    }

    private func duplicate(_ rule: FlintScheduleRule) {
        switch ScheduleDuplication.makeDraft(
            from: rule,
            reloading: { FlintSchedulesController().rulesIfAvailable() },
            now: Date()
        ) {
        case let .success(draft):
            duplicating = DuplicatedScheduleDraft(rule: draft)
        case let .failure(problem):
            refresh()
            duplicateFailure = problem
        }
    }

    private func requestSkip(_ rule: FlintScheduleRule) {
        if FlintEditDelayStore().readState().isArmedOrUnavailable {
            executeSkip(rule)
        } else {
            confirmingSkipRule = rule
        }
    }

    private func executeSkip(_ rule: FlintScheduleRule) {
        let eligibility = ScheduleSkipPresentation.eligibility(for: rule, projection: vm.timeline[rule], now: now)
        let resumes: DateInterval? = {
            if case let .eligible(_, r) = eligibility { return r }
            return nil
        }()
        let zone = ScheduleSkipPresentation.timeZone(for: rule)
        let referenceNow = now
        flow.run(
            scope: rule.name,
            operation: { vm.skipNextOccurrence(rule, confirmation: $0) },
            cancel: { vm.cancel(rule.id, confirmation: $0) },
            onSaved: {
                if case .applied = flow.result {
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: ScheduleSkipPresentation.skipSavedAnnouncement(
                            ruleName: rule.name,
                            resumes: resumes,
                            now: referenceNow,
                            timeZone: zone
                        )
                    )
                }
            }
        )
        if case let .invalid(reason) = flow.result {
            UIAccessibility.post(notification: .announcement, argument: reason)
        }
    }

    private func executeCancelSkip(_ rule: FlintScheduleRule) {
        flow.run(
            scope: rule.name,
            operation: { vm.cancelSkippedOccurrence(rule, confirmation: $0) },
            cancel: { vm.cancel(rule.id, confirmation: $0) },
            onSaved: {
                UIAccessibility.post(
                    notification: .announcement,
                    argument: ScheduleSkipPresentation.skipCancelledAnnouncement(ruleName: rule.name)
                )
            }
        )
        if case let .invalid(reason) = flow.result {
            UIAccessibility.post(notification: .announcement, argument: reason)
        }
    }

    private var expiryRefreshDate: Date? {
        var extra = vm.timeline.deadlines
        if let end = activeSession?.endsAt { extra.append(end) }
        return FlintExpiryRefreshSchedule.nextRefreshDate(
            now: now,
            recoveryGate: recoveryGate,
            cooldownEnds: FlintUsageCooldownSummary.rawExpiryDates(in: Array(cooldownStatuses.values)),
            additionalDeadlines: extra
        )
    }

    @ViewBuilder
    private func liveGateBanner(_ gate: FlintLiveProtectionGate) -> some View {
        switch gate {
        case .enforcing:
            EmptyView()
        case .pausedUnauthorized:
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Screen Time access is off", systemImage: "exclamationmark.triangle")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.emberText)
                    Text("Saved rules stay intact, but blocking is paused until Screen Time access is restored.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("rules.protection.banner")
        case let .suspendedRecovery(until):
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Protection paused for recovery", systemImage: "shield.slash")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.emberText)
                    Text("Emergency Pass suspended blocking until \(FlintDisplayText.clockTime(until)). Saved rules resume automatically if still scheduled.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("rules.protection.banner")
        case .unavailable:
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Protection state unavailable", systemImage: "exclamationmark.triangle")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.emberText)
                    Text("Flint can’t verify whether protection is active or paused for recovery right now. Saved rules were not changed.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                    RuleEmergencyAccess(refresh: refresh)
                }
            }
            .accessibilityIdentifier("rules.protection.banner")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Rules")
                .flintTitle(32)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !vm.readFailed {
                Button { showAdd = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .bold))
                }
                .buttonStyle(CircleIconButtonStyle(size: 44, ember: true))
                .accessibilityLabel("New schedule")
            }
        }
        .padding(.top, 4)
    }

    // MARK: Resting now (full-bleed horizontal rail, no outer crop)

    private var restingSummary: (targets: [PickedTarget], totalCount: Int) {
        guard liveGate.isEnforcing else { return ([], 0) }
        if activeSession?.isAllowList == true { return ([], 0) }
        var selections: [FamilyActivitySelection] = []
        if let selection = restingSelection {
            selections.append(selection)
        }
        for rule in vm.rules where rule.enabled && !rule.allowListMode && vm.timeline[rule]?.current != nil {
            selections.append(rule.selection)
        }
        for rule in cooldownRules where FlintUsageCooldownRowState.resolve(
            rule: rule,
            status: cooldownStatuses[rule.id],
            liveGate: liveGate
        ).tone == .active {
            if let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: rule.selectionData) {
                selections.append(selection)
            }
        }
        return FlintSelectionUnion.uniqueSummary(from: selections)
    }

    private var restingLine: String? {
        guard liveGate.isEnforcing else { return nil }
        if let session = activeSession {
            let name = FlintDisplayText.trimmedName(session.name, fallback: "Focus session")
            let left = session.endsAt.map { " · \(leftText(until: $0)) left" } ?? ""
            return session.isAllowList ? "\(name) · allow list\(left)" : "\(name)\(left)"
        }
        if let current = vm.timeline.current(in: vm.rules) {
            let name = FlintDisplayText.trimmedName(current.name, fallback: "Schedule")
            let left = vm.timeline[current]?.current.map { " · \(leftText(until: $0.end)) left" } ?? ""
            return "\(name)\(left)"
        }
        if let cooling = cooldownRules.first(where: {
            FlintUsageCooldownRowState.resolve(rule: $0, status: cooldownStatuses[$0.id], liveGate: liveGate).tone == .active
        }), let end = cooldownStatuses[cooling.id]?.cooldownEnd {
            let name = FlintDisplayText.trimmedName(cooling.name, fallback: "Usage cooldown")
            return "\(name) · \(leftText(until: end)) left"
        }
        return nil
    }

    private func restingSection(gutter: CGFloat) -> some View {
        let summary = restingSummary
        let railLayout = FlintRestingRailLayout.visibleAndOverflow(
            targetCount: summary.targets.count,
            totalCount: summary.totalCount
        )
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    restingTitle
                    Spacer(minLength: 8)
                    if let restingLine { restingSubtitle(restingLine) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    restingTitle
                    if let restingLine { restingSubtitle(restingLine) }
                }
            }
            .padding(.horizontal, gutter)

            if railLayout.visibleCount > 0 || railLayout.overflowCount > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(summary.targets.prefix(railLayout.visibleCount).enumerated()), id: \.offset) { _, target in
                            FlintAppTile(target: target, size: 44, resting: true)
                                .frame(width: 52, height: 52)
                        }
                        if railLayout.overflowCount > 0 {
                            Text("+\(railLayout.overflowCount)")
                                .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                                .monospacedDigit()
                                .foregroundStyle(FlintBrand.emberText)
                                .padding(.horizontal, 10)
                                .frame(minWidth: 44, minHeight: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(FlintBrand.card)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(FlintBrand.emberText.opacity(0.55), lineWidth: 1)
                                )
                                .frame(minWidth: 52, minHeight: 52)
                        }
                    }
                    .padding(.horizontal, gutter)
                    .padding(.vertical, 6)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(activeSession?.isAllowList == true
                    ? "Allow list session, everything else blocked"
                    : "\(FlintDisplayText.itemCount(summary.totalCount)) resting")
            }
        }
    }

    private var restingTitle: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                Text("Resting now").flintSection().fixedSize().accessibilityAddTraits(.isHeader)
                Text("· \(restingCountText)")
                    .font(FlintFont.text(15, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Resting now")
                    .flintSection()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(restingCountText)
                    .font(FlintFont.text(15, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func restingSubtitle(_ text: String) -> some View {
        Text(text)
            .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
            .monospacedDigit()
            .foregroundStyle(FlintBrand.emberText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var restingCountText: String {
        if cooldownReadFailed { return "count unavailable" }
        return activeSession?.isAllowList == true
            ? "everything else blocked"
            : FlintDisplayText.itemCount(restingSummary.totalCount)
    }

    private func leftText(until date: Date) -> String {
        FlintDisplayText.shortDuration(until: date, from: now)
    }

    private var openLimitSubtitle: String {
        guard let count = openLimitCount else { return "Saved open limits unavailable" }
        if count == 0 { return "Cap opens per day instead of minutes" }
        return count == 1 ? "1 rule" : "\(count) rules"
    }

    // MARK: Schedules (full-width adaptive cards, independent switches, no duplicate +N)

    private var schedulesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("Schedules").flintSection().accessibilityAddTraits(.isHeader)
                Spacer()
                if !vm.rules.isEmpty {
                    Text("\(vm.rules.filter(\.enabled).count) on")
                        .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.mist)
                }
            }
            .padding(.horizontal, 4)

            if let failure = vm.listFailure {
                FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                    Text(failure)
                        .font(FlintFont.text(13))
                        .foregroundStyle(FlintBrand.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry schedules") {
                        vm.retrySchedules()
                        sleep = FlintSleepRulesController().editorSnapshot()?.config
                    }
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .padding(.top, 4)
                    #if DEBUG
                    if vm.retry.storageDetails != nil {
                        DisclosureGroup("Details") { vm.retry.diagnosticText }
                    }
                    #endif
                }
            }
            vm.retry.label

            if vm.rules.isEmpty && vm.listFailure == nil {
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    Text("No schedules yet")
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                    Text("Recurring blocks for work hours, study, or overnight rest. Start from a template below or create one now.")
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Add a schedule") { showAdd = true }
                        .buttonStyle(GhostButtonStyle(height: 44))
                        .padding(.top, 8)
                }
            } else if !vm.rules.isEmpty {
                Button { showWeek = true } label: {
                    HStack(spacing: 10) {
                        Label("Next 7 days", systemImage: "calendar")
                            .font(FlintFont.text(15, weight: .semibold, relativeTo: .body))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText))
                .accessibilityHint("Review schedule times and overlaps on this iPhone.")
                VStack(spacing: 12) {
                    ForEach(vm.rules) { rule in
                        scheduleCard(rule)
                    }
                }
            }
        }
    }

    private func scheduleCard(_ rule: FlintScheduleRule) -> some View {
        let phase = rule.oneShotPhase(at: now)
        let current = vm.timeline[rule]?.current != nil
        let finished = phase?.isFinished == true
        let status = FlintRuleProtectionStatus.status(
            enabled: rule.enabled,
            activityName: rule.monitorName,
            domain: "schedules",
            health: vm.health,
            observation: vm.observation,
            authorized: auth.isApproved
        )
        let active = liveGate.isEnforcing && current && status != .needsAttention
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Schedule")
        let cadence = scheduleSubtitle(rule, phase: phase)
        let statePill = pillText(rule, phase: phase, current: current, status: status, liveGate: liveGate)
        let picks = rule.selection.scheduleSelection(allowList: rule.allowListMode)
        let total = picks.applicationTokens.count + picks.categoryTokens.count + picks.webDomainTokens.count
        let skipEligibility = ScheduleSkipPresentation.eligibility(for: rule, projection: vm.timeline[rule], now: now)
        let ruleZone = ScheduleSkipPresentation.timeZone(for: rule)

        let iconName: String = {
            if active { return "lock.fill" }
            if !rule.enabled { return "pause.circle" }
            if liveGate == .unavailable { return "exclamationmark.triangle" }
            if !liveGate.isEnforcing { return "pause.circle" }
            return "calendar"
        }()

        let titleAndState = VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? FlintBrand.emberText : (rule.enabled ? FlintBrand.mist : FlintBrand.stone))
                    .accessibilityHidden(true)
                Text(displayName)
                    .font(FlintFont.text(17, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(rule.enabled ? FlintBrand.bone : FlintBrand.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlintStatusPill(text: statePill, style: active ? .emberStrong : .quiet)
        }

        let showsInlineToggle = !finished && !typeSize.isAccessibilitySize

        let editTarget = Button { editing = rule } label: {
            VStack(alignment: .leading, spacing: 10) {
                titleAndState
                    .padding(.trailing, showsInlineToggle ? 64 : 0)

                Text("\(cadence) · \(levelLabel(rule.breakLevel))")
                    .font(FlintFont.text(13, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)

                if total > 0 || rule.allowListMode {
                    let scopeLabel = Text(rule.allowListMode ? "Allow" : "Block")
                        .font(FlintFont.text(12, weight: .semibold, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.mist)
                    let countText = Text(FlintDisplayText.itemCount(total))
                        .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize()
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            scopeLabel
                            if total > 0 {
                                FlintAppIconStack(
                                    targets: picks.flintPickedTargets,
                                    size: 28,
                                    border: FlintBrand.card,
                                    limit: 5,
                                    resting: active && !rule.allowListMode,
                                    totalCount: total
                                )
                            }
                            Spacer(minLength: 4)
                            if total > 0 { countText }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                scopeLabel
                                if total > 0 { countText }
                            }
                            if total > 0 {
                                FlintAppIconStack(
                                    targets: picks.flintPickedTargets,
                                    size: 28,
                                    border: FlintBrand.card,
                                    limit: 4,
                                    resting: active && !rule.allowListMode,
                                    totalCount: total
                                )
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FlintVoiceOverCopy.scheduleCard(
            rawName: rule.name,
            stateText: statePill,
            cadenceText: cadence,
            itemCount: total,
            allowList: rule.allowListMode
        ))
        .accessibilityHint("Opens the schedule editor")
        .scheduleDuplicateAccessibilityAction(enabled: !vm.readFailed) {
            duplicate(rule)
        }
        .scheduleSkipAccessibilityAction(
            eligibility: vm.readFailed ? .ineligible : skipEligibility,
            onSkipNext: { requestSkip(rule) },
            onCancelSkip: { executeCancelSkip(rule) }
        )

        let toggleControl = Toggle(
            FlintVoiceOverCopy.scheduleSwitch(rawName: rule.name),
            isOn: Binding(get: { rule.enabled }, set: { _ in
                flow.run(scope: rule.name, operation: { vm.toggle(rule, confirmation: $0) },
                         cancel: { vm.cancel(rule.id, confirmation: $0) })
            })
        )
        .toggleStyle(EmberToggleStyle(showsLabel: false))
        .fixedSize()

        return VStack(alignment: .leading, spacing: 10) {
            if finished {
                editTarget
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    editTarget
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
                ZStack(alignment: .topTrailing) {
                    editTarget
                    toggleControl
                }
            }

            if rule.protection?.requiresTierReview == true {
                Text("Review migrated tier")
                    .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.emberText)
            }
            if rule.enabled, FlintSelectionValidation.needsAllowedApps(
                applications: rule.selection.applicationTokens.count, allowList: rule.allowListMode) {
                Label(FlintSelectionIssue.emptyAllowList.message, systemImage: "exclamationmark.triangle")
                    .font(FlintFont.text(12))
                    .foregroundStyle(FlintBrand.danger)
            }
            if case let .skipped(skippedWindow, resumes) = skipEligibility {
                ScheduleSkipBanner(
                    status: ScheduleSkipPresentation.cardStatus(
                        skipped: skippedWindow,
                        resumes: resumes,
                        now: now,
                        timeZone: ruleZone
                    ),
                    spokenStatus: ScheduleSkipPresentation.spokenStatus(
                        skipped: skippedWindow,
                        resumes: resumes,
                        now: now,
                        timeZone: ruleZone
                    ),
                    buttonIdentifier: "schedule.card.cancelSkip"
                ) {
                    executeCancelSkip(rule)
                }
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
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(active
                    ? LinearGradient(stops: [
                        .init(color: FlintBrand.ember.opacity(0.14), location: 0),
                        .init(color: FlintBrand.ember.opacity(0.03), location: 0.55),
                        .init(color: FlintBrand.card, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                    : LinearGradient(colors: [FlintBrand.card, FlintBrand.card], startPoint: .top, endPoint: .bottom))
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(active ? FlintBrand.emberText.opacity(0.65) : FlintBrand.border, lineWidth: active ? 1.5 : 1)
        )
        .contextMenu {
            if !vm.readFailed {
                switch skipEligibility {
                case .eligible:
                    Button {
                        requestSkip(rule)
                    } label: {
                        Label(ScheduleSkipPresentation.skipActionTitle, systemImage: "forward.end")
                    }
                case .skipped:
                    Button {
                        executeCancelSkip(rule)
                    } label: {
                        Label(ScheduleSkipPresentation.cancelSkipActionTitle, systemImage: "arrow.uturn.backward")
                    }
                case .active, .ineligible:
                    EmptyView()
                }
                Button {
                    duplicate(rule)
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }
            }
            Button(role: .destructive) {
                flow.run(scope: rule.name, operation: { vm.delete(rule, confirmation: $0) },
                         cancel: { vm.cancel(rule.id, confirmation: $0) })
            } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func levelLabel(_ level: BreakLevel) -> String {
        switch level {
        case .easy: "Easy"
        case .harder: "Harder"
        case .hardcore: "Hardcore"
        }
    }

    private func scheduleSubtitle(_ rule: FlintScheduleRule, phase: FlintOneShotPhase?) -> String {
        guard let phase else {
            let zone = FlintOneShotCopy.zone(rule)
            let zoneName = zone.identifier == TimeZone.current.identifier ? "" : " · \(zone.identifier)"
            return "\(Self.daysSummary(rule.schedule)) · \(timeRange(rule.schedule))\(zoneName)"
        }
        let zone = FlintOneShotCopy.zone(rule)
        if phase.isFinished { return "One time · \(FlintOneShotCopy.day(phase.window.start, zone: zone)) · finished" }
        return FlintOneShotCopy.summary(phase.window, zone: zone)
    }

    private func pillText(_ rule: FlintScheduleRule, phase: FlintOneShotPhase?,
                          current: Bool, status: FlintRuleProtectionStatus,
                          liveGate: FlintLiveProtectionGate) -> String {
        if let phase {
            if phase.isFinished { return "Finished" }
            if !rule.enabled { return "Off" }
            if let paused = liveGate.scheduleStatePill { return paused }
            if status == .needsAttention { return "Needs attention" }
            let zone = FlintOneShotCopy.zone(rule)
            if phase.isActive { return "Active until \(FlintOneShotCopy.time(phase.window.end, zone: zone))" }
            return "Starts \(FlintOneShotCopy.dayAndTime(phase.window.start, zone: zone))"
        }
        if !rule.enabled { return "Off" }
        if let paused = liveGate.scheduleStatePill { return paused }
        if status == .needsAttention { return "Needs attention" }
        if current, let end = vm.timeline[rule]?.current?.end {
            return "Active until \(FlintDisplayText.clockTime(end))"
        }
        if rule.protection?.queuedChange != nil || rule.protection?.pendingEditDelay != nil { return "Change pending" }
        guard let next = vm.timeline[rule]?.next?.start else { return "Check schedule" }
        let time = FlintDisplayText.clockTime(next)
        if Calendar.current.isDate(next, inSameDayAs: vm.timeline.now) { return "Next today · \(time)" }
        let day = next.formatted(.dateTime.weekday(.abbreviated))
        return "Next \(day) · \(time)"
    }

    private func timeRange(_ s: FlintSchedule) -> String {
        String(format: "%02d:%02d — %02d:%02d", s.startHour, s.startMinute, s.endHour, s.endMinute)
    }

    static func daysSummary(_ s: FlintSchedule) -> String {
        let days = s.daysOfWeek
        if days.isEmpty || days.count == 7 { return "Every day" }
        if days == [2, 3, 4, 5, 6] { return "Weekdays" }
        if days == [1, 7] { return "Sat Sun" }
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let ordered = days.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }
        let labels = ordered.compactMap { weekday in
            names.indices.contains(weekday - 1) ? names[weekday - 1] : nil
        }
        return labels.isEmpty ? "No valid days" : labels.joined(separator: " ")
    }

    private var armFailures: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
            Label("Needs attention", systemImage: "exclamationmark.triangle")
                .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.danger)
            ForEach(Array(vm.armFailures.enumerated()), id: \.element.ruleID) { index, failure in
                Button {
                    editing = vm.rules.first { $0.id == failure.ruleID }
                } label: {
                    FlintRow(title: FlintDisplayText.trimmedName(failure.ruleName, fallback: "Schedule"),
                             subtitle: failure.message, chevron: true,
                             showsDivider: index < vm.armFailures.count - 1)
                }
                .buttonStyle(.plain)
            }
            Text("These schedules are switched on but their last arming attempt failed. Tap one to fix its window or selection.")
                .font(FlintFont.text(12))
                .foregroundStyle(FlintBrand.stone)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Usage cooldowns (grouped by exact use/lock timing, individual rows, direct navigation)

    private var usageCooldownsSection: some View {
        let grouped = FlintUsageCooldownTimingGroup.group(cooldownRules)
        let trailing = HStack(spacing: 6) {
            Text(cooldownReadFailed ? "Unavailable" : cooldownRules.isEmpty ? "Set up" : "All (\(cooldownRules.count))")
                .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.emberText)
                .fixedSize(horizontal: false, vertical: true)
            FlintChevron()
        }
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink { UsageCooldownsView(auth: auth, readRecoveryGate: readRecoveryGate) } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text("Usage cooldowns").flintSection().accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        trailing
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Usage cooldowns").flintSection().accessibilityAddTraits(.isHeader)
                        trailing
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if cooldownReadFailed {
                RuleReadFailureCard(list: .cooldowns, retry: refresh)
            } else if grouped.isEmpty {
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    Text("No usage cooldowns yet")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                    Text("Time adds up across visits. When you reach the limit, the app is blocked until the cooldown ends.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                    NavigationLink { UsageCooldownsView(auth: auth, openAddOnAppear: true, readRecoveryGate: readRecoveryGate) } label: {
                        Text("Add a usage cooldown")
                    }
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .padding(.top, 8)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(grouped) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.heading)
                                .flintEyebrow(FlintBrand.mist)
                                .padding(.horizontal, 4)
                                .accessibilityLabel(group.spokenHeading)
                                .accessibilityAddTraits(.isHeader)

                            VStack(spacing: 0) {
                                ForEach(Array(group.rules.enumerated()), id: \.element.id) { index, rule in
                                    NavigationLink {
                                        UsageCooldownsView(auth: auth, initialEditingRuleID: rule.id, readRecoveryGate: readRecoveryGate)
                                    } label: {
                                        cooldownSummaryRow(rule, showDivider: index < group.rules.count - 1)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
                        }
                    }
                }
            }
        }
    }

    private func cooldownSummaryRow(_ rule: FlintUsageCooldownRule, showDivider: Bool) -> some View {
        let status = cooldownStatuses[rule.id]
        let rowState = FlintUsageCooldownRowState.resolve(rule: rule, status: status, liveGate: liveGate)
        let selection = (try? JSONDecoder().decode(FamilyActivitySelection.self, from: rule.selectionData))
            ?? FamilyActivitySelection()
        let total = selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Usage cooldown")

        let stateColor: Color = switch rowState.tone {
        case .active: FlintBrand.emberText
        case .issue: FlintBrand.danger
        case .metering: FlintBrand.mist
        case .off: FlintBrand.stone
        }

        return HStack(spacing: 12) {
            if !selection.flintPickedTargets.isEmpty {
                FlintAppIconStack(
                    targets: selection.flintPickedTargets,
                    size: 32,
                    border: FlintBrand.card,
                    limit: 1,
                    resting: rowState.tone == .active,
                    totalCount: total
                )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(rowState.tone == .active ? FlintBrand.ember.opacity(0.16) : (rowState.tone == .issue ? FlintBrand.danger.opacity(0.14) : FlintBrand.bone(0.06)))
                    Image(systemName: rowState.tone == .active ? "lock.fill" : (rowState.tone == .issue ? "exclamationmark.triangle" : "timer"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(stateColor)
                }
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(rule.enabled ? FlintBrand.bone : FlintBrand.faint)
                    .fixedSize(horizontal: false, vertical: true)
                Text(rowState.badgeText)
                    .font(FlintFont.text(13, weight: rowState.tone == .active || rowState.tone == .issue ? .semibold : .regular, relativeTo: .subheadline))
                    .foregroundStyle(stateColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            FlintChevron()
        }
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .overlay(alignment: .bottom) {
            if showDivider { FlintHairline() }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlintVoiceOverCopy.cooldownRow(rawName: rule.name, state: rowState, itemCount: total))
        .accessibilityHint("Opens usage cooldown")
    }

    // MARK: Limits (daily time limits)

    private var limitsSection: some View {
        let loadedLimits = limits ?? []
        let trailing = HStack(spacing: 6) {
            Text(limitReadFailed ? "Unavailable" : loadedLimits.isEmpty ? "Set up" : "All (\(loadedLimits.count))")
                .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.emberText)
                .fixedSize(horizontal: false, vertical: true)
            FlintChevron()
        }
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink { LimitsView() } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text("Limits").flintSection().accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        trailing
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Limits").flintSection().accessibilityAddTraits(.isHeader)
                        trailing
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if limitReadFailed {
                RuleReadFailureCard(list: .timeLimits, retry: refresh)
            } else if loadedLimits.isEmpty {
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    Text("No daily time limits yet")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                    Text("Cap total daily minutes for an app, category, or site, then rest it until tomorrow.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                    NavigationLink { LimitsView(destination: .create) } label: {
                        Text("Add a limit")
                    }
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .padding(.top, 8)
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(loadedLimits) { limit in
                        NavigationLink { LimitsView(destination: .edit(limit.id)) } label: { limitCard(limit) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func limitCard(_ limit: FlintLimitRule) -> some View {
        let total = limit.selection.applicationTokens.count + limit.selection.categoryTokens.count + limit.selection.webDomainTokens.count
        let displayName = FlintDisplayText.trimmedName(limit.name, fallback: "Daily limit")
        return HStack(spacing: 12) {
            if total > 0 {
                FlintAppIconStack(
                    targets: limit.selection.flintPickedTargets,
                    size: 32,
                    border: FlintBrand.card,
                    limit: 2,
                    totalCount: total
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(limit.enabled ? FlintBrand.bone : FlintBrand.faint)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(limit.thresholdMinutes) min/day · \(limit.enabled ? levelLabel(limit.breakLevel) : "Off")")
                    .font(FlintFont.text(13, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            FlintChevron()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        .accessibilityElement(children: .combine)
    }

    // MARK: Groups (1 full width, 2 equal columns >= 160pt, or list at accessibility sizes)

    private func groupsSection(usableWidth: CGFloat) -> some View {
        let columns = FlintGroupsGridLayout.columnCount(
            groupCount: groups.count,
            availableWidth: usableWidth,
            accessibilitySize: typeSize.isAccessibilitySize
        )
        return VStack(alignment: .leading, spacing: 12) {
            Text("Groups")
                .flintSection()
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns),
                spacing: 12
            ) {
                ForEach(groups) { group in
                    NavigationLink { AppsListView() } label: {
                        groupCard(group, fullWidth: columns == 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(FlintDisplayText.trimmedName(group.name, fallback: "Group")), \(FlintDisplayText.itemCount(group.itemCount))")
                }
            }
        }
    }

    private func groupCard(_ group: FlintAppGroup, fullWidth: Bool) -> some View {
        let displayName = FlintDisplayText.trimmedName(group.name, fallback: "Group")
        return Group {
            if fullWidth {
                HStack(spacing: 14) {
                    FlintFolderTile(targets: group.selection.flintPickedTargets, size: 56, corner: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayName)
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(FlintDisplayText.itemCount(group.itemCount))
                            .font(FlintFont.text(13, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.mist)
                    }
                    Spacer(minLength: 8)
                    FlintChevron()
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    FlintFolderTile(targets: group.selection.flintPickedTargets, size: 64, corner: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName)
                            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                            .lineLimit(2)
                        Text(FlintDisplayText.itemCount(group.itemCount))
                            .font(FlintFont.text(12, relativeTo: .caption))
                            .foregroundStyle(FlintBrand.mist)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    // MARK: Also + templates

    private var sleepSubtitle: String {
        guard let sleep else { return "Saved settings unavailable" }
        guard sleep.enabled else { return "Off" }
        return "\(FlintTodaySchedule.clock(sleep.schedule.startHour, sleep.schedule.startMinute)) — \(FlintTodaySchedule.clock(sleep.schedule.endHour, sleep.schedule.endMinute))"
    }

    private var alsoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Also")
                .flintSection()
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                NavigationLink { OpenLimitsView() } label: {
                    FlintRow(
                        title: "Open limits",
                        subtitle: openLimitSubtitle,
                        chevron: true
                    )
                }
                .buttonStyle(.plain)

                NavigationLink { SleepModeView() } label: {
                    if #available(iOS 17.4, *) {
                        FlintRow(title: "Sleep", subtitle: sleepSubtitle, chevron: true)
                    } else {
                        FlintRow(title: "Sleep", subtitle: sleepSubtitle, chevron: true, showsDivider: false)
                    }
                }
                .buttonStyle(.plain)

                if #available(iOS 17.4, *) {
                    NavigationLink { InstagramPresetView() } label: {
                        FlintRow(
                            title: "Instagram preset",
                            subtitle: "5 minutes on · 25 minutes off · nightly block",
                            chevron: true,
                            showsDivider: false
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        }
    }

    private var templatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start from a template")
                .flintSection()
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(FlintRoutinePreset.library.enumerated()), id: \.element.id) { index, preset in
                    Button { startingTemplate = preset } label: {
                        FlintRow(title: preset.name, subtitle: preset.description, chevron: true,
                                 showsDivider: index < FlintRoutinePreset.library.count - 1)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        }
    }
}

/// Add / edit a schedule rule. `asNew: true` treats `rule` as a prefilled draft (a routine
/// template): the editor titles itself "Schedule" and mints a fresh id on save instead of
/// overwriting the draft's throwaway id.
struct ScheduleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private let copiedBlockList: Bool
    private let copiedFromSchedule: Bool
    private let existingID: String?
    private let existingEnabled: Bool
    private let original: FlintScheduleRule?
    private let projection: FlintScheduleProjection?
    private let onSave: (FlintScheduleRule, FlintRuleConfirmation?) -> FlintRuleMutationResult
    private let onDelete: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)?
    private let onDuplicate: ((FlintScheduleRule) -> Void)?
    private let onSkipNext: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)?
    private let onCancelSkip: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)?
    @StateObject private var flow = RuleMutationFlow()

    @State private var mode: ScheduleMode
    @State private var name: String
    @State private var days: Set<Int>
    @State private var date: Date
    @State private var start: Date
    @State private var end: Date
    @State private var breakLevel: BreakLevel
    @State private var allowList: Bool
    @State private var selection: FamilyActivitySelection
    @State private var showPicker = false
    @State private var editingTime: TimeField?
    @State private var showSkipConfirmation = false
    @StateObject private var deletionGuard = RuleDeletionGuardMonitor()
    @State private var showDeletionGuardSheet = false
    @Environment(\.scenePhase) private var scenePhase

    private enum TimeField: Identifiable { case start, end; var id: Self { self } }

    private enum ScheduleMode: Hashable { case repeats, oneTime }

    private let zone: TimeZone

    init(rule: FlintScheduleRule?, asNew: Bool = false, copiedFromSchedule: Bool = false,
         initialSelection: FamilyActivitySelection? = nil,
         projection: FlintScheduleProjection? = nil,
         onSave: @escaping (FlintScheduleRule, FlintRuleConfirmation?) -> FlintRuleMutationResult,
         onDelete: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)? = nil,
         onDuplicate: ((FlintScheduleRule) -> Void)? = nil,
         onSkipNext: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)? = nil,
         onCancelSkip: ((FlintRuleConfirmation?) -> FlintRuleMutationResult)? = nil) {
        self.copiedBlockList = rule == nil && initialSelection != nil
        self.copiedFromSchedule = asNew && copiedFromSchedule
        self.existingID = asNew ? nil : rule?.id
        self.existingEnabled = rule?.enabled ?? true
        self.original = asNew ? nil : rule
        self.projection = asNew ? nil : projection
        self.onSave = onSave
        self.onDelete = asNew ? nil : onDelete
        self.onDuplicate = asNew ? nil : onDuplicate
        self.onSkipNext = asNew ? nil : onSkipNext
        self.onCancelSkip = asNew ? nil : onCancelSkip
        let zone = rule?.protection.flatMap { TimeZone(identifier: $0.timeZoneID) } ?? .current
        self.zone = zone
        var savedCalendar = Calendar(identifier: .gregorian)
        savedCalendar.timeZone = zone
        let now = Date()
        _mode = State(initialValue: rule?.oneShot == nil ? .repeats : .oneTime)
        _name = State(initialValue: rule?.name ?? "")
        _days = State(initialValue: ScheduleDraftDays.editing(rule?.schedule.daysOfWeek ?? []))
        _breakLevel = State(initialValue: rule?.breakLevel ?? .easy)
        _allowList = State(initialValue: rule?.allowListMode ?? false)
        _selection = State(initialValue: rule?.selection ?? initialSelection ?? FamilyActivitySelection())
        if let window = rule?.oneShot {
            _date = State(initialValue: savedCalendar.startOfDay(for: window.start))
            _start = State(initialValue: ScheduleDraftTime.value(of: window.start, in: savedCalendar))
            _end = State(initialValue: ScheduleDraftTime.value(of: window.end, in: savedCalendar))
        } else {
            _date = State(initialValue: savedCalendar.startOfDay(for: now))
            _start = State(initialValue: ScheduleDraftTime.value(hour: rule?.schedule.startHour ?? 9,
                                                                  minute: rule?.schedule.startMinute ?? 0))
            _end = State(initialValue: ScheduleDraftTime.value(hour: rule?.schedule.endHour ?? 17,
                                                                minute: rule?.schedule.endMinute ?? 0))
        }
    }

    private var oneShotCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private var isOneTime: Bool { mode == .oneTime }
    private var showsModeControl: Bool { original == nil }

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            VStack(spacing: 0) {
                FlintEditorHeader(
                    title: "Schedule",
                    canSave: canSave,
                    disabledHint: saveDisabledHint,
                    onCancel: { dismiss() },
                    onSave: { save() }
                )
                .padding(.top, 14)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Name").font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist)
                            TextField("", text: $name, prompt: Text("Laser Focus").foregroundColor(FlintBrand.faint))
                                .accessibilityLabel("Name")
                                .font(FlintFont.text(28, weight: .bold, relativeTo: .title))
                                .tracking(-0.5)
                                .foregroundStyle(FlintBrand.bone)
                                .frame(minHeight: 44)
                                .overlay(alignment: .bottom) { FlintHairline(opacity: 0.2) }
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 16)

                        if copiedFromSchedule {
                            ScheduleDuplicateDraftNote()
                                .padding(.horizontal, 4)
                                .padding(.top, 10)
                        }

                        if showsModeControl {
                            FlintSegmented(options: [(ScheduleMode.repeats, "Repeats"), (.oneTime, "One time")],
                                           selection: modeSelection)
                                .padding(.top, 18)
                        }

                        if isOneTime {
                            dateCard.padding(.top, 14)
                        }

                        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                            timeCard("Starts", start) { editingTime = .start }
                            timeCard("Ends", end) { editingTime = .end }
                        }
                        .padding(.top, isOneTime ? 10 : 18)

                        if isOneTime {
                            oneShotNotes
                        } else {
                            weeklyTiming
                        }

                        Button { showPicker = true } label: {
                            let headerTitle = Text(allowList ? "Allow" : "Block")
                                .font(FlintFont.text(14, weight: .semibold))
                                .foregroundStyle(FlintBrand.bone)
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) {
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 5) {
                                            headerTitle.fixedSize()
                                            if selectionCount > 0 {
                                                Text("· \(selectionSummary)")
                                                    .font(FlintFont.text(14, weight: .medium))
                                                    .foregroundStyle(FlintBrand.mist)
                                                    .fixedSize()
                                            }
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            headerTitle.fixedSize(horizontal: false, vertical: true)
                                            if selectionCount > 0 {
                                                Text(selectionSummary)
                                                    .font(FlintFont.text(14, weight: .medium))
                                                    .foregroundStyle(FlintBrand.mist)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    Spacer(minLength: 8)
                                    FlintChevron()
                                }
                                if selectionCount == 0 {
                                    Text(allowList ? "Tap to choose allowed apps" : "Tap to choose what rests with Apple’s picker")
                                        .font(FlintFont.text(12))
                                        .foregroundStyle(FlintBrand.mist)
                                } else {
                                    FlintAppIconStack(
                                        targets: displayedSelection.flintPickedTargets,
                                        size: 32,
                                        border: FlintBrand.card,
                                        limit: 6,
                                        totalCount: selectionCount
                                    )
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
                        .accessibilityLabel(accessibilityPickerLabel)
                        .accessibilityHint("Opens Apple’s picker")
                        .padding(.top, 20)

                        PickerFreezeTip()
                            .padding(.horizontal, 4)
                            .padding(.top, 8)

                        SavedRuleGroup(selection: $selection, context: allowList ? .allowList : .blockList)
                            .padding(.top, 4)

                        if let issue = selectionIssue {
                            Text(issue.message(for: allowList ? .allowList : .blockList))
                                .font(FlintFont.text(13))
                                .foregroundStyle(FlintBrand.danger)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }

                        if copiedBlockList {
                            Text("This schedule blocks the selected apps. Saving it leaves your daily limit unchanged.")
                                .flintSecondary(14)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 12)
                        } else {
                            Toggle(isOn: $allowList) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Allow list").flintRowTitle()
                                    Text(allowList
                                         ? "Only the chosen apps stay open. Include the ones you need, like Phone and Messages."
                                         : "Only the chosen apps stay open").flintSecondary()
                                }
                            }
                            .toggleStyle(EmberToggleStyle())
                            .frame(minHeight: 58)
                            .padding(.top, 8)
                            .overlay(alignment: .bottom) { FlintHairline() }
                        }

                        if allowList {
                            if FlintAllowListGuidance.showsEssentialsGuardrail(
                                allowListMode: allowList,
                                allowedAppCount: selection.applicationTokens.count
                            ) {
                                AllowListEssentialsGuardrail()
                                    .padding(.top, 10)
                            }
                            Text(Self.allowListSafariNote)
                                .flintSecondary(12)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }

                        Text("Break level")
                            .font(FlintFont.text(14, weight: .semibold))
                            .foregroundStyle(FlintBrand.bone)
                            .padding(.horizontal, 4)
                            .padding(.top, 20)
                            .accessibilityAddTraits(.isHeader)
                        FlintSegmented(options: [(BreakLevel.easy, "Easy"), (.harder, "Harder"), (.hardcore, "Hardcore")],
                                       selection: $breakLevel)
                            .padding(.top, 10)
                        Text(levelNote)
                            .flintSecondary()
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 10)
                            .padding(.horizontal, 4)

                        if let original, !original.allowListMode, !allowList, original.selection == selection {
                            RuleCompanion(source: .schedule(original)).padding(.top, 16)
                        }

                        if let original, onSkipNext != nil || onCancelSkip != nil {
                            editorSkipSection(for: original)
                                .padding(.top, 16)
                        }

                        if let original, let onDuplicate {
                            ScheduleDuplicateButton {
                                onDuplicate(original)
                                dismiss()
                            }
                            .padding(.top, 16)
                        }

                        if let onDelete, let existingID {
                            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? (original?.name ?? "Schedule") : name
                            RuleDeletionActionRow(
                                presentation: deletionGuard.presentation(
                                    itemName: displayName,
                                    itemType: "schedule",
                                    stableID: existingID
                                )
                            ) {
                                if deletionGuard.status == .allowed {
                                    flow.run(scope: displayName, operation: onDelete,
                                        cancel: { ticket in FlintSchedulesController().cancelPendingChange(existingID, confirmation: ticket) },
                                        onSaved: { dismiss() })
                                } else {
                                    showDeletionGuardSheet = true
                                }
                            }
                            .padding(.top, 24)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 36)
                }
            }
            .padding(.horizontal, 20)
        }
        .familyActivityPicker(isPresented: $showPicker, selection: $selection)
        .sheet(item: $editingTime) { field in
            TimePickerSheet(title: field == .start ? "Starts" : "Ends",
                            time: field == .start ? $start : $end,
                            timeZone: ScheduleDraftTime.calendar.timeZone)
        }
        .sheet(isPresented: $showDeletionGuardSheet) {
            if let existingID {
                let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (original?.name ?? "Schedule") : name
                RuleDeletionGuardSheet(
                    presentation: deletionGuard.presentation(
                        itemName: displayName,
                        itemType: "schedule",
                        stableID: existingID
                    ),
                    onCheckAgain: {
                        deletionGuard.refresh()
                        if deletionGuard.status == .allowed { showDeletionGuardSheet = false }
                    },
                    onOpenEmergencyPass: { dismiss() },
                    onDismiss: { showDeletionGuardSheet = false }
                )
            }
        }
        .ruleMutationFlow(flow)
        .alert(
            ScheduleSkipPresentation.confirmationTitle,
            isPresented: $showSkipConfirmation
        ) {
            Button(ScheduleSkipPresentation.cancelButtonTitle, role: .cancel) {}
            Button(ScheduleSkipPresentation.confirmButtonTitle) {
                executeEditorSkip()
            }
        } message: {
            if let original,
               case let .eligible(next, resumes) = editorSkipEligibility(for: original) {
                Text(ScheduleSkipPresentation.confirmationMessage(
                    ruleName: original.name,
                    next: next,
                    resumes: resumes,
                    now: Date(),
                    timeZone: zone
                ))
            }
        }
        .onAppear { deletionGuard.refresh() }
        .onChange(of: scenePhase) { if $0 == .active { deletionGuard.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in deletionGuard.refresh() }
        .onChange(of: deletionGuard.status) { status in
            if showDeletionGuardSheet && status == .allowed { showDeletionGuardSheet = false }
        }
    }

    private func timeCard(_ label: String, _ time: Date, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist)
                Text(ScheduleDraftTime.label(time))
                    .font(FlintFont.display(28, relativeTo: .title2))
                    .monospacedDigit()
                    .foregroundStyle(FlintBrand.bone)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(ScheduleDraftTime.label(time))")
    }

    private var dateCard: some View {
        DatePicker(selection: $date, in: earliestDate..., displayedComponents: .date) {
            Text("Date").font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist)
        }
        .datePickerStyle(.compact)
        .environment(\.timeZone, zone)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        .accessibilityLabel("Date, \(FlintOneShotCopy.day(date, zone: zone))")
    }

    private var earliestDate: Date {
        let today = oneShotCalendar.startOfDay(for: Date())
        let saved = original?.oneShot.map { oneShotCalendar.startOfDay(for: $0.start) }
        return min(today, saved ?? today)
    }

    @ViewBuilder private var weeklyTiming: some View {
        Text("Times use \(zone.identifier).")
            .font(FlintFont.text(12)).foregroundStyle(FlintBrand.stone).padding(.top, 6)
        if let issue = draftSchedule.issues.first {
            Text(issue.message).font(FlintFont.text(13)).foregroundStyle(FlintBrand.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        } else if draftSchedule.isOvernight {
            Text("Runs overnight, ending the next morning.").flintSecondary().padding(.top, 8)
        }
        ScheduleWeekdays(days: $days).padding(.top, 20)
    }

    @ViewBuilder private var oneShotNotes: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let window = draftOneShotWindow {
                Text(FlintOneShotCopy.summary(window, zone: zone))
                    .font(FlintFont.text(14, weight: .semibold))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                Text(overnight
                     ? "Ends the next day (\(nextDayLabel)) · lasts \(FlintOneShotCopy.duration(window))"
                     : "Lasts \(FlintOneShotCopy.duration(window))")
                    .font(FlintFont.text(12))
                    .foregroundStyle(FlintBrand.stone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Times use \(zone.identifier).")
                .font(FlintFont.text(12)).foregroundStyle(FlintBrand.stone)
            if let issue = oneShotIssue {
                Text(issue.message)
                    .font(FlintFont.text(13))
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
    }

    private var nextDayLabel: String {
        FlintOneShotCopy.day(oneShotCalendar.date(byAdding: .day, value: 1, to: date) ?? date, zone: zone)
    }

    private var displayedSelection: FamilyActivitySelection { selection.scheduleSelection(allowList: allowList) }

    static let allowListSafariNote =
        "Only individual apps on this list stay open; categories don’t allow the apps inside them. Websites and in-app web pages stay blocked unless you also allow Safari."

    private var accessibilityPickerLabel: String {
        let counts = SelectionCounts(apps: displayedSelection.applicationTokens.count,
                                     categories: displayedSelection.categoryTokens.count,
                                     sites: displayedSelection.webDomainTokens.count)
        let kind = allowList ? "Allow" : "Block"
        if counts.total == 0 {
            return allowList ? "\(kind), choose allowed apps" : "\(kind), choose what rests"
        }
        return "\(kind), \(counts.spokenSummary)"
    }

    private var selectionSummary: String {
        let counts = SelectionCounts(apps: displayedSelection.applicationTokens.count,
                                     categories: displayedSelection.categoryTokens.count,
                                     sites: displayedSelection.webDomainTokens.count)
        return counts.total == 0 ? "nothing yet" : counts.summary
    }

    private var levelNote: String {
        switch breakLevel {
        case .easy: "You can end it whenever you like."
        case .harder: "Ending early takes a wait and confirmation."
        case .hardcore: "Active protection stays until this occurrence ends. Weakening changes can be saved for afterwards. An available Emergency Pass is a separate recovery option."
        }
    }

    private var selectionCount: Int {
        displayedSelection.applicationTokens.count + displayedSelection.categoryTokens.count + displayedSelection.webDomainTokens.count
    }

    private var storedDays: Set<Int>? {
        ScheduleDraftDays.stored(days, original: original?.schedule.daysOfWeek)
    }

    private var draftSchedule: FlintSchedule {
        FlintSchedule(
            daysOfWeek: storedDays ?? days,
            startHour: startMinuteOfDay / 60, startMinute: startMinuteOfDay % 60,
            endHour: endMinuteOfDay / 60, endMinute: endMinuteOfDay % 60
        )
    }

    private var draftOneShotWindow: FlintRuleWindow? {
        let day = oneShotCalendar.dateComponents([.year, .month, .day], from: date)
        return FlintOneShotSchedule.window(year: day.year ?? 0, month: day.month ?? 0, day: day.day ?? 0,
            startMinute: startMinuteOfDay, endMinute: endMinuteOfDay, zone: zone)
    }

    private var startMinuteOfDay: Int {
        ScheduleDraftTime.minutes(start)
    }

    private var endMinuteOfDay: Int {
        ScheduleDraftTime.minutes(end)
    }

    private var oneShotWallMinutes: Int {
        let minutes = (endMinuteOfDay - startMinuteOfDay + FlintSchedule.minutesPerDay) % FlintSchedule.minutesPerDay
        return minutes == 0 ? FlintSchedule.minutesPerDay : minutes
    }

    private var overnight: Bool { endMinuteOfDay <= startMinuteOfDay }

    private var oneShotIssue: FlintOneShotIssue? {
        guard isOneTime else { return nil }
        guard let window = draftOneShotWindow else {
            return oneShotWallMinutes >= FlintSchedule.minutesPerDay ? .tooLong : .unresolvable
        }
        return FlintOneShotSchedule.issue(for: window, now: Date(),
            startChanged: original?.oneShot?.start != window.start)
    }

    private var canSave: Bool {
        guard selectionIssue == nil else { return false }
        return isOneTime ? oneShotIssue == nil : storedDays != nil && draftSchedule.isValid
    }

    private var saveDisabledHint: String? {
        Self.saveDisabledHint(
            selectionIssue: selectionIssue,
            allowList: allowList,
            isOneTime: isOneTime,
            oneShotIssue: oneShotIssue,
            hasStoredDays: storedDays != nil,
            scheduleIssue: draftSchedule.issues.first
        )
    }

    static func saveDisabledHint(
        selectionIssue: FlintSelectionIssue?,
        allowList: Bool,
        isOneTime: Bool,
        oneShotIssue: FlintOneShotIssue?,
        hasStoredDays: Bool,
        scheduleIssue: FlintScheduleIssue?
    ) -> String? {
        if let selectionIssue {
            return selectionIssue.message(for: allowList ? .allowList : .blockList)
        }
        if isOneTime {
            return oneShotIssue?.message
        }
        if !hasStoredDays {
            return "Choose at least one day to save this schedule."
        }
        return scheduleIssue?.message
    }

    private var selectionIssue: FlintSelectionIssue? {
        FlintSelectionValidation.issue(for: selection, context: allowList ? .allowList : .blockList)
    }

    private var modeSelection: Binding<ScheduleMode> {
        Binding(get: { mode }, set: { next in
            mode = next
            guard next == .oneTime, oneShotIssue == .startInPast,
                  let tomorrow = oneShotCalendar.date(byAdding: .day, value: 1, to: date) else { return }
            date = tomorrow
        })
    }

    private func save() {
        guard canSave else { return }
        let window = isOneTime ? draftOneShotWindow : nil
        let rule = FlintScheduleRule(
            id: existingID ?? String(UUID().uuidString.prefix(8)),
            name: name.isEmpty ? "Schedule" : name,
            schedule: window.map { FlintOneShotSchedule.mirrorSchedule(for: $0, zone: zone) } ?? draftSchedule,
            breakLevel: breakLevel,
            selection: selection,
            allowListMode: allowList,
            enabled: existingEnabled,
            protection: original?.protection ?? .init(timeZoneID: zone.identifier),
            oneShot: window,
            skippedOccurrence: isOneTime ? nil : original?.skippedOccurrence
        )
        flow.run(scope: rule.name, operation: { onSave(rule, $0) },
            cancel: { ticket in if let existingID { FlintSchedulesController().cancelPendingChange(existingID, confirmation: ticket) } },
            onSaved: { dismiss() })
    }

    private func editorSkipEligibility(for rule: FlintScheduleRule) -> ScheduleSkipPresentation.Eligibility {
        let resolvedProjection = projection ?? rule.displaySchedule(at: Date())
        return ScheduleSkipPresentation.eligibility(for: rule, projection: resolvedProjection, now: Date())
    }

    @ViewBuilder
    private func editorSkipSection(for rule: FlintScheduleRule) -> some View {
        let now = Date()
        switch editorSkipEligibility(for: rule) {
        case let .eligible(next, resumes):
            if onSkipNext != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if FlintEditDelayStore().readState().isArmedOrUnavailable {
                            executeEditorSkip()
                        } else {
                            showSkipConfirmation = true
                        }
                    } label: {
                        Label {
                            Text(ScheduleSkipPresentation.skipActionTitle)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "forward.end")
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("schedule.editor.skipNext")

                    Text(ScheduleSkipPresentation.editorSubtitle(
                        next: next,
                        resumes: resumes,
                        now: now,
                        timeZone: zone
                    ))
                    .flintSecondary(12)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                }
            }
        case let .skipped(skippedWindow, resumes):
            if let onCancelSkip {
                VStack(alignment: .leading, spacing: 6) {
                    ScheduleSkipBanner(
                        status: ScheduleSkipPresentation.cardStatus(
                            skipped: skippedWindow,
                            resumes: resumes,
                            now: now,
                            timeZone: zone
                        ),
                        spokenStatus: ScheduleSkipPresentation.spokenStatus(
                            skipped: skippedWindow,
                            resumes: resumes,
                            now: now,
                            timeZone: zone
                        ),
                        buttonIdentifier: "schedule.editor.cancelSkip"
                    ) {
                        let displayName = rule.name
                        flow.run(
                            scope: displayName,
                            operation: onCancelSkip,
                            cancel: { ticket in
                                if let existingID {
                                    FlintSchedulesController().cancelPendingChange(existingID, confirmation: ticket)
                                }
                            },
                            onSaved: {
                                UIAccessibility.post(
                                    notification: .announcement,
                                    argument: ScheduleSkipPresentation.skipCancelledAnnouncement(ruleName: displayName)
                                )
                                dismiss()
                            }
                        )
                        if case let .invalid(reason) = flow.result {
                            UIAccessibility.post(notification: .announcement, argument: reason)
                        }
                    }

                    Text("Cancel this skip above if you want to edit the schedule’s times or turn it off.")
                        .flintSecondary(12)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("schedule.editor.skipEditHint")
                }
            }
        case .active:
            Text(ScheduleSkipPresentation.activeUnavailableNote)
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        case .ineligible:
            EmptyView()
        }
    }

    private func executeEditorSkip() {
        guard let original, let onSkipNext else { return }
        let now = Date()
        let resumes: DateInterval? = {
            if case let .eligible(_, r) = editorSkipEligibility(for: original) { return r }
            return nil
        }()
        flow.run(
            scope: original.name,
            operation: onSkipNext,
            cancel: { ticket in
                if let existingID {
                    FlintSchedulesController().cancelPendingChange(existingID, confirmation: ticket)
                }
            },
            onSaved: {
                if case .applied = flow.result {
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: ScheduleSkipPresentation.skipSavedAnnouncement(
                            ruleName: original.name,
                            resumes: resumes,
                            now: now,
                            timeZone: zone
                        )
                    )
                }
                dismiss()
            }
        )
        if case let .invalid(reason) = flow.result {
            UIAccessibility.post(notification: .announcement, argument: reason)
        }
    }
}

/// A wheel time picker in a short adaptive sheet.
struct TimePickerSheet: View {
    let title: String
    @Binding var time: Date
    var timeZone: TimeZone = .current
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            FlintBrand.sheet.ignoresSafeArea()
            VStack(spacing: 8) {
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout())) {
                    Text(title).flintTitle(26)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button("Done") { dismiss() }.buttonStyle(BoneButtonStyle(height: 44))
                }
                .padding(.top, 20)
                DatePicker(title, selection: $time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.timeZone, timeZone)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 24)
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(340), .large])
    }
}

/// Display copy for a date-specific rule. Times are shown in the zone the window was authored in,
/// so a device time-zone change never relabels a saved session (ADR-012 §9).
enum FlintOneShotCopy {
    static func zone(_ rule: FlintScheduleRule) -> TimeZone {
        TimeZone(identifier: rule.protection?.timeZoneID ?? TimeZone.current.identifier) ?? .current
    }

    static func day(_ date: Date, zone: TimeZone) -> String { formatter(zone, "EEE d MMM").string(from: date) }

    static func time(_ date: Date, zone: TimeZone) -> String { formatter(zone, "HH:mm").string(from: date) }

    static func dayAndTime(_ date: Date, zone: TimeZone) -> String {
        "\(day(date, zone: zone)) \(time(date, zone: zone))"
    }

    static func detail(_ window: FlintRuleWindow, zone: TimeZone) -> String {
        "\(day(window.start, zone: zone)) · \(time(window.start, zone: zone)) — \(time(window.end, zone: zone))"
    }

    static func summary(_ window: FlintRuleWindow, zone: TimeZone) -> String {
        "One time · \(detail(window, zone: zone))"
    }

    static func duration(_ window: FlintRuleWindow) -> String {
        duration(seconds: window.end.timeIntervalSince(window.start))
    }

    static func duration(seconds: TimeInterval) -> String {
        let minutes = max(0, Int((seconds / 60).rounded()))
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    private static func formatter(_ zone: TimeZone, _ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.locale = .current
        if format.contains("MMM") { formatter.setLocalizedDateFormatFromTemplate(format) }
        else { formatter.dateFormat = format }
        return formatter
    }
}

struct ScheduleDuplicateDraftNote: View {
    static let copy = "Starts as an independent copy. Saving leaves the original schedule unchanged."

    var body: some View {
        Text(Self.copy)
            .flintSecondary(13)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ScheduleDuplicateButton: View {
    static let title = "Duplicate schedule"
    static let symbolName = "plus.square.on.square"
    static let accessibilityHintCopy = "Opens a new unsaved copy of this saved schedule."

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(Self.title, systemImage: Self.symbolName)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
        .accessibilityHint(Self.accessibilityHintCopy)
    }
}

private extension View {
    @ViewBuilder
    func scheduleDuplicateAccessibilityAction(enabled: Bool, action: @escaping () -> Void) -> some View {
        if enabled {
            self.accessibilityAction(named: Text("Duplicate"), action)
        } else {
            self
        }
    }

    @ViewBuilder
    func scheduleSkipAccessibilityAction(
        eligibility: ScheduleSkipPresentation.Eligibility,
        onSkipNext: @escaping () -> Void,
        onCancelSkip: @escaping () -> Void
    ) -> some View {
        switch eligibility {
        case .eligible:
            self.accessibilityAction(named: Text(ScheduleSkipPresentation.skipActionTitle), onSkipNext)
        case .skipped:
            self.accessibilityAction(named: Text(ScheduleSkipPresentation.cancelSkipActionTitle), onCancelSkip)
        case .active, .ineligible:
            self
        }
    }
}
