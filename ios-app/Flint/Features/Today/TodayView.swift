import SwiftUI
import FamilyControls
import FlintCore

/// Today: protection-first home screen. Shows Screen Time issues first when unauthorized, then
/// current live protection (session -> active schedule -> cooling usage cooldown -> active delayed
/// block), direct guarded actions, focused/resting summary, and quick links to Rules and cooldowns.
struct TodayView: View {
    @ObservedObject var auth: AuthorizationModel
    @ObservedObject var vm: SessionViewModel
    @Binding var showStart: Bool
    var onOpenRules: () -> Void = {}
    var readRecoveryGate: () -> FlintPassRecoveryGate = { FlintPassRecoveryGate.read() }

    @State private var now = Date()
    @State private var rules: [FlintScheduleRule] = []
    @State private var cooldownReadFailed = false
    @State private var cooldownRules: [FlintUsageCooldownRule] = []
    @State private var cooldownStatuses: [FlintUsageCooldownRuleStatus] = []
    @State private var delayedBlock: FlintDelayedBlockStatus?
    @State private var recoveryGate: FlintPassRecoveryGate = .enforcing
    @State private var scheduleReadFailed = false
    @State private var showScheduleDetails = false
    @State private var showEmergencyPass = false
    @State private var showUsageCooldowns = false
    @State private var retry = RetryFeedback()
    @ObservedObject private var history = FocusHistoryModel.shared
    @State private var lastHistoryRefresh = Date.distantPast
    @Environment(\.scenePhase) private var scenePhase
    @State private var health = FlintArmingHealth()
    @State private var observation: FlintProtectionObservation?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var compact: Bool { typeSize.isAccessibilitySize }

    private var liveGate: FlintLiveProtectionGate {
        FlintLiveProtectionGate.evaluate(authorized: auth.status == .approved, recoveryGate: recoveryGate)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let gutter: CGFloat = geometry.size.width <= 380 ? 16 : 20
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header

                        if auth.status != .approved {
                            grantCard
                        }

                        if let message = vm.errorText {
                            errorCard(message)
                        }

                        if let failure = health.scheduleListFailure(readFailed: scheduleReadFailed) {
                            scheduleFailureCard(failure)
                        }

                        nowSection
                        retry.label

                        if auth.status == .approved {
                            primaryAction
                        }

                        metricsRow
                        quickLinksSection
                        upNext
                    }
                    .padding(.horizontal, gutter)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                    .frame(minHeight: geometry.size.height, alignment: .top)
                }
                .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
                .flintTabBarInset()
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showUsageCooldowns) {
                UsageCooldownsView(auth: auth, readRecoveryGate: readRecoveryGate)
            }
            .sheet(isPresented: $showStart) {
                StartFocusSheet(vm: vm) { showStart = false }
            }
            .sheet(isPresented: $showEmergencyPass) {
                EmergencyPassSheet(
                    onKeep: { showEmergencyPass = false },
                    onApplied: {
                        showEmergencyPass = false
                        reloadAll()
                    }
                )
            }
            .task { reloadAll() }
            .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
                let sample = Date()
                readLiveProtection(at: sample)
                refreshHealth(Self.loadEvidence(), at: sample)
            }
            .onChange(of: scenePhase) { phase in
                guard let evidence = Self.handleScenePhase(phase, auth: auth, load: Self.loadEvidence) else { return }
                let sample = Date()
                readLiveProtection(at: sample)
                refreshHealth(evidence, at: sample)
                refreshHistory(at: sample)
            }
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { date in
                now = date
                recoveryGate = readRecoveryGate()
                delayedBlock = FlintDelayedBlockController().status(at: date)
                let controller = FlintUsageCooldownController()
                let saved = controller.rulesIfAvailable()
                cooldownReadFailed = saved == nil
                cooldownRules = saved ?? []
                cooldownStatuses = controller.statuses(for: cooldownRules, at: date)
                if history.summary?.sessions.contains(where: \.isInProgress) == true || date.timeIntervalSince(lastHistoryRefresh) >= 300 {
                    refreshHistory(at: date)
                }
            }
            .task(id: expiryRefreshDate) {
                guard let target = expiryRefreshDate else { return }
                let delay = max(0.1, target.timeIntervalSinceNow)
                let nanos = UInt64(min(delay, 86_400) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { return }
                let sample = Date()
                readLiveProtection(at: sample)
                refreshHealth(Self.loadEvidence(), at: sample)
            }
        }
    }

    // MARK: Header (intrinsic, compact, localized ember glow behind mark only)

    private var header: some View {
        let protectionPill = Self.protectionPill(
            authorized: auth.status == .approved,
            enabledNames: rules.filter(\.enabled).map(\.monitorName),
            health: health,
            observation: observation,
            at: now,
            readFailed: scheduleReadFailed,
            recoveryGate: recoveryGate
        )
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                brandWordmark
                Spacer(minLength: 8)
                statusPillButton(protectionPill)
            }
            VStack(alignment: .leading, spacing: 10) {
                brandWordmark
                statusPillButton(protectionPill)
            }
        }
        .padding(.top, 4)
    }

    private var brandWordmark: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(RadialGradient(
                        colors: [FlintBrand.ember.opacity(0.28), FlintBrand.ember.opacity(0)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 22
                    ))
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                FlintMark(size: 28)
            }
            .frame(width: 32, height: 32)
            Text("Flint")
                .font(FlintFont.text(24, weight: .bold, relativeTo: .title2))
                .tracking(-0.4)
                .foregroundStyle(FlintBrand.bone)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func statusPillButton(_ pill: ProtectionPill) -> some View {
        Button(action: onOpenRules) {
            Self.statusLabel(pill)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.spokenStatus(pill.text))
        .accessibilityHint("Opens Rules")
    }

    // MARK: Primary action

    @ViewBuilder private var primaryAction: some View {
        if vm.active != nil {
            Button {
                // Active sessions present over RootView; when previewed inline, surface Rules for guarded edits.
                onOpenRules()
            } label: {
                Text("View session")
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .buttonStyle(EmberButtonStyle(height: 52))
        } else {
            Button { showStart = true } label: {
                Text("Start focus")
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .buttonStyle(EmberButtonStyle(height: 52))
        }
    }

    // MARK: Current protection

    private var currentSchedule: FlintScheduleRule? {
        FlintTodaySchedule.current(in: rules, at: now)
    }

    private var validatedCoolingStatuses: [FlintUsageCooldownRuleStatus] {
        FlintUsageCooldownSummary.validatedCoolingStatuses(
            rules: cooldownRules,
            statuses: cooldownStatuses
        )
    }

    private var enforcingCoolingStatuses: [FlintUsageCooldownRuleStatus] {
        FlintUsageCooldownSummary.enforcingStatuses(
            rules: cooldownRules,
            statuses: cooldownStatuses,
            liveGate: .enforcing
        )
    }

    private var repairCoolingStatuses: [FlintUsageCooldownRuleStatus] {
        FlintUsageCooldownSummary.repairCoolingStatuses(
            rules: cooldownRules,
            statuses: cooldownStatuses
        )
    }

    private var hasLiveProtectionCandidate: Bool {
        vm.active != nil || currentSchedule != nil || !validatedCoolingStatuses.isEmpty || delayedBlock?.phase.isActive == true
    }

    private var expiryRefreshDate: Date? {
        var extra = FlintExpiryRefreshSchedule.scheduleDeadlines(in: rules, at: now)
        if let end = vm.active?.endsAt { extra.append(end) }
        if let delayed = delayedBlock, delayed.phase.isActive {
            extra.append(delayed.phase.isBlocking ? delayed.blockEnd : delayed.blockStart)
        }
        return FlintExpiryRefreshSchedule.nextRefreshDate(
            now: now,
            recoveryGate: recoveryGate,
            cooldownEnds: FlintUsageCooldownSummary.rawExpiryDates(in: cooldownStatuses),
            additionalDeadlines: extra
        )
    }

    @ViewBuilder private var nowSection: some View {
        if case let .suspendedRecovery(until) = liveGate {
            recoveryNowCard(until: until)
        } else if case .unavailable = liveGate, hasLiveProtectionCandidate {
            unavailableNowCard
        } else if let active = vm.active {
            activeSessionCard(active)
        } else if let current = currentSchedule {
            activeScheduleCard(current)
        } else if let cooling = enforcingCoolingStatuses.first {
            activeCooldownCard(cooling)
        } else if let delayed = delayedBlock, delayed.phase.isActive, !delayed.needsRepair {
            activeDelayedBlockCard(delayed)
        } else if let repairCooling = repairCoolingStatuses.first {
            activeCooldownCard(repairCooling)
        } else if let delayed = delayedBlock, delayed.phase.isActive {
            activeDelayedBlockCard(delayed)
        } else {
            emptyNowCard
        }
    }

    static func recoverySummary(
        until: Date,
        activeSessionName: String? = nil,
        currentScheduleName: String? = nil,
        activeCooldownName: String? = nil
    ) -> String {
        let untilText = FlintDisplayText.clockTime(until)
        if let activeSessionName {
            let name = FlintDisplayText.trimmedName(activeSessionName, fallback: "Focus session")
            return "Emergency Pass is active until \(untilText). \(name) is paused during recovery."
        }
        if let currentScheduleName {
            let name = FlintDisplayText.trimmedName(currentScheduleName, fallback: "Schedule")
            return "Emergency Pass is active until \(untilText). \(name) resumes when recovery ends, if still scheduled."
        }
        if let activeCooldownName {
            let name = FlintDisplayText.trimmedName(activeCooldownName, fallback: "Usage cooldown")
            return "Emergency Pass is active until \(untilText). \(name) is paused during recovery."
        }
        return "Emergency Pass is active until \(untilText). Saved protection resumes automatically when recovery ends, if still scheduled."
    }

    private func recoveryNowCard(until: Date) -> some View {
        let untilText = FlintDisplayText.clockTime(until)
        let pausedSource = Self.recoverySummary(
            until: until,
            activeSessionName: vm.active?.name,
            currentScheduleName: currentSchedule?.name,
            activeCooldownName: FlintUsageCooldownSummary.recoveryCooldownName(
                rules: cooldownRules,
                statuses: cooldownStatuses
            )
        )
        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: "shield.slash",
                title: "Protection paused for recovery",
                subtitle: pausedSource,
                pill: "Until \(untilText)",
                spokenPill: "Paused for recovery until \(untilText)",
                pillStyle: .quiet,
                iconActive: false
            )
            guardedReleaseRow(manageTitle: "Manage in Rules", manageAction: onOpenRules)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today.recovery.card")
    }

    private var unavailableNowCard: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: "exclamationmark.triangle",
                title: "Protection state unavailable",
                subtitle: "Flint can’t verify whether blocking is active or paused for recovery right now. Saved rules were not changed.",
                pill: "Unavailable",
                spokenPill: "Protection state unavailable",
                pillStyle: .quiet,
                iconActive: false
            )
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Button("Check again") {
                        let sample = Date()
                        readLiveProtection(at: sample)
                        refreshHealth(Self.loadEvidence(), at: sample)
                    }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                    Button("Manage in Rules", action: onOpenRules)
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Button("Check again") {
                        let sample = Date()
                        readLiveProtection(at: sample)
                        refreshHealth(Self.loadEvidence(), at: sample)
                    }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                    Button("Manage in Rules", action: onOpenRules)
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                }
            }
            .padding(.top, 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today.unavailable.card")
    }

    private func activeSessionCard(_ active: FlintActiveSession) -> some View {
        let displayName = FlintDisplayText.trimmedName(active.name, fallback: "Focus session")
        if !liveGate.isEnforcing {
            let endSuffix = active.endsAt.map { "until \(FlintDisplayText.clockTime($0)) · " } ?? ""
            return AnyView(
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    liveCardHeader(
                        symbol: "exclamationmark.triangle",
                        title: displayName,
                        subtitle: "Session \(endSuffix)\((liveGate.statusSentence ?? "Paused").lowercased())",
                        pill: liveGate.pausePillText ?? "Paused",
                        spokenPill: liveGate.statusSentence ?? "Paused",
                        pillStyle: .quiet,
                        iconActive: false
                    )
                }
            )
        }
        let targets = active.isAllowList ? availableTargets : (sessionRestingTargets ?? [])
        let totalCount = active.isAllowList ? availableCount : sessionRestingCount
        let pill = active.endsAt.map { _ in "\(SessionView.clock(vm.remaining)) left" }
        return AnyView(FlintEmberCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: "lock.fill",
                title: displayName,
                subtitle: sessionLine(active),
                pill: pill,
                spokenPill: active.endsAt.map { _ in "\(SessionView.spoken(vm.remaining)) left" }
            )
            if active.endsAt != nil {
                progressBar(vm.progress)
            }
            if totalCount > 0 {
                scopeFooterRow(
                    targets: targets,
                    totalCount: totalCount,
                    resting: !active.isAllowList,
                    allowList: active.isAllowList
                )
            }
            secondaryLiveSourcesRows(excludingScheduleID: nil, excludingCooldownID: nil, includeDelayed: true)
            guardedReleaseRow(manageTitle: "Manage in Rules", manageAction: onOpenRules)
        }
        .accessibilityElement(children: .contain))
    }

    private func activeScheduleCard(_ current: FlintScheduleRule) -> some View {
        let displayName = FlintDisplayText.trimmedName(current.name, fallback: "Schedule")
        let picks = current.selection.scheduleSelection(allowList: current.allowListMode)
        let totalCount = Self.selectionTotal(picks)
        if !liveGate.isEnforcing {
            return AnyView(
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    liveCardHeader(
                        symbol: "exclamationmark.triangle",
                        title: displayName,
                        subtitle: "Scheduled until \(scheduleEndText(current)) · \((liveGate.statusSentence ?? "Paused").lowercased())",
                        pill: liveGate.pausePillText ?? "Paused",
                        spokenPill: liveGate.statusSentence ?? "Paused",
                        pillStyle: .quiet,
                        iconActive: false
                    )
                }
            )
        }
        let remaining = timeLeft(current).map { "\($0) left" }
        return AnyView(FlintEmberCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: "lock.fill",
                title: displayName,
                subtitle: activeScheduleDetail(current, totalCount: totalCount),
                pill: remaining,
                spokenPill: remaining
            )
            progressBar(occurrenceProgress(current))
            if totalCount > 0 {
                scopeFooterRow(
                    targets: picks.flintPickedTargets,
                    totalCount: totalCount,
                    resting: !current.allowListMode,
                    allowList: current.allowListMode
                )
            }
            secondaryLiveSourcesRows(excludingScheduleID: current.id, excludingCooldownID: nil, includeDelayed: true)
            guardedReleaseRow(manageTitle: "Manage in Rules", manageAction: onOpenRules)
        }
        .accessibilityElement(children: .contain))
    }

    private func activeCooldownCard(_ cooling: FlintUsageCooldownRuleStatus) -> some View {
        let rule = cooldownRules.first { $0.id == cooling.id }
        let selection = rule.flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0.selectionData) }
            ?? FamilyActivitySelection()
        let totalCount = Self.selectionTotal(selection)
        let card = FlintTodayCooldownCardState.resolve(
            status: cooling,
            itemCount: totalCount,
            at: now,
            liveGate: liveGate
        )
        if card.tone != .active {
            return AnyView(
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    liveCardHeader(
                        symbol: card.symbol,
                        title: card.title,
                        subtitle: card.subtitle,
                        pill: card.pill,
                        spokenPill: card.spokenPill,
                        pillStyle: .quiet,
                        iconActive: false
                    )
                    if card.tone == .issue {
                        secondaryLiveSourcesRows(excludingScheduleID: nil, excludingCooldownID: cooling.id, includeDelayed: true)
                        guardedReleaseRow(manageTitle: "Usage cooldowns", manageAction: { showUsageCooldowns = true })
                    }
                }
                .accessibilityElement(children: .contain)
            )
        }
        return AnyView(FlintEmberCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: card.symbol,
                title: card.title,
                subtitle: card.subtitle,
                pill: card.pill,
                spokenPill: card.spokenPill
            )
            if card.showsRestingScope {
                scopeFooterRow(
                    targets: selection.flintPickedTargets,
                    totalCount: totalCount,
                    resting: true,
                    allowList: false
                )
            }
            secondaryLiveSourcesRows(excludingScheduleID: nil, excludingCooldownID: cooling.id, includeDelayed: true)
            guardedReleaseRow(manageTitle: "Usage cooldowns", manageAction: { showUsageCooldowns = true })
        }
        .accessibilityElement(children: .contain))
    }

    private func activeDelayedBlockCard(_ delayed: FlintDelayedBlockStatus) -> some View {
        let card = FlintDelayedBlockCardState.resolve(status: delayed, at: now, liveGate: liveGate)
        if card.tone != .active {
            return AnyView(
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    liveCardHeader(
                        symbol: card.symbol,
                        title: card.title,
                        subtitle: card.subtitle,
                        pill: card.pill,
                        spokenPill: card.spokenPill,
                        pillStyle: .quiet,
                        iconActive: false
                    )
                    if card.tone == .issue {
                        guardedReleaseRow(manageTitle: "Manage in Rules", manageAction: onOpenRules)
                    }
                }
                .accessibilityElement(children: .contain)
            )
        }
        return AnyView(FlintEmberCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: card.symbol,
                title: card.title,
                subtitle: card.subtitle,
                pill: card.pill,
                spokenPill: card.spokenPill
            )
            secondaryLiveSourcesRows(excludingScheduleID: nil, excludingCooldownID: nil, includeDelayed: false)
            guardedReleaseRow(manageTitle: "Manage in Rules", manageAction: onOpenRules)
        }
        .accessibilityElement(children: .contain))
    }

    private func liveCardHeader(
        symbol: String,
        title: String,
        subtitle: String,
        pill: String?,
        spokenPill: String?,
        pillStyle: FlintStatusPill.Style = .emberStrong,
        iconActive: Bool = true
    ) -> some View {
        let leading = HStack(alignment: .center, spacing: 12) {
            iconTile(symbol: symbol, active: iconActive)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(FlintFont.text(17, weight: .bold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) {
                leading
                Spacer(minLength: 8)
                if let pill {
                    FlintStatusPill(text: pill, style: pillStyle)
                        .accessibilityLabel(spokenPill ?? pill)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                leading
                if let pill {
                    FlintStatusPill(text: pill, style: pillStyle)
                        .accessibilityLabel(spokenPill ?? pill)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func secondaryLiveSourcesRows(
        excludingScheduleID: String?,
        excludingCooldownID: String?,
        includeDelayed: Bool
    ) -> some View {
        let extraSchedules = rules.filter {
            $0.enabled && $0.id != excludingScheduleID && FlintTodaySchedule.current(in: [$0], at: now) != nil
        }
        let extraEnforcingCooldowns = enforcingCoolingStatuses.filter { $0.id != excludingCooldownID }
        let extraRepairCooldowns = repairCoolingStatuses.filter { $0.id != excludingCooldownID }
        let showDelayed = includeDelayed && delayedBlock?.phase.isActive == true

        if !extraSchedules.isEmpty || !extraEnforcingCooldowns.isEmpty || !extraRepairCooldowns.isEmpty || showDelayed {
            VStack(alignment: .leading, spacing: 6) {
                FlintHairline()
                    .padding(.vertical, 2)
                ForEach(extraSchedules) { rule in
                    secondarySourceRow(
                        icon: "lock.fill",
                        text: "\(FlintDisplayText.trimmedName(rule.name, fallback: "Schedule")) · active until \(scheduleEndText(rule))"
                    )
                }
                ForEach(extraEnforcingCooldowns) { item in
                    let until = item.cooldownEnd.map(FlintDisplayText.clockTime) ?? ""
                    secondarySourceRow(
                        icon: "timer",
                        text: "\(FlintDisplayText.trimmedName(item.name, fallback: "Cooldown")) · cooling until \(until)"
                    )
                }
                ForEach(extraRepairCooldowns) { item in
                    secondarySourceRow(
                        icon: "exclamationmark.triangle",
                        text: "\(FlintDisplayText.trimmedName(item.name, fallback: "Cooldown")) · needs check",
                        isIssue: true
                    )
                }
                if let delayed = delayedBlock, showDelayed {
                    let delayedState = FlintDelayedBlockCardState.resolve(status: delayed, at: now, liveGate: liveGate)
                    secondarySourceRow(
                        icon: delayedState.secondaryIcon,
                        text: delayedState.secondarySummary,
                        isIssue: delayedState.tone != .active
                    )
                }
            }
        }
    }

    private func secondarySourceRow(icon: String, text: String, isIssue: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isIssue ? FlintBrand.danger : FlintBrand.emberText)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(text)
                .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func guardedReleaseRow(manageTitle: String, manageAction: @escaping () -> Void) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Button(manageTitle, action: manageAction)
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                Button("Emergency Pass") { showEmergencyPass = true }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                Button(manageTitle, action: manageAction)
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                Button("Emergency Pass") { showEmergencyPass = true }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
            }
        }
        .padding(.top, 2)
    }

    private func scopeFooterRow(
        targets: [PickedTarget],
        totalCount: Int,
        resting: Bool,
        allowList: Bool
    ) -> some View {
        let stack = FlintAppIconStack(
            targets: targets,
            size: 36,
            border: FlintBrand.card,
            limit: 5,
            resting: resting,
            totalCount: totalCount
        )
        let label = Text(allowList ? "Allowing \(FlintDisplayText.itemCount(totalCount))" : FlintDisplayText.itemCount(totalCount))
            .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
            .foregroundStyle(FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                stack
                Spacer(minLength: 8)
                label
            }
            VStack(alignment: .leading, spacing: 8) {
                stack
                label
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(allowList ? "Allowing \(FlintDisplayText.itemCount(totalCount))" : "\(FlintDisplayText.itemCount(totalCount)) resting")
    }

    private func scheduleFailureCard(_ failure: String) -> some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            Text(scheduleReadFailed ? "Saved schedules are unavailable." : "Schedules need attention.")
                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.bone)
            DisclosureGroup("Details", isExpanded: $showScheduleDetails) {
                Text(failure)
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
                #if DEBUG
                retry.diagnosticText
                #endif
            }
            .tint(FlintBrand.emberText)
            Button("Try again") {
                #if DEBUG
                let details = FlintStorageDiagnostics.capture { retryScheduleRead() }
                if health.scheduleListFailure(readFailed: scheduleReadFailed) != nil {
                    retry.storageDetails = details
                }
                #else
                retryScheduleRead()
                #endif
                showScheduleDetails = true
                retry.report(Self.retryOutcome(readFailed: scheduleReadFailed, health: health))
            }
            .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
        }
    }

    private var emptyNowCard: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 6) {
                Text(headline)
                    .font(FlintFont.text(17, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subline)
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Metrics strip (Focused today | Resting now)

    @ViewBuilder private var metricsRow: some View {
        let focused = focusedToday
        let resting = uniqueRestingSummary
        if focused != nil || resting.totalCount > 0 {
            let layout = compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                layout {
                    if let focused {
                        metricColumn(
                            value: FocusHistoryText.duration(focused),
                            label: "Focused today"
                        )
                    }
                    if focused != nil && resting.totalCount > 0 && !compact {
                        Rectangle().fill(FlintBrand.border).frame(width: 1, height: 34)
                    }
                    if resting.totalCount > 0 {
                        restingMetricColumn(targets: resting.targets, totalCount: resting.totalCount)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(statsSpoken)
        }
    }

    private func metricColumn(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(FlintFont.display(24, relativeTo: .title2))
                .monospacedDigit()
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .font(FlintFont.text(12, weight: .semibold, relativeTo: .caption))
                .foregroundStyle(FlintBrand.mist)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func restingMetricColumn(targets: [PickedTarget], totalCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !targets.isEmpty {
                FlintAppIconStack(
                    targets: targets,
                    size: 24,
                    border: FlintBrand.card,
                    limit: 3,
                    resting: false,
                    totalCount: totalCount
                )
            } else {
                Text("\(totalCount)")
                    .font(FlintFont.display(24, relativeTo: .title2))
                    .monospacedDigit()
                    .foregroundStyle(FlintBrand.bone)
            }
            Text(targets.isEmpty ? "Resting now" : "Resting now · \(FlintDisplayText.itemCount(totalCount))")
                .font(FlintFont.text(12, weight: .semibold, relativeTo: .caption))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Quick links (Rules & Usage cooldowns directly reachable from Today)

    private var quickLinksSection: some View {
        VStack(spacing: 0) {
            Button(action: onOpenRules) {
                FlintRow(
                    title: "Rules",
                    subtitle: rulesSummarySubtitle,
                    chevron: true,
                    minHeight: 54
                )
            }
            .buttonStyle(.plain)

            NavigationLink { UsageCooldownsView(auth: auth, readRecoveryGate: readRecoveryGate) } label: {
                FlintRow(
                    title: "Usage cooldowns",
                    subtitle: cooldownsSummarySubtitle,
                    chevron: true,
                    minHeight: 54,
                    showsDivider: false
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    private var rulesSummarySubtitle: String {
        FlintDisplayText.schedulesSummary(
            enabledCount: rules.filter(\.enabled).count,
            totalCount: rules.count
        )
    }

    private var cooldownsSummarySubtitle: String {
        if cooldownReadFailed { return "Saved cooldowns unavailable" }
        return FlintUsageCooldownSummary.quickLinkSubtitle(
            rules: cooldownRules,
            statuses: cooldownStatuses,
            liveGate: liveGate
        )
    }

    // MARK: Up next

    @ViewBuilder private var upNext: some View {
        let next = upcoming(limit: 2)
        if !next.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Up next").flintSection().accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: onOpenRules) {
                        Text("All rules")
                            .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.emberText)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
                VStack(spacing: 10) {
                    ForEach(next, id: \.id) { rule in
                        nextRow(rule)
                    }
                }
            }
        }
    }

    private func nextRow(_ rule: FlintScheduleRule) -> some View {
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Schedule")
        let nextTime = nextTimeText(rule)
        return Button(action: onOpenRules) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    nextRowLeading(rule: rule, displayName: displayName)
                    Spacer(minLength: 8)
                    if let nextTime {
                        FlintStatusPill(text: nextTime, style: .quiet)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    nextRowLeading(rule: rule, displayName: displayName)
                    if let nextTime {
                        FlintStatusPill(text: nextTime, style: .quiet)
                    }
                }
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Rules")
    }

    private func nextRowLeading(rule: FlintScheduleRule, displayName: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: rule.id == SleepModeController.nightRuleID ? "moon" : "calendar")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(FlintBrand.mist)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                Text(ruleLine(rule))
                    .font(FlintFont.text(13, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Authorization & Error cards

    private var grantCard: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Screen Time access needed", systemImage: "exclamationmark.triangle")
                    .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.emberText)
                Text("Flint needs Screen Time access to rest your apps. Nothing leaves this phone.")
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("today.authorization.explanation")
                AuthorizationControls(auth: auth, identifierPrefix: "today.authorization")
            }
        }
    }

    private func errorCard(_ message: String) -> some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
            Text(message)
                .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("today.session.error")
    }

    // MARK: Shared visual helpers

    private func progressBar(_ progress: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(FlintBrand.border).frame(height: 5)
                Capsule()
                    .fill(FlintBrand.emberText)
                    .frame(width: max(6, geo.size.width * min(1, max(0, progress))), height: 5)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    private func iconTile(symbol: String, active: Bool) -> some View {
        ZStack {
            Circle().fill(FlintBrand.ember.opacity(active ? 0.18 : 0.10))
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(FlintBrand.emberText)
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    // MARK: Data & presentation contracts (preserved verbatim for existing tests)

    typealias ProtectionPill = (text: String, tint: Color, dot: Color?, icon: String?)

    static func statusLabel(_ pill: ProtectionPill) -> some View {
        FlintDotPill(text: pill.text, tint: pill.tint, dot: pill.dot, icon: pill.icon, allowsWrapping: true)
    }

    static func spokenStatus(_ text: String) -> String {
        switch text {
        case "Not verified": return "Schedule protection not verified."
        case "Setup needed": return "Screen Time setup needed."
        case "Needs attention": return "Protection needs attention."
        case "Recovery active": return "Protection suspended for recovery."
        case "State unavailable": return "Protection state unavailable."
        default: return text
        }
    }

    static func protectionPill(
        authorized: Bool, enabledNames: [String], health: FlintArmingHealth,
        observation: FlintProtectionObservation?, at now: Date, readFailed: Bool = false,
        recoveryGate: FlintPassRecoveryGate = .enforcing
    ) -> ProtectionPill {
        guard authorized else {
            return ("Setup needed", FlintBrand.emberText, FlintBrand.ember, "exclamationmark.triangle")
        }
        switch recoveryGate {
        case .suspended:
            return ("Recovery active", FlintBrand.emberText, FlintBrand.stone, nil)
        case .unavailable:
            return ("State unavailable", FlintBrand.emberText, FlintBrand.danger, nil)
        case .enforcing:
            break
        }
        let statuses = enabledNames.map { name in
            FlintRuleProtectionStatus.status(enabled: true, activityName: name, domain: "schedules",
                health: health, observation: observation, at: now, authorized: authorized)
        }
        if readFailed || !health.isHealthy || statuses.contains(.needsAttention) {
            return ("Needs attention", FlintBrand.emberText, FlintBrand.danger, nil)
        }
        let count = enabledNames.count
        guard count > 0 else {
            return ("No enabled schedules", FlintBrand.mist, FlintBrand.stone, nil)
        }
        guard statuses.allSatisfy({ $0 == .registered }) else {
            return ("Not verified", FlintBrand.emberText, FlintBrand.stone, nil)
        }
        // Registration can predate a regrant. It cannot prove live blocking.
        return ("\(count) \(count == 1 ? "schedule" : "schedules") enabled", FlintBrand.bone, FlintBrand.ember, nil)
    }

    private static func selectionTotal(_ selection: FamilyActivitySelection) -> Int {
        selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
    }

    private var availableTargets: [PickedTarget] {
        vm.activeSelection?.scheduleSelection(allowList: true).flintPickedTargets ?? []
    }

    private var availableCount: Int {
        vm.activeSelection.map { Self.selectionTotal($0.scheduleSelection(allowList: true)) } ?? 0
    }

    private var sessionRestingTargets: [PickedTarget]? {
        guard let active = vm.active, !active.isAllowList else { return nil }
        let targets = vm.activeSelection?.flintPickedTargets ?? []
        return targets.isEmpty ? nil : targets
    }

    private var sessionRestingCount: Int {
        guard let active = vm.active, !active.isAllowList else { return 0 }
        return vm.activeSelection.map(Self.selectionTotal) ?? 0
    }

    private var focusedToday: TimeInterval? {
        guard let summary = history.summary,
              summary.availability == .value || summary.availability == .degraded else { return nil }
        return FocusHistoryText.total(Array(summary.days.suffix(1)))
    }

    /// Unique resting items across all currently active block-list sources (session, schedules, cooling cooldowns).
    /// Gated on live authorization and recovery so paused or recovering states never claim resting apps,
    /// and unions app, category, and web domain tokens so overlapping selections never inflate counts.
    private var uniqueRestingSummary: (targets: [PickedTarget], totalCount: Int) {
        guard liveGate.isEnforcing else { return ([], 0) }
        var selections: [FamilyActivitySelection] = []

        if let active = vm.active, !active.isAllowList, let selection = vm.activeSelection {
            selections.append(selection)
        }
        for rule in rules where rule.enabled && !rule.allowListMode && FlintTodaySchedule.current(in: [rule], at: now) != nil {
            selections.append(rule.selection)
        }
        let coolingIDs = FlintUsageCooldownSummary.enforcingIDs(
            rules: cooldownRules,
            statuses: cooldownStatuses,
            liveGate: liveGate
        )
        for rule in cooldownRules where coolingIDs.contains(rule.id) {
            if let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: rule.selectionData) {
                selections.append(selection)
            }
        }
        return FlintSelectionUnion.uniqueSummary(from: selections)
    }

    private var statsSpoken: String {
        var parts: [String] = []
        if let focused = focusedToday { parts.append("\(FocusHistoryText.duration(focused)) focused today") }
        let resting = uniqueRestingSummary
        if liveGate.isEnforcing && vm.active?.isAllowList == true {
            parts.append("Allow list session, everything else blocked")
        } else if resting.totalCount > 0 {
            parts.append("\(FlintDisplayText.itemCount(resting.totalCount)) resting now")
        }
        return parts.isEmpty ? "No focus stats yet" : parts.joined(separator: ", ")
    }

    private func sessionLine(_ active: FlintActiveSession) -> String {
        var parts = [levelName(active.breakLevel)]
        if active.isAllowList { parts.append("Allow List") }
        if let endsAt = active.endsAt {
            parts.append("Until \(FlintDisplayText.clockTime(endsAt))")
        }
        if !active.isAllowList, sessionRestingCount > 0 {
            parts.append(FlintDisplayText.itemCount(sessionRestingCount))
        }
        return parts.joined(separator: " · ")
    }

    private func activeScheduleDetail(_ rule: FlintScheduleRule, totalCount: Int) -> String {
        var parts = ["Until \(scheduleEndText(rule))"]
        if rule.allowListMode {
            parts.append("Allow list")
        } else if totalCount > 0 {
            parts.append(FlintDisplayText.itemCount(totalCount))
        }
        parts.append(levelName(rule.breakLevel))
        return parts.joined(separator: " · ")
    }

    private func scheduleEndText(_ rule: FlintScheduleRule) -> String {
        if let window = activeOneShotWindow(rule) {
            return FlintOneShotCopy.time(window.end, zone: FlintOneShotCopy.zone(rule))
        }
        return FlintTodaySchedule.clock(rule.schedule.endHour, rule.schedule.endMinute)
    }

    private func ruleLine(_ rule: FlintScheduleRule) -> String {
        var parts = [levelName(rule.breakLevel)]
        if let phase = rule.oneShotPhase(at: now) {
            let zone = FlintOneShotCopy.zone(rule)
            switch phase {
            case let .active(window):
                parts.append("One time · until \(FlintOneShotCopy.time(window.end, zone: zone))")
            case let .pending(window):
                parts.append("One time · \(FlintOneShotCopy.detail(window, zone: zone))")
            case .finished:
                parts.append("One time · finished")
            }
        } else {
            parts.append("\(FlintTodaySchedule.clock(rule.schedule.startHour, rule.schedule.startMinute)) — \(FlintTodaySchedule.clock(rule.schedule.endHour, rule.schedule.endMinute))")
        }
        let count = Self.selectionTotal(rule.selection.scheduleSelection(allowList: rule.allowListMode))
        if rule.allowListMode {
            parts.append("Allow list")
        } else if count > 0 {
            parts.append(FlintDisplayText.itemCount(count))
        }
        return parts.joined(separator: " · ")
    }

    private func levelName(_ level: BreakLevel) -> String {
        switch level {
        case .easy: "Easy"
        case .harder: "Harder"
        case .hardcore: "Hardcore"
        }
    }

    private func timeLeft(_ rule: FlintScheduleRule) -> String? {
        if let window = activeOneShotWindow(rule) {
            return FlintOneShotCopy.duration(.init(start: now, end: window.end))
        }
        let cal = Calendar.current
        let minute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let end = rule.schedule.endHour * 60 + rule.schedule.endMinute
        var left = end - minute
        if left <= 0 { left += 1440 }
        let h = left / 60, m = left % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : String(format: "%dh %02dm", h, m)
    }

    private func occurrenceProgress(_ rule: FlintScheduleRule) -> Double {
        if let window = activeOneShotWindow(rule) {
            let span = window.end.timeIntervalSince(window.start)
            guard span > 0 else { return 0 }
            return now.timeIntervalSince(window.start) / span
        }
        let cal = Calendar.current
        let minute = Double(cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now))
        var start = Double(rule.schedule.startHour * 60 + rule.schedule.startMinute)
        var end = Double(rule.schedule.endHour * 60 + rule.schedule.endMinute)
        if end <= start { if minute < end { start -= 1440 } else { end += 1440 } }
        let span = end - start
        guard span > 0 else { return 0 }
        return (minute - start) / span
    }

    private func activeOneShotWindow(_ rule: FlintScheduleRule) -> FlintRuleWindow? {
        guard let phase = rule.oneShotPhase(at: now), phase.isActive else { return nil }
        return phase.window
    }

    private func upcoming(limit: Int) -> [FlintScheduleRule] {
        let cal = Calendar.current
        let minute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let weekday = cal.component(.weekday, from: now)
        let currentID = currentSchedule?.id
        return rules
            .filter { rule in
                guard rule.enabled, rule.id != currentID else { return false }
                if let phase = rule.oneShotPhase(at: now) {
                    guard case let .pending(window) = phase else { return false }
                    return cal.isDate(window.start, inSameDayAs: now) && window.start > now
                }
                return runs(rule.schedule, on: weekday)
                    && rule.schedule.startHour * 60 + rule.schedule.startMinute > minute
            }
            .sorted { upcomingStart($0) < upcomingStart($1) }
            .prefix(limit)
            .map { $0 }
    }

    private func upcomingStart(_ rule: FlintScheduleRule) -> Date {
        if let phase = rule.oneShotPhase(at: now), case let .pending(window) = phase { return window.start }
        let cal = Calendar.current
        return cal.date(bySettingHour: rule.schedule.startHour, minute: rule.schedule.startMinute,
                        second: 0, of: now) ?? now
    }

    private func nextTimeText(_ rule: FlintScheduleRule) -> String? {
        if let phase = rule.oneShotPhase(at: now), case let .pending(window) = phase {
            let delta = window.start.timeIntervalSince(now)
            guard delta > 0 else { return nil }
            return "Starts \(FlintOneShotCopy.time(window.start, zone: FlintOneShotCopy.zone(rule)))"
        }
        let cal = Calendar.current
        let minute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let start = rule.schedule.startHour * 60 + rule.schedule.startMinute
        guard start > minute else { return nil }
        return "Starts \(FlintTodaySchedule.clock(rule.schedule.startHour, rule.schedule.startMinute))"
    }

    private func runs(_ s: FlintSchedule, on weekday: Int) -> Bool {
        s.daysOfWeek.isEmpty || s.daysOfWeek.contains(weekday)
    }

    static func retryOutcome(readFailed: Bool, health: FlintArmingHealth) -> String {
        if readFailed { return "Saved schedules are still unavailable." }
        guard let report = health.domains["schedules"], report.failures.isEmpty else {
            return "Schedules still need attention."
        }
        return "Schedules reloaded."
    }

    struct LiveProtectionSnapshot {
        let sampledAt: Date
        let recoveryGate: FlintPassRecoveryGate
        let rules: [FlintScheduleRule]?
        let cooldownRules: [FlintUsageCooldownRule]?
        let cooldownStatuses: [FlintUsageCooldownRuleStatus]
        let delayedBlock: FlintDelayedBlockStatus?
    }

    /// Samples fresh wall time before projecting cooldown and delayed-block statuses so end times
    /// never inherit a stale `now` across foreground transitions or reconciliation refreshes.
    static func captureLiveProtection(
        now: () -> Date = Date.init,
        readRecoveryGate: () -> FlintPassRecoveryGate,
        readSchedules: () -> [FlintScheduleRule]?,
        readCooldownRules: () -> [FlintUsageCooldownRule]?,
        readCooldownStatuses: ([FlintUsageCooldownRule], Date) -> [FlintUsageCooldownRuleStatus],
        readDelayedBlock: (Date) -> FlintDelayedBlockStatus?
    ) -> LiveProtectionSnapshot {
        let sample = now()
        let saved = readCooldownRules()
        return LiveProtectionSnapshot(
            sampledAt: sample,
            recoveryGate: readRecoveryGate(),
            rules: readSchedules(),
            cooldownRules: saved,
            cooldownStatuses: saved.map { readCooldownStatuses($0, sample) } ?? [],
            delayedBlock: readDelayedBlock(sample)
        )
    }

    private func retryScheduleRead() {
        FlintSchedulesController().reload()
        let sample = Date()
        readLiveProtection(at: sample)
        refreshHealth(Self.loadEvidence(), at: sample)
    }

    private func reloadAll() {
        auth.refresh()
        let sample = Date()
        readLiveProtection(at: sample)
        refreshHistory(at: sample)
        refreshHealth(Self.loadEvidence(), at: sample)
    }

    private func readLiveProtection(at date: Date = Date()) {
        let cooldownController = FlintUsageCooldownController()
        let snapshot = Self.captureLiveProtection(
            now: { date },
            readRecoveryGate: readRecoveryGate,
            readSchedules: { FlintSchedulesController().rulesIfAvailable() },
            readCooldownRules: { cooldownController.rulesIfAvailable() },
            readCooldownStatuses: { cooldownController.statuses(for: $0, at: $1) },
            readDelayedBlock: { FlintDelayedBlockController().status(at: $0) }
        )
        now = snapshot.sampledAt
        retry.clear()
        recoveryGate = snapshot.recoveryGate
        scheduleReadFailed = snapshot.rules == nil
        rules = snapshot.rules ?? []
        cooldownReadFailed = snapshot.cooldownRules == nil
        cooldownRules = snapshot.cooldownRules ?? []
        cooldownStatuses = snapshot.cooldownStatuses
        delayedBlock = snapshot.delayedBlock
    }

    private func refreshHistory(at date: Date = Date()) {
        lastHistoryRefresh = date
        history.refresh()
    }

    // MARK: Idle Copy (real rules only — preserved for FlintFixtureUITests)

    private var headline: String {
        cooldownReadFailed ? "Cooldowns unavailable" : "A quiet day so far."
    }

    private var subline: String {
        if cooldownReadFailed { return "Blocks may still be active. Open Usage cooldowns to retry." }
        var parts: [String] = []
        if let next = FlintTodaySchedule.next(in: rules, at: now) {
            let name = FlintDisplayText.trimmedName(next.name, fallback: "Schedule")
            let start: String
            if let phase = next.oneShotPhase(at: now), case let .pending(window) = phase {
                start = FlintOneShotCopy.time(window.start, zone: FlintOneShotCopy.zone(next))
            } else {
                start = FlintTodaySchedule.clock(next.schedule.startHour, next.schedule.startMinute)
            }
            parts.append("Next: \(name) at \(start)")
        }
        parts.append(contentsOf: FlintUsageCooldownSummary.idleSublineParts(
            rules: cooldownRules,
            statuses: cooldownStatuses,
            liveGate: liveGate
        ))
        if parts.isEmpty {
            return rules.isEmpty ? "No schedules yet — add one in Rules." : "Nothing else scheduled today."
        }
        return parts.joined(separator: " · ")
    }

    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    typealias Evidence = (health: FlintArmingHealth, observation: FlintProtectionObservation?)

    static func handleScenePhase(_ phase: ScenePhase, auth: AuthorizationModel,
                                 load: () -> Evidence) -> Evidence? {
        guard phase == .active else { return nil }
        auth.refresh()
        return load()
    }

    private static func loadEvidence() -> Evidence {
        (FlintGroupStore()?.loadArmingHealth() ?? FlintArmingHealth(), FlintProtectionObservation.load())
    }

    private func refreshHealth(_ evidence: Evidence, at date: Date = Date()) {
        (health, observation) = evidence
        now = date
    }
}

/// Which enabled rule is running now, and which starts next today. A date-specific (one-time)
/// rule is decided by its own dated window on the trusted clock — never by weekday math, which
/// would make it look current every week on that weekday.
enum FlintTodaySchedule {
    static func current(in rules: [FlintScheduleRule], at date: Date,
                        clock: FlintClock = .system) -> FlintScheduleRule? {
        let cal = Calendar.current
        let minute = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        let weekday = cal.component(.weekday, from: date)
        let yesterday = weekday == 1 ? 7 : weekday - 1
        return rules.first { rule in
            guard rule.enabled else { return false }
            if let phase = rule.oneShotPhase(at: date, clock: clock) { return phase.isActive }
            let s = rule.schedule
            let start = s.startHour * 60 + s.startMinute, end = s.endHour * 60 + s.endMinute
            if start < end { return runs(s, on: weekday) && minute >= start && minute < end }
            // Overnight: the evening part belongs to today, the morning part to yesterday's run.
            return (runs(s, on: weekday) && minute >= start) || (runs(s, on: yesterday) && minute < end)
        }
    }

    static func next(in rules: [FlintScheduleRule], at date: Date,
                     clock: FlintClock = .system) -> FlintScheduleRule? {
        let cal = Calendar.current
        let minute = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        let weekday = cal.component(.weekday, from: date)
        return rules
            .filter { rule in
                guard rule.enabled else { return false }
                if let phase = rule.oneShotPhase(at: date, clock: clock) {
                    // Only a pending session that starts on this device day is "next today".
                    guard case let .pending(window) = phase else { return false }
                    return cal.isDate(window.start, inSameDayAs: date)
                }
                return runs(rule.schedule, on: weekday)
                    && rule.schedule.startHour * 60 + rule.schedule.startMinute > minute
            }
            .min { startOfDay($0, at: date, clock: clock, calendar: cal)
                < startOfDay($1, at: date, clock: clock, calendar: cal) }
    }

    /// A comparable start within this day: a dated window's own start, else the clock time.
    private static func startOfDay(_ rule: FlintScheduleRule, at date: Date, clock: FlintClock,
                                   calendar: Calendar) -> Date {
        if let phase = rule.oneShotPhase(at: date, clock: clock), case let .pending(window) = phase {
            return window.start
        }
        return calendar.date(bySettingHour: rule.schedule.startHour, minute: rule.schedule.startMinute,
                             second: 0, of: date) ?? date
    }

    static func clock(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }

    private static func runs(_ s: FlintSchedule, on weekday: Int) -> Bool {
        s.daysOfWeek.isEmpty || s.daysOfWeek.contains(weekday)
    }
}
