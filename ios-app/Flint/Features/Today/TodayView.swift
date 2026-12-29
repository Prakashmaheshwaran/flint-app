import SwiftUI
import UIKit
import FamilyControls
import FlintCore

enum TodayProtectionRecheckVoiceOver {
    struct LocalProtectionSummary: Equatable {
        let hasEnforcingActiveBlock: Bool
        let hasNeedsRepairIssue: Bool
    }

    static func localProtectionSummary(
        liveGate: FlintLiveProtectionGate,
        hasActiveSession: Bool = false,
        hasCurrentSchedule: Bool = false,
        hasEnforcingCooldown: Bool = false,
        hasRepairCooldown: Bool = false,
        delayedBlock: FlintDelayedBlockStatus? = nil,
        scheduleReadFailed: Bool = false,
        cooldownReadFailed: Bool = false,
        delayedReadFailed: Bool = false
    ) -> LocalProtectionSummary {
        let delayedConfirmed = delayedBlock?.blockingConfirmed ?? false
        let hasEnforcingActiveBlock = liveGate.isEnforcing && (
            hasActiveSession
            || hasCurrentSchedule
            || hasEnforcingCooldown
            || delayedConfirmed
        )
        let delayedNeedsCheck = delayedBlock.map { delayed in
            (delayed.phase.isActive && delayed.needsRepair)
            || (delayed.phase.isBlocking && !delayed.blockingConfirmed)
        } ?? false
        let hasNeedsRepairIssue = hasRepairCooldown
            || delayedNeedsCheck
            || scheduleReadFailed
            || cooldownReadFailed
            || delayedReadFailed
        return LocalProtectionSummary(
            hasEnforcingActiveBlock: hasEnforcingActiveBlock,
            hasNeedsRepairIssue: hasNeedsRepairIssue
        )
    }

    static func announcement(
        liveGate: FlintLiveProtectionGate,
        hasLoadedCoverage: Bool,
        blockedPresentation: BlockedStatusPresentation,
        local: LocalProtectionSummary
    ) -> String {
        announcement(
            liveGate: liveGate,
            hasLoadedCoverage: hasLoadedCoverage,
            blockedPresentation: blockedPresentation,
            hasEnforcingActiveBlock: local.hasEnforcingActiveBlock,
            hasNeedsRepairIssue: local.hasNeedsRepairIssue
        )
    }

    static func announcement(
        liveGate: FlintLiveProtectionGate,
        hasLoadedCoverage: Bool,
        blockedPresentation: BlockedStatusPresentation,
        hasEnforcingActiveBlock: Bool,
        hasNeedsRepairIssue: Bool = false
    ) -> String {
        if case .pausedUnauthorized = liveGate {
            return "Protection state checked. Screen Time access is off."
        }
        if hasLoadedCoverage && blockedPresentation.state == .unauthorized {
            return "Protection state checked. Screen Time access is off."
        }
        if hasLoadedCoverage && blockedPresentation.isApplyingRecovery {
            return "Protection state checked. Recovery still needs to finish applying."
        }
        if case let .suspendedRecovery(until) = liveGate {
            return "Protection state checked. Paused for recovery until \(FlintDisplayText.clockTime(until))."
        }
        if case .unavailable = liveGate {
            return "Protection state is still unavailable."
        }
        if hasLoadedCoverage && blockedPresentation.state == .unavailable {
            if liveGate.isEnforcing && hasEnforcingActiveBlock {
                return "Protection state checked. Blocking is active, and some rules are unavailable."
            }
            return "Protection state is still unavailable."
        }
        if hasLoadedCoverage, case let .recovery(until) = blockedPresentation.state {
            if let until {
                return "Protection state checked. Paused for recovery until \(FlintDisplayText.clockTime(until))."
            }
            return "Protection state checked. Paused for recovery."
        }
        let hasEnforcingCoverage = hasLoadedCoverage && blockedPresentation.rows.contains(where: \.enforcing)
        let isBlockingActive = hasEnforcingActiveBlock || hasEnforcingCoverage
        let isDegraded = (hasLoadedCoverage && blockedPresentation.state == .degraded) || hasNeedsRepairIssue
        if isDegraded {
            return isBlockingActive
                ? "Protection state checked. Blocking is active, and some rules need a check."
                : "Protection state checked. Some rules need a check."
        }
        if isBlockingActive {
            return "Protection state checked. Blocking is active."
        }
        if !hasLoadedCoverage {
            return "Protection state is still unavailable."
        }
        if !blockedPresentation.allowsQuietIdle {
            return "Protection state checked. A limit or rule may be blocking."
        }
        return "Protection state checked. No active blocks right now."
    }
}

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
    @State private var timeline = ScheduleTimeline()
    @State private var cooldownReadFailed = false
    @State private var cooldownRules: [FlintUsageCooldownRule] = []
    @State private var cooldownStatuses: [FlintUsageCooldownRuleStatus] = []
    @State private var delayedBlock: FlintDelayedBlockStatus?
    @State private var delayedReadFailed = false
    @State private var recoveryGate: FlintPassRecoveryGate = .enforcing
    @State private var scheduleReadFailed = false
    @State private var showScheduleDetails = false
    @State private var showEmergencyPass = false
    @State private var showBlockedStatus = false
    @State private var showUsageCooldowns = false
    @State private var blockedPresentation = BlockedStatusPresentation.from(coverage: nil)
    @State private var coverageRefreshAt: Date?
    @State private var hasLoadedCoverage = false
    @State private var retry = RetryFeedback()
    @ObservedObject private var history = FocusHistoryModel.shared
    @State private var lastHistoryRefresh = Date.distantPast
    @Environment(\.scenePhase) private var scenePhase
    @State private var health = FlintArmingHealth()
    @State private var observation: FlintProtectionObservation?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var compact: Bool { typeSize.isAccessibilitySize }

    private var liveGate: FlintLiveProtectionGate {
        FlintLiveProtectionGate.evaluate(authorized: auth.isApproved, recoveryGate: recoveryGate)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let gutter: CGFloat = geometry.size.width <= 380 ? 16 : 20
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header

                        if !auth.isApproved {
                            grantCard
                        }

                        if let message = vm.errorText {
                            errorCard(message)
                        }

                        if let failure = health.scheduleListFailure(readFailed: scheduleReadFailed) {
                            scheduleFailureCard(failure)
                        }

                        if cooldownReadFailed {
                            RuleReadFailureCard(list: .cooldowns) { readLiveProtection() }
                        }
                        if delayedReadFailed && liveGate.isEnforcing {
                            RuleReadFailureCard(list: .delayedBlock, retry: retryDelayedBlock)
                        }
                        nowSection
                        whyBlockedRow
                        retry.label

                        if auth.isApproved {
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
            .sheet(isPresented: $showBlockedStatus) {
                BlockedStatusSheet(
                    onOpenRules: {
                        showBlockedStatus = false
                        onOpenRules()
                    },
                    onChanged: { reloadAll() }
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
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                reloadAll()
            }
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { date in
                if timeline.needsRefresh(at: date) || coverageRefreshAt.map({ date >= $0 }) == true {
                    readLiveProtection(at: date)
                    refreshHealth(Self.loadEvidence(), at: date)
                    return
                }
                guard recoveryGate == readRecoveryGate() else {
                    readLiveProtection(at: date)
                    refreshHealth(Self.loadEvidence(), at: date)
                    return
                }
                now = date
                delayedBlock = readDelayedBlock(at: date)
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
            authorized: auth.isApproved,
            enabledNames: rules.filter(\.enabled).map(\.monitorName),
            health: health,
            observation: observation,
            at: now,
            readFailed: scheduleReadFailed || cooldownReadFailed || delayedReadFailed
                || (hasLoadedCoverage && blockedPresentation.state == .unavailable),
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
            }
            .buttonStyle(EmberButtonStyle(height: 52))
        } else {
            Button { showStart = true } label: {
                Text("Start focus")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(EmberButtonStyle(height: 52))
        }
    }

    // MARK: Current protection

    private var currentSchedule: FlintScheduleRule? {
        timeline.current(in: rules)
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

    static func allowsQuietNowCard(
        authorized: Bool,
        liveGate: FlintLiveProtectionGate,
        scheduleReadFailed: Bool,
        cooldownReadFailed: Bool,
        delayedReadFailed: Bool,
        blockedStatus: BlockedStatusPresentation?
    ) -> Bool {
        guard authorized, liveGate.isEnforcing,
              !scheduleReadFailed, !cooldownReadFailed, !delayedReadFailed else {
            return false
        }
        guard let blockedStatus else { return false }
        return blockedStatus.allowsQuietIdle
    }

    private var expiryRefreshDate: Date? {
        var extra = timeline.deadlines
        if let end = vm.active?.endsAt { extra.append(end) }
        if let delayed = delayedBlock, delayed.phase.isActive {
            extra.append(delayed.phase.isBlocking ? delayed.blockEnd : delayed.blockStart)
        }
        if let coverageRefreshAt { extra.append(coverageRefreshAt) }
        return FlintExpiryRefreshSchedule.nextRefreshDate(
            now: now,
            recoveryGate: recoveryGate,
            cooldownEnds: FlintUsageCooldownSummary.rawExpiryDates(in: cooldownStatuses),
            additionalDeadlines: extra
        )
    }

    @ViewBuilder private var nowSection: some View {
        if hasLoadedCoverage && blockedPresentation.isApplyingRecovery {
            coverageNowCard(blockedPresentation)
        } else if case let .suspendedRecovery(until) = liveGate {
            recoveryNowCard(until: until)
        } else if case .unavailable = liveGate {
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
        } else if hasLoadedCoverage && blockedPresentation.state == .unavailable {
            unavailableNowCard
        } else if hasLoadedCoverage, case let .recovery(until) = blockedPresentation.state, let until {
            recoveryNowCard(until: until)
        } else if hasLoadedCoverage && !blockedPresentation.allowsQuietIdle && blockedPresentation.state != .unauthorized {
            coverageNowCard(blockedPresentation)
        } else if Self.allowsQuietNowCard(
            authorized: auth.isApproved,
            liveGate: liveGate,
            scheduleReadFailed: scheduleReadFailed,
            cooldownReadFailed: cooldownReadFailed,
            delayedReadFailed: delayedReadFailed,
            blockedStatus: hasLoadedCoverage ? blockedPresentation : nil
        ) {
            emptyNowCard
        }
    }

    static func recoverySummary(
        until: Date,
        activeSessionName: String? = nil,
        currentScheduleName: String? = nil,
        activeCooldownName: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let untilText = FlintEndTimeFormatting.display(
            until,
            relativeTo: now,
            calendar: calendar,
            timeZone: timeZone,
            locale: locale
        )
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
        let untilText = FlintEndTimeFormatting.display(until, relativeTo: now)
        let spokenUntilText = FlintEndTimeFormatting.spoken(until, relativeTo: now)
        let pausedSource = Self.recoverySummary(
            until: until,
            activeSessionName: vm.active?.name,
            currentScheduleName: currentSchedule?.name,
            activeCooldownName: FlintUsageCooldownSummary.recoveryCooldownName(
                rules: cooldownRules,
                statuses: cooldownStatuses
            ),
            now: now
        )
        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: "shield.slash",
                title: "Protection paused for recovery",
                subtitle: pausedSource,
                pill: "Until \(untilText)",
                spokenPill: "Paused for recovery until \(spokenUntilText)",
                pillStyle: .quiet,
                iconActive: false
            )
            guardedReleaseRow(manageTitle: "Manage in Rules", manageAction: onOpenRules)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today.recovery.card")
    }

    private var localProtectionSummary: TodayProtectionRecheckVoiceOver.LocalProtectionSummary {
        TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: liveGate,
            hasActiveSession: vm.active != nil,
            hasCurrentSchedule: currentSchedule != nil,
            hasEnforcingCooldown: !enforcingCoolingStatuses.isEmpty,
            hasRepairCooldown: !repairCoolingStatuses.isEmpty,
            delayedBlock: delayedBlock,
            scheduleReadFailed: scheduleReadFailed,
            cooldownReadFailed: cooldownReadFailed,
            delayedReadFailed: delayedReadFailed
        )
    }

    private func recheckUnavailableProtection() {
        auth.refresh()
        let sample = Date()
        readLiveProtection(at: sample)
        refreshHealth(Self.loadEvidence(), at: sample)
        UIAccessibility.post(
            notification: .announcement,
            argument: TodayProtectionRecheckVoiceOver.announcement(
                liveGate: liveGate,
                hasLoadedCoverage: hasLoadedCoverage,
                blockedPresentation: blockedPresentation,
                local: localProtectionSummary
            )
        )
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
                    Button("Check again", action: recheckUnavailableProtection)
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                    Button("Emergency Pass") { showEmergencyPass = true }
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                        .accessibilityIdentifier("today.unavailable.emergencyPass")
                    Button("Manage in Rules", action: onOpenRules)
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Button("Check again", action: recheckUnavailableProtection)
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                    Button("Emergency Pass") { showEmergencyPass = true }
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                        .accessibilityIdentifier("today.unavailable.emergencyPass")
                    Button("Manage in Rules", action: onOpenRules)
                        .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                }
            }
            .padding(.top, 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today.unavailable.card")
    }

    private func coverageNowCard(_ status: BlockedStatusPresentation) -> some View {
        let isIssue = status.state == .degraded || status.state == .unavailable
        let visibleRows = Array(status.rows.prefix(3))
        let overflowCount = max(0, status.rows.count - visibleRows.count)
        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: isIssue ? "exclamationmark.triangle" : "hourglass",
                title: status.headline,
                subtitle: status.bodyCopy,
                pill: isIssue ? "Check" : (status.rows.allSatisfy(\.enforcing) ? "Active" : "Review"),
                spokenPill: status.headline,
                pillStyle: .quiet,
                iconActive: !isIssue
            )
            if !visibleRows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    FlintHairline()
                        .padding(.vertical, 2)
                    ForEach(visibleRows) { row in
                        secondarySourceRow(
                            icon: row.isCooldown ? "timer" : "hourglass",
                            text: "\(row.name) · \(row.timingDetail)",
                            isIssue: isIssue
                        )
                    }
                    if overflowCount > 0 {
                        Text("+\(overflowCount) more in details")
                            .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                            .foregroundStyle(FlintBrand.stone)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if status.showsEmergencyPass {
                guardedReleaseRow(manageTitle: "See details", manageAction: { showBlockedStatus = true })
            } else {
                Button("See details") { showBlockedStatus = true }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                    .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today.coverage.card")
    }

    private var whyBlockedRow: some View {
        Button { showBlockedStatus = true } label: {
            FlintRow(
                title: "Why is an app blocked?",
                subtitle: hasLoadedCoverage ? blockedPresentation.entrySubtitle : "Check active rules, limits and overlaps",
                chevron: true,
                minHeight: 54,
                showsDivider: false
            )
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today.whyBlocked.button")
    }

    private func activeSessionCard(_ active: FlintActiveSession) -> some View {
        let displayName = FlintDisplayText.trimmedName(active.name, fallback: "Focus session")
        if !liveGate.isEnforcing {
            return AnyView(
                FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    liveCardHeader(
                        symbol: "exclamationmark.triangle",
                        title: displayName,
                        subtitle: Self.pausedSessionSubtitle(
                            for: active,
                            clock: vm.sessionClock,
                            statusSentence: liveGate.statusSentence
                        ),
                        spokenSubtitle: Self.spokenPausedSessionSubtitle(
                            for: active,
                            clock: vm.sessionClock,
                            statusSentence: liveGate.statusSentence
                        ),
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
                spokenSubtitle: Self.spokenSessionLine(
                    for: active,
                    clock: vm.sessionClock,
                    restingCount: sessionRestingCount
                ),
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
        let spokenRemaining = spokenTimeLeft(current).map { "\($0) left" }
        return AnyView(FlintEmberCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            liveCardHeader(
                symbol: "lock.fill",
                title: displayName,
                subtitle: activeScheduleDetail(current, totalCount: totalCount),
                pill: remaining,
                spokenPill: spokenRemaining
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
                        guardedReleaseRow(manageTitle: "Check timer", manageAction: retryDelayedBlock)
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
        spokenSubtitle: String? = nil,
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
                    .accessibilityLabel(spokenSubtitle ?? subtitle)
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
            $0.enabled && $0.id != excludingScheduleID && timeline[$0]?.current != nil
        }
        let extraEnforcingCooldowns = enforcingCoolingStatuses.filter { $0.id != excludingCooldownID }
        let extraRepairCooldowns = repairCoolingStatuses.filter { $0.id != excludingCooldownID }
        let showDelayed = includeDelayed && delayedBlock?.phase.isActive == true
        let extraLimitsAndPreset = hasLoadedCoverage ? blockedPresentation.secondaryLimitAndPresetRows : []

        if !extraSchedules.isEmpty || !extraEnforcingCooldowns.isEmpty || !extraRepairCooldowns.isEmpty || showDelayed || !extraLimitsAndPreset.isEmpty {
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
                    let until = item.cooldownEnd.map { FlintEndTimeFormatting.display($0, relativeTo: now) } ?? ""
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
                ForEach(extraLimitsAndPreset) { row in
                    secondarySourceRow(
                        icon: row.isCooldown ? "timer" : "hourglass",
                        text: "\(row.name) · \(row.timingDetail)"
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
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Details", isExpanded: $showScheduleDetails) {
                Text(failure)
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
                #if DEBUG
                retry.diagnosticText
                #endif
            }
            .tint(FlintBrand.emberText)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    scheduleRetryButton
                    if auth.isApproved {
                        Button("Emergency Pass") { showEmergencyPass = true }
                            .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                            .accessibilityIdentifier("today.scheduleFailure.emergencyPass")
                    }
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    scheduleRetryButton
                    if auth.isApproved {
                        Button("Emergency Pass") { showEmergencyPass = true }
                            .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                            .accessibilityIdentifier("today.scheduleFailure.emergencyPass")
                    }
                }
            }
        }
    }

    private var scheduleRetryButton: some View {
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
        if scheduleReadFailed { return "Saved schedules unavailable" }
        return FlintDisplayText.schedulesSummary(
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
        let next = Array(timeline.upcomingToday(in: rules).prefix(2))
        if !next.isEmpty {
            let allRulesButton = Button(action: onOpenRules) {
                Text("All rules")
                    .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.emberText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Up next").flintSection().accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        allRulesButton
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Up next").flintSection().accessibilityAddTraits(.isHeader)
                        allRulesButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        let nextTime = timeline[rule]?.next.map { "Starts \(FlintDisplayText.clockTime($0.start))" }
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
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                                .accessibilityHidden(true)
                            Text("Screen Time access needed")
                                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(FlintBrand.emberText)
                    } else {
                        Label("Screen Time access needed", systemImage: "exclamationmark.triangle")
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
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
            return ("Setup needed", FlintBrand.emberText, FlintBrand.emberText, "exclamationmark.triangle")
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
        return ("\(count) \(count == 1 ? "schedule" : "schedules") enabled", FlintBrand.bone, FlintBrand.emberText, nil)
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
        for rule in rules where rule.enabled && !rule.allowListMode && timeline[rule]?.current != nil {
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

    static func spokenStats(
        focusedToday: TimeInterval?,
        restingCount: Int,
        isEnforcing: Bool,
        isAllowListSession: Bool
    ) -> String {
        var parts: [String] = []
        if let focused = focusedToday {
            parts.append("\(FocusHistoryText.spokenDuration(focused)) focused today")
        }
        if isEnforcing && isAllowListSession {
            parts.append("Allow list session, everything else blocked")
        } else if restingCount > 0 {
            parts.append("\(FlintDisplayText.itemCount(restingCount)) resting now")
        }
        return parts.isEmpty ? "No focus stats yet" : parts.joined(separator: ", ")
    }

    private var statsSpoken: String {
        Self.spokenStats(
            focusedToday: focusedToday,
            restingCount: uniqueRestingSummary.totalCount,
            isEnforcing: liveGate.isEnforcing,
            isAllowListSession: vm.active?.isAllowList == true
        )
    }

    static func pausedSessionSubtitle(
        for active: FlintActiveSession,
        clock: FlintClock,
        statusSentence: String?,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let resolvedCalendar = calendar ?? clock.calendar()
        let endSuffix = (active.stableLogicalEnd(clock: clock) ?? active.endsAt).map {
            let formatted = FlintEndTimeFormatting.display(
                $0,
                relativeTo: clock.now(),
                calendar: resolvedCalendar,
                timeZone: timeZone,
                locale: locale
            )
            return "until \(formatted) · "
        } ?? ""
        return "Session \(endSuffix)\((statusSentence ?? "Paused").lowercased())"
    }

    static func spokenPausedSessionSubtitle(
        for active: FlintActiveSession,
        clock: FlintClock,
        statusSentence: String?,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let resolvedCalendar = calendar ?? clock.calendar()
        let endSuffix = (active.stableLogicalEnd(clock: clock) ?? active.endsAt).map {
            let formatted = FlintEndTimeFormatting.spoken(
                $0,
                relativeTo: clock.now(),
                calendar: resolvedCalendar,
                timeZone: timeZone,
                locale: locale
            )
            return "until \(formatted), "
        } ?? ""
        return "Session \(endSuffix)\((statusSentence ?? "Paused").lowercased())"
    }

    static func sessionLine(
        for active: FlintActiveSession,
        clock: FlintClock,
        restingCount: Int,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let resolvedCalendar = calendar ?? clock.calendar()
        var parts = [levelName(active.breakLevel)]
        if active.isAllowList { parts.append("Allow List") }
        if let endsAt = active.stableLogicalEnd(clock: clock) ?? active.endsAt {
            let formatted = FlintEndTimeFormatting.display(
                endsAt,
                relativeTo: clock.now(),
                calendar: resolvedCalendar,
                timeZone: timeZone,
                locale: locale
            )
            parts.append("Until \(formatted)")
        }
        if !active.isAllowList, restingCount > 0 {
            parts.append(FlintDisplayText.itemCount(restingCount))
        }
        return parts.joined(separator: " · ")
    }

    static func spokenSessionLine(
        for active: FlintActiveSession,
        clock: FlintClock,
        restingCount: Int,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let resolvedCalendar = calendar ?? clock.calendar()
        var parts = [levelName(active.breakLevel)]
        if active.isAllowList { parts.append("Allow List") }
        if let endsAt = active.stableLogicalEnd(clock: clock) ?? active.endsAt {
            let formatted = FlintEndTimeFormatting.spoken(
                endsAt,
                relativeTo: clock.now(),
                calendar: resolvedCalendar,
                timeZone: timeZone,
                locale: locale
            )
            parts.append("Until \(formatted)")
        }
        if !active.isAllowList, restingCount > 0 {
            parts.append(FlintDisplayText.itemCount(restingCount))
        }
        return parts.joined(separator: ", ")
    }

    private func sessionLine(_ active: FlintActiveSession) -> String {
        Self.sessionLine(for: active, clock: vm.sessionClock, restingCount: sessionRestingCount)
    }

    private func activeScheduleDetail(_ rule: FlintScheduleRule, totalCount: Int) -> String {
        var parts = ["Until \(scheduleEndText(rule))"]
        if rule.allowListMode {
            parts.append("Allow list")
        } else if totalCount > 0 {
            parts.append(FlintDisplayText.itemCount(totalCount))
        }
        parts.append(Self.levelName(rule.breakLevel))
        return parts.joined(separator: " · ")
    }

    private func scheduleEndText(_ rule: FlintScheduleRule) -> String {
        guard let end = timeline[rule]?.current?.end else { return "end time unavailable" }
        return FlintEndTimeFormatting.display(end, relativeTo: now)
    }

    private func ruleLine(_ rule: FlintScheduleRule) -> String {
        var parts = [Self.levelName(rule.breakLevel)]
        if rule.isOneShot { parts.append("One time") }
        if let window = timeline[rule]?.next {
            parts.append("Until \(FlintEndTimeFormatting.display(window.end, relativeTo: now))")
        }
        let count = Self.selectionTotal(rule.selection.scheduleSelection(allowList: rule.allowListMode))
        if rule.allowListMode {
            parts.append("Allow list")
        } else if count > 0 {
            parts.append(FlintDisplayText.itemCount(count))
        }
        return parts.joined(separator: " · ")
    }

    private static func levelName(_ level: BreakLevel) -> String {
        switch level {
        case .easy: "Easy"
        case .harder: "Harder"
        case .hardcore: "Hardcore"
        }
    }

    private func timeLeft(_ rule: FlintScheduleRule) -> String? {
        timeline[rule]?.current.map { FlintDisplayText.shortDuration(until: $0.end, from: now) }
    }

    private func spokenTimeLeft(_ rule: FlintScheduleRule) -> String? {
        timeline[rule]?.current.map { FlintDisplayText.spokenDuration(until: $0.end, from: now) }
    }

    private func occurrenceProgress(_ rule: FlintScheduleRule) -> Double {
        timeline.progress(for: rule, at: now)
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
            readDelayedBlock: readDelayedBlock(at:)
        )
        now = snapshot.sampledAt
        retry.clear()
        recoveryGate = snapshot.recoveryGate
        scheduleReadFailed = snapshot.rules == nil
        rules = snapshot.rules ?? []
        timeline = ScheduleTimeline(rules: rules, at: snapshot.sampledAt)
        cooldownReadFailed = snapshot.cooldownRules == nil
        cooldownRules = snapshot.cooldownRules ?? []
        cooldownStatuses = snapshot.cooldownStatuses
        delayedBlock = snapshot.delayedBlock
        let loadedCoverage = AppDetailLoader.coverage(now: snapshot.sampledAt)
        blockedPresentation = BlockedStatusPresentation.from(coverage: loadedCoverage, now: snapshot.sampledAt)
        coverageRefreshAt = loadedCoverage.flatMap(AppDetailLoader.refreshDate)
        hasLoadedCoverage = true
    }

    private func readDelayedBlock(at date: Date) -> FlintDelayedBlockStatus? {
        switch FlintDelayedBlockController().statusResult(at: date) {
        case .success(let status):
            delayedReadFailed = false
            return status
        case .failure:
            delayedReadFailed = true
            return nil
        }
    }

    private func retryDelayedBlock() {
        _ = FlintDelayedBlockController().reconcile()
        reloadAll()
    }

    private func refreshHistory(at date: Date = Date()) {
        lastHistoryRefresh = date
        history.refresh()
    }

    // MARK: Idle Copy (real rules only — preserved for FlintFixtureUITests)

    private var headline: String {
        "A quiet day so far."
    }

    private var subline: String {
        var parts: [String] = []
        if let next = timeline.upcomingToday(in: rules).first, let start = timeline[next]?.next?.start {
            let name = FlintDisplayText.trimmedName(next.name, fallback: "Schedule")
            parts.append("Next: \(name) at \(FlintDisplayText.clockTime(start))")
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
