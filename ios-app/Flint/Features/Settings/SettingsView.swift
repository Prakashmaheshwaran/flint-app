import SwiftUI
import FamilyControls
import FlintCore
import UserNotifications
import UIKit

/// The You tab: protection health with actionable checks, Emergency Pass, appearance preference
/// (Dark / Light / System), notifications, security/controls, and offline legal documents.
struct SettingsView: View {
    @Binding var openEmergencyPass: Bool
    @EnvironmentObject private var appLock: FlintAppLock

    init(openEmergencyPass: Binding<Bool> = .constant(false)) {
        _openEmergencyPass = openEmergencyPass
    }
    @AppStorage(FlintAppearancePreference.storageKey)
    private var appearanceRaw = FlintAppearancePreference.dark.rawValue
    @State private var showSetPIN = false
    @State private var pinAction: PINAction?
    @State private var openSetupAfterAuthentication = false
    @State private var armingHealth = FlintGroupStore()?.loadArmingHealth() ?? FlintArmingHealth()
    @State private var authStatus = AuthorizationCenter.shared.authorizationStatus
    @Environment(\.scenePhase) private var settingsPhase
    @State private var passRefresh = EmergencyPassRefreshState()
    @State private var showPass = false
    @State private var confirmClearHistory = false
    @State private var historyFeedback: String?
    @State private var observation = FlintProtectionObservation.load()
    @State private var sessionHealth = FlintSessionHealth.load()
    @State private var activeSession = FlintSessionController().activeSession
    @State private var shieldNoteReadState: FlintShieldReminderNoteReadState = .defaultNote
    @State private var refreshTask: Task<Void, Never>?
    @State private var recheckTask: Task<Void, Never>?
    @State private var announcementGate = SettingsRecheckAnnouncementGate()
    @State private var reapplyFeedback: SettingsReapplyFeedback?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var appearance: FlintAppearancePreference {
        FlintAppearancePreference(rawValue: appearanceRaw) ?? .dark
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let gutter: CGFloat = geometry.size.width <= 380 ? 16 : 20
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        SettingsYouHeader()
                            .padding(.top, 4)

                        healthCard

                        quickActions

                        appearanceSection

                        VStack(alignment: .leading, spacing: 12) {
                            Text("Rule protection")
                                .flintEyebrow(FlintBrand.mist)
                                .padding(.horizontal, 4)
                                .accessibilityAddTraits(.isHeader)
                            EditDelaySettingsRow()
                            HarderTypingChallengeSetting(activeSession: activeSession)
                            FlintLiveActivitySetting()
                            FlintRemovalGuardSetting()
                        }

                        controlsSection

                        legalSection

                        FlintPrivacyNote(text: "No account. No analytics. Your lists and history stay on this phone.",
                                         color: FlintBrand.stone)
                    }
                    .padding(.horizontal, gutter)
                    .padding(.top, 4)
                    .padding(.bottom, 32)
                }
                .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
                .flintTabBarInset()
            }
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                announcementGate.appear()
                refresh()
                if openEmergencyPass {
                    openEmergencyPass = false
                    showPass = true
                }
            }
            .onDisappear {
                announcementGate.disappear()
                refreshTask?.cancel()
                refreshTask = nil
                recheckTask?.cancel()
                recheckTask = nil
                passRefresh.finishRecheck()
            }
            .onChange(of: settingsPhase) { if $0 == .active { refresh() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in refresh() }
            .task(id: recovery?.deadline) {
                guard let deadline = recovery?.deadline else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, min(86_400, deadline.timeIntervalSinceNow)) * 1e9))
                if !Task.isCancelled { refresh() }
            }
            .onChange(of: openEmergencyPass) { pending in
                guard pending else { return }
                openEmergencyPass = false
                showPass = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .flintProtectionConfigurationChanged)) { _ in refreshSyncState() }
            .sheet(isPresented: $showPass, onDismiss: refresh) {
                EmergencyPassSheet(onKeep: { showPass = false }, onApplied: refresh)
            }
            .confirmationDialog("Clear focus history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
                Button("Clear focus history", role: .destructive) {
                    FocusHistoryModel.shared.clear { success, keptRunningSession in
                        historyFeedback = FocusHistoryText.clearFeedback(success: success, keptRunningSession: keptRunningSession)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Past focus sessions will be removed from this device. A running session will be kept.")
            }
            .sheet(item: $pinAction, onDismiss: finishPINAuthentication) { action in
                PINAuthenticationView(title: action == .change ? "Change PIN" : "Remove PIN",
                                      appLock: appLock,
                                      authenticate: { pin in
                    action == .change ? appLock.authorizePINChangeResult(currentPIN: pin)
                        : appLock.removePINResult(currentPIN: pin)
                }, onSuccess: {
                    openSetupAfterAuthentication = action == .change
                })
            }
            .onChange(of: appLock.state.phase) { phase in
                if phase == .background {
                    dismissPINFlowsWithoutAnimation()
                }
            }
            .onChange(of: appLock.state.pinStatus) { status in
                if status == .unavailable {
                    dismissPINFlowsWithoutAnimation()
                }
            }
            .sheet(isPresented: $showSetPIN, onDismiss: appLock.cancelPINChange) {
                PINSetupView(appLock: appLock, onSave: appLock.savePIN)
            }
        }
    }

    // MARK: Appearance (Dark default / Light / System checked rows)

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Appearance")
                .flintEyebrow(FlintBrand.mist)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(FlintAppearancePreference.allCases.enumerated()), id: \.element.id) { index, option in
                    let selected = option == appearance
                    Button {
                        appearanceRaw = option.rawValue
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                    .foregroundStyle(FlintBrand.bone)
                                Text(option.detail)
                                    .font(FlintFont.text(12, relativeTo: .caption))
                                    .foregroundStyle(FlintBrand.mist)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(FlintBrand.emberText)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 12)
                        .frame(minHeight: 54)
                        .overlay(alignment: .bottom) {
                            if index < FlintAppearancePreference.allCases.count - 1 { FlintHairline() }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(option.title), \(option.detail)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings.appearance.\(option.rawValue)")
                }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        }
    }

    // MARK: Controls & Privacy

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Controls")
                .flintEyebrow(FlintBrand.mist)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                Button {
                    appLock.cancelPINChange()
                    appLock.refresh()
                    switch appLock.state.pinStatus {
                    case .set:
                        pinAction = .change
                    case .notSet:
                        showSetPIN = true
                    case .unavailable:
                        break
                    }
                } label: {
                    FlintRow(
                        title: "App lock",
                        subtitle: SettingsAppLockRowPresentation.unavailableDetail(pinStatus: appLock.state.pinStatus),
                        value: appLockRowValue,
                        chevron: !SettingsAppLockRowPresentation.isDisabled(pinStatus: appLock.state.pinStatus)
                    )
                }
                .disabled(SettingsAppLockRowPresentation.isDisabled(pinStatus: appLock.state.pinStatus))
                .accessibilityHint(SettingsAppLockRowPresentation.accessibilityHint(pinStatus: appLock.state.pinStatus))
                .accessibilityIdentifier("settings.appLock")
                if appLock.state.pinStatus == .set {
                    Button {
                        appLock.cancelPINChange()
                        appLock.refresh()
                        if appLock.state.pinStatus == .set {
                            pinAction = .remove
                        }
                    } label: {
                        FlintRow(title: "Remove PIN")
                    }
                }
                ShieldReminderNoteSettingsRow(readState: shieldNoteReadState) {
                    refreshSyncState()
                }
                NavigationLink { AppsListView() } label: {
                    FlintRow(title: String(localized: "Apps and sites"),
                             subtitle: String(localized: "What covers each one now"), chevron: true)
                }
                NavigationLink { WebRestrictionsView() } label: {
                    FlintRow(title: "Website rules", subtitle: "Safari restrictions and Private Browsing", chevron: true)
                }
                NavigationLink { FocusFilterView() } label: {
                    FlintRow(title: "Shortcuts and Focus modes", subtitle: "Start and stop with a system Focus", chevron: true)
                }
                NavigationLink { HelpView() } label: {
                    FlintRow(title: String(localized: "How Flint works"),
                             subtitle: String(localized: "Strictness, Emergency Pass and limits"), chevron: true)
                }
                Link(destination: URL(string: "https://github.com/Prakashmaheshwaran/flint-app")!) {
                    FlintRow(title: "About Flint", value: "Open source", chevron: true)
                }
                Button { confirmClearHistory = true } label: {
                    FlintRow(title: "Clear focus history", subtitle: FocusHistoryText.definition, showsDivider: false)
                }
                .accessibilityIdentifier("settings.clearFocusHistory")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))

            if let historyFeedback {
                Text(historyFeedback).flintSecondary(13).padding(.horizontal, 4)
            }
        }
    }

    private var legalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Legal")
                .flintEyebrow(FlintBrand.mist)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(FlintLegalDocumentKind.allCases.enumerated()), id: \.element.id) { index, kind in
                    NavigationLink { LegalDocumentView(kind: kind) } label: {
                        FlintRow(title: kind.title, chevron: true,
                                 showsDivider: index < FlintLegalDocumentKind.allCases.count - 1)
                    }
                    .accessibilityIdentifier(kind.accessibilityIdentifier)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        }
    }

    // MARK: Quick actions (Emergency Pass + Notifications)

    private var quickActions: some View {
        VStack(spacing: 12) {
            Button { showPass = true } label: {
                actionCard(icon: "key.viewfinder",
                           title: "Emergency Pass",
                           detail: passPresentation.actionDetail,
                           trailing: passPresentation.actionTrailing)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.emergencyPass")

            CompletionNotificationSettingsRow()
        }
    }

    private func actionCard(icon: String, title: String, detail: String, trailing: String?) -> some View {
        let leading = HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(FlintBrand.emberText)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                Text(detail)
                    .font(FlintFont.text(13, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                leading
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .font(FlintFont.text(13, weight: .semibold))
                        .foregroundStyle(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FlintChevron()
            }
            VStack(alignment: .leading, spacing: 8) {
                leading
                if let trailing {
                    Text(trailing)
                        .font(FlintFont.text(13, weight: .semibold))
                        .foregroundStyle(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        .contentShape(Rectangle())
    }

    private enum PINAction: String, Identifiable {
        case change, remove
        var id: String { rawValue }
    }

    private var appLockRowValue: String {
        switch appLock.state.pinStatus {
        case .set: "On"
        case .notSet: "Off"
        case .unavailable: "Unavailable"
        }
    }

    private func dismissPINFlowsWithoutAnimation() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            openSetupAfterAuthentication = false
            pinAction = nil
            showSetPIN = false
        }
    }

    private func finishPINAuthentication() {
        if openSetupAfterAuthentication
            && !appLock.isLocked
            && appLock.state.phase == .active
            && appLock.state.pinStatus != .unavailable {
            showSetPIN = true
        } else {
            appLock.cancelPINChange()
        }
        openSetupAfterAuthentication = false
    }

    private func refreshSyncState() {
        appLock.refresh()
        armingHealth = FlintGroupStore()?.loadArmingHealth() ?? FlintArmingHealth()
        authStatus = AuthorizationCenter.shared.authorizationStatus
        observation = FlintProtectionObservation.load()
        sessionHealth = FlintSessionHealth.load()
        activeSession = FlintSessionController().activeSession
        #if DEBUG
        if let fixture = ShieldReminderNotePreviewFixture.load() {
            shieldNoteReadState = fixture.readState
        } else {
            shieldNoteReadState = FlintShieldReminderNoteStore.shared.readState()
        }
        #else
        shieldNoteReadState = FlintShieldReminderNoteStore.shared.readState()
        #endif
    }

    private func refresh() {
        guard announcementGate.isVisible else { return }
        refreshSyncState()
        let request = passRefresh.beginRefresh()
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            let result = await FlintEmergencyPassController.displayStatus()
            guard !Task.isCancelled else { return }
            let applied = passRefresh.finishRefresh(try? result.get(), id: request)
            guard applied else { return }
            refreshSyncState()
            postPendingRecheckAnnouncementIfReady(
                canAnnounceFromThisCompletion: applied,
                isTaskCancelled: Task.isCancelled
            )
        }
    }

    private func recheckProtection(trigger: FlintProtectionTrigger = .manualRepair) {
        guard passRefresh.beginRecheck() else { return }
        if trigger != .manualRepair {
            announcementGate.markManualRecheckStarted()
        }
        recheckTask?.cancel()
        recheckTask = Task { @MainActor in
            let updatedObservation = await FlintProtectionReconciler.shared.reconcile(trigger: trigger)
            guard !Task.isCancelled else { return }
            refreshSyncState()
            let request = passRefresh.beginRefresh()
            refreshTask?.cancel()
            let result = await FlintEmergencyPassController.displayStatus()
            guard !Task.isCancelled else { return }
            _ = passRefresh.finishRefresh(try? result.get(), id: request)
            refreshSyncState()
            passRefresh.finishRecheck()
            if trigger == .manualRepair {
                let storageReadable = FlintGroupStore()?.isProtectionStateReadable() ?? false
                let feedback = SettingsReapplyPresentation.feedbackMessage(
                    observation: updatedObservation,
                    allowsScreenTime: authStatus.flintAllowsScreenTime,
                    storageReadable: storageReadable,
                    recovery: recovery,
                    activeSession: activeSession != nil,
                    sessionHasCurrentIssue: sessionHasCurrentIssue
                )
                reapplyFeedback = feedback
                UIAccessibility.post(notification: .announcement, argument: feedback.text)
            } else {
                postPendingRecheckAnnouncementIfReady(
                    canAnnounceFromThisCompletion: true,
                    isTaskCancelled: Task.isCancelled
                )
            }
        }
    }

    private func postPendingRecheckAnnouncementIfReady(
        canAnnounceFromThisCompletion: Bool,
        isTaskCancelled: Bool
    ) {
        guard let announcement = announcementGate.consumeAnnouncementIfReady(
            canAnnounceFromThisCompletion: canAnnounceFromThisCompletion,
            isCheckInProgress: passRefresh.isCheckInProgress,
            isTaskCancelled: isTaskCancelled,
            recovery: recovery,
            evidenceHealthy: evidenceHealthy,
            allowsScreenTime: authStatus.flintAllowsScreenTime,
            authorizationCopy: authorizationCopy
        ) else {
            return
        }
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }

    private var health: FlintArmingHealth {
        SettingsDomainHealthPresentation.mergedHealth(observation: observation, armingHealth: armingHealth)
    }

    private var stale: Bool { observation?.isStale() ?? true }
    private var recovery: RuleRecoveryStatus? { passRefresh.recovery() }
    private var healthy: Bool { evidenceHealthy && recovery == .enforcing }
    private var showsWarningChrome: Bool {
        RuleRecoveryStatus.showsWarningChrome(during: recovery, healthy: evidenceHealthy)
    }
    private var evidenceHealthy: Bool {
        let currentFailures = health.domains.flatMap { domain, report in
            report.failures.filter {
                domain != "session" || $0.activityName == "session"
                    || (activeSession != nil && $0.activityName != "session.lastAttempt")
            }
        }
        let invalidReport = health.domains.values.contains {
            $0.recordUnreadable == true || $0.rearmFailed == true || $0.notAuthorized == true
                || ($0.suspendedUntil != nil && recovery == .enforcing)
        }
        return !invalidReport && authStatus.flintAllowsScreenTime && currentFailures.isEmpty && !stale
            && !FlintSessionHealthPresentation.hasCurrentIssue(health: sessionHealth, active: activeSession,
                                                               report: health.domains["session"])
    }

    private var authorizationCopy: String {
        if authStatus.flintAllowsScreenTime { return "Screen Time access allowed" }
        switch authStatus {
        case .denied: return "Screen Time access denied or revoked"
        case .notDetermined: return "Screen Time access not requested"
        default: return "Screen Time access state unknown"
        }
    }

    private var healthCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    healthStatus
                    Spacer(minLength: 8)
                    rulesOnLabel
                }
                VStack(alignment: .leading, spacing: 10) {
                    healthStatus
                    rulesOnLabel
                }
            }
            FlintHairline()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    healthFact("Screen Time", authorizationShort)
                    healthFact("Background", backgroundShort)
                    healthFact("Emergency Pass", passPresentation.shortValue)
                }
                VStack(alignment: .leading, spacing: 10) {
                    healthFact("Screen Time", authorizationShort).frame(maxWidth: .infinity, alignment: .leading)
                    healthFact("Background", backgroundShort).frame(maxWidth: .infinity, alignment: .leading)
                    healthFact("Emergency Pass", passPresentation.shortValue).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            FlintHairline()
            VStack(alignment: .leading, spacing: 8) {
                check(authStatus.flintAllowsScreenTime, authorizationCopy)
                if stale {
                    check(false, observation == nil ? "Protection has never been checked by Flint."
                        : "The last protection check is stale. Reopen Flint to check again.")
                }
                ForEach(health.domains.keys.sorted(), id: \.self) { domain in
                    if let report = health.domains[domain] {
                        let row = SettingsDomainHealthPresentation(
                            domain: domain,
                            report: report,
                            activeSession: activeSession != nil,
                            sessionHasCurrentIssue: sessionHasCurrentIssue
                        )
                        switch row.style {
                        case .muted:
                            Text(row.text)
                                .font(FlintFont.text(13))
                                .foregroundStyle(FlintBrand.stone)
                                .fixedSize(horizontal: false, vertical: true)
                        case let .check(ok):
                            check(ok, row.text)
                        }
                        ForEach(Array(report.failures.enumerated()), id: \.offset) { _, failure in
                            Text("\(causeTitle(failure.activityName, domain: domain)) — \(failure.reason)")
                                .font(FlintFont.text(12))
                                .foregroundStyle(FlintBrand.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                ForEach(Array(FlintSessionHealthPresentation.messages(health: sessionHealth,
                    report: health.domains["session"], active: activeSession).enumerated()), id: \.offset) { _, message in
                    Text(message).font(FlintFont.text(12)).foregroundStyle(FlintBrand.mist)
                }
                Text("Registration does not verify that a shield or background callback took effect.")
                    .font(FlintFont.text(12)).foregroundStyle(FlintBrand.stone)
                if passPresentation.isChecking {
                    Text(passPresentation.checkLabel)
                        .font(FlintFont.text(13))
                        .foregroundStyle(FlintBrand.stone)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    check(passPresentation.checkOK, passPresentation.checkLabel)
                }
                if health.isNearCap {
                    Text("Flint last armed \(health.armedTotal) protection activities. iOS does not publish a fixed "
                         + "limit; refusals have been observed around \(FlintArmingHealth.observedActivityThreshold). "
                         + "Consider merging schedules or removing unused rules before adding more.")
                        .font(FlintFont.text(12))
                        .foregroundStyle(FlintBrand.emberText)
                }
                Text(SettingsReapplyPresentation.lastCheckedLine(observation: observation))
                    .font(FlintFont.text(12))
                    .foregroundStyle(FlintBrand.stone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.health.lastChecked")
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    repairActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    repairActions
                }
            }
            .padding(.top, 4)

            if let feedback = reapplyFeedback {
                Text(feedback.text)
                    .font(FlintFont.text(12))
                    .foregroundStyle(feedback.isError ? FlintBrand.danger : FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.health.reapplyFeedback")
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(showsWarningChrome ? FlintBrand.danger.opacity(0.6) : FlintBrand.border,
                              lineWidth: showsWarningChrome ? 1.5 : 1)
        )
    }

    @ViewBuilder private var repairActions: some View {
        let isReapplying = passRefresh.showsRecheckProgress
        let isCheckInProgress = passRefresh.isCheckInProgress
        let allowsScreenTime = authStatus.flintAllowsScreenTime
        Button(SettingsReapplyPresentation.buttonTitle(isRunning: isReapplying, healthy: healthy)) {
            recheckProtection(trigger: .manualRepair)
        }
        .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
        .disabled(SettingsReapplyPresentation.isButtonDisabled(isRunning: isCheckInProgress, allowsScreenTime: allowsScreenTime))
        .accessibilityIdentifier("settings.health.reapply")
        .accessibilityHint(SettingsReapplyPresentation.disabledAccessibilityHint(
            allowsScreenTime: allowsScreenTime,
            isReapplying: isReapplying,
            isCheckInProgress: isCheckInProgress
        ))

        if !allowsScreenTime {
            SettingsOpenSettingsLink(url: URL(string: UIApplication.openSettingsURLString)!)
        }
    }

    private var healthStatus: some View {
        let dotOuter: Color = showsWarningChrome ? FlintBrand.danger : (healthy ? FlintBrand.ember : FlintBrand.mist)
        let dotInner: Color = showsWarningChrome ? FlintBrand.danger : (healthy ? FlintBrand.emberText : FlintBrand.mist)
        return HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle().fill(dotOuter.opacity(0.16))
                    .frame(width: 40, height: 40)
                Circle().fill(dotInner)
                    .frame(width: 10, height: 10)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(RuleRecoveryStatus.headline(during: recovery, healthy: evidenceHealthy))
                    .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                Text(checkedLine)
                    .font(FlintFont.text(13, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var rulesOnLabel: some View {
        let count = enabledRuleCount
        return Text(count.map { $0 == 0 ? "No rules on" : "\($0) \($0 == 1 ? "rule" : "rules") on" } ?? "Rules unavailable")
            .font(FlintFont.text(12, weight: .semibold))
            .foregroundStyle(count == 0 ? FlintBrand.mist : FlintBrand.emberText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func healthFact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(FlintFont.text(12, weight: .semibold))
                .foregroundStyle(FlintBrand.bone)
            Text(value)
                .font(FlintFont.text(12))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var enabledRuleCount: Int? {
        let store = FlintGroupStore()
        guard let schedules = store?.loadRules()?.filter(\.enabled).count else { return nil }
        guard let limits = FlintLimitsController().limitsIfAvailable()?.filter(\.enabled).count,
              let opens = FlintOpenLimitsController().rulesIfAvailable()?.filter(\.enabled).count else { return nil }
        guard let cooldowns = FlintUsageCooldownController().rulesIfAvailable()?.filter(\.enabled).count else { return nil }
        return schedules + limits + opens + cooldowns
    }

    private var checkedLine: String { RuleRecoveryStatus.checkedLine(observation?.observedAt) }

    private var authorizationShort: String {
        if authStatus.flintAllowsScreenTime { return "Allowed" }
        return switch authStatus {
        case .denied: "Off"
        case .notDetermined: "Not asked"
        default: "Unknown"
        }
    }

    private var backgroundShort: String {
        RuleRecoveryStatus.background(during: recovery, healthy: evidenceHealthy, checked: observation != nil, stale: stale)
    }

    private var passPresentation: SettingsEmergencyPassPresentation {
        SettingsEmergencyPassPresentation(status: passRefresh.status, checking: passRefresh.isCheckingPass)
    }

    private var sessionHasCurrentIssue: Bool {
        FlintSessionHealthPresentation.hasCurrentIssue(health: sessionHealth, active: activeSession,
                                                        report: health.domains["session"])
    }

    private func domainTitle(_ domain: String) -> String {
        SettingsDomainHealthPresentation.domainTitle(domain)
    }

    private func causeTitle(_ name: String, domain: String) -> String {
        if name == "session.lastAttempt" { return "Last session attempt" }
        if domain == "session" { return activeSession?.name ?? "Focus session" }
        if let rule = FlintGroupStore()?.loadRules()?.first(where: { $0.monitorName == name }) { return FlintDisplayText.trimmedName(rule.name, fallback: "Schedule") }
        if let rule = FlintGroupStore()?.loadLimits().first(where: { $0.activityName == name }) { return FlintDisplayText.trimmedName(rule.name, fallback: "Time limit") }
        if let rule = FlintOpenLimitRule.loadAll().first(where: { $0.activityName == name }) { return FlintDisplayText.trimmedName(rule.name, fallback: "Open limit") }
        if domain == "usageCooldowns",
           let rule = FlintUsageCooldownController().rules().first(where: { $0.id == name || name.contains($0.id) }) {
            return FlintDisplayText.trimmedName(rule.name, fallback: "Usage cooldown")
        }
        return domainTitle(domain)
    }

    private func check(_ ok: Bool, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: ok ? "checkmark" : "exclamationmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(ok ? FlintBrand.bone : FlintBrand.danger)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text).font(FlintFont.text(13)).foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(SettingsAccessibilityHelpers.checkAccessibilityLabel(ok: ok, text: text))
    }
}

/// Opt-in Harder early-stop typing-check card in You -> Rule protection.
/// Off by default; locks ON while an active Harder session has frozen `typingChallenge == true`.
struct HarderTypingChallengeSetting: View {
    let activeSession: FlintActiveSession?
    @AppStorage(FlintTypingChallengePreference.key) private var enabled = false

    init(activeSession: FlintActiveSession? = nil) {
        self.activeSession = activeSession
    }

    private var isLockedOn: Bool {
        !FlintTypingChallengePreference.canDisable(activeSession: activeSession)
    }

    private var toggleValue: Bool {
        isLockedOn ? true : enabled
    }

    static let idleCaption = "After the Harder wait, type a short phrase before ending early. Off by default."
    static let lockedCaption = "Locked on while your Harder session is running."

    var body: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(
                    get: { toggleValue },
                    set: { next in
                        guard next || !isLockedOn else { return }
                        enabled = next
                    }
                )) {
                    Text("Typing check for Harder early stop")
                        .flintRowTitle()
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(EmberToggleStyle())
                .frame(minHeight: 44)
                .disabled(isLockedOn)
                .accessibilityIdentifier("settings.harderTypingChallenge")
                .accessibilityHint(
                    isLockedOn
                        ? Self.lockedCaption
                        : "After the Harder wait, type a short phrase before ending early."
                )

                Text(isLockedOn ? Self.lockedCaption : Self.idleCaption)
                    .font(FlintFont.text(12))
                    .foregroundStyle(isLockedOn ? FlintBrand.emberText : FlintBrand.stone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.harderTypingChallenge.caption")
            }
        }
    }
}

struct SettingsYouHeader: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                title
                Spacer(minLength: 8)
                pill
            }
            VStack(alignment: .leading, spacing: 8) {
                title
                pill
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: some View {
        Text("You")
            .flintTitle(32)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var pill: some View {
        FlintDotPill(text: "No account", tint: FlintBrand.mist, dot: nil, icon: "lock", allowsWrapping: true)
    }
}

struct SettingsOpenSettingsLink: View {
    let url: URL
    @Environment(\.dynamicTypeSize) private var typeSize

    static func cornerRadius(accessibilitySize: Bool) -> CGFloat {
        GhostButtonStyle.cornerRadius(for: 44, accessibilitySize: accessibilitySize)
    }

    var body: some View {
        let ax = typeSize.isAccessibilitySize
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius(accessibilitySize: ax), style: .continuous)
        Link("Open Settings", destination: url)
            .font(FlintFont.text(13, weight: .semibold))
            .foregroundStyle(FlintBrand.emberText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, GhostButtonStyle.horizontalPadding(accessibilitySize: ax))
            .padding(.vertical, GhostButtonStyle.verticalPadding(accessibilitySize: ax))
            .frame(minHeight: 44)
            .background(shape.fill(FlintBrand.bone(0.06)))
            .overlay(
                shape.strokeBorder(
                    FlintBrand.emberText.opacity(0.6),
                    lineWidth: GhostButtonStyle.borderWidth(accessibilitySize: ax)
                )
            )
            .contentShape(shape)
    }
}

enum SettingsAccessibilityHelpers {
    static func checkAccessibilityLabel(ok: Bool, text: String) -> String {
        "\(ok ? "OK" : "Needs attention"): \(text)"
    }

    static func openSettingsCornerRadius(accessibilitySize: Bool) -> CGFloat {
        SettingsOpenSettingsLink.cornerRadius(accessibilitySize: accessibilitySize)
    }

    static func recheckAnnouncement(
        recovery: RuleRecoveryStatus?,
        evidenceHealthy: Bool,
        allowsScreenTime: Bool,
        authorizationCopy: String
    ) -> String? {
        guard let recovery else { return nil }
        let effectiveHealthy = evidenceHealthy && allowsScreenTime
        let headline = RuleRecoveryStatus.headline(during: recovery, healthy: effectiveHealthy)
        if !allowsScreenTime {
            return "\(headline). \(authorizationCopy)."
        }
        return headline
    }
}

/// Tracks screen visibility and pending manual-recheck VoiceOver announcements in `SettingsView`
/// so a concurrent `refresh()` superseding `recheckProtection()` still announces once on screen,
/// while off-screen, cancelled, or stale completions never post VoiceOver announcements.
struct SettingsRecheckAnnouncementGate: Equatable {
    private(set) var isVisible = false
    private(set) var pendingRecheckAnnouncement = false

    mutating func appear() {
        isVisible = true
    }

    mutating func disappear() {
        isVisible = false
        pendingRecheckAnnouncement = false
    }

    mutating func markManualRecheckStarted() {
        guard isVisible else { return }
        pendingRecheckAnnouncement = true
    }

    mutating func consumeAnnouncementIfReady(
        canAnnounceFromThisCompletion: Bool,
        isCheckInProgress: Bool,
        isTaskCancelled: Bool,
        recovery: RuleRecoveryStatus?,
        evidenceHealthy: Bool,
        allowsScreenTime: Bool,
        authorizationCopy: String
    ) -> String? {
        guard isVisible, !isTaskCancelled, pendingRecheckAnnouncement else { return nil }
        guard canAnnounceFromThisCompletion, !isCheckInProgress else { return nil }
        guard let announcement = SettingsAccessibilityHelpers.recheckAnnouncement(
            recovery: recovery,
            evidenceHealthy: evidenceHealthy,
            allowsScreenTime: allowsScreenTime,
            authorizationCopy: authorizationCopy
        ) else {
            return nil
        }
        pendingRecheckAnnouncement = false
        return announcement
    }
}

/// Pure presentation for one domain row in the You screen's protection health card.
/// Keeps emergency-recovery suspension, non-verifiable layers, and normal funnel rows
/// consistent and directly testable without rendering SwiftUI views.
struct SettingsDomainHealthPresentation: Equatable {
    enum Style: Equatable {
        case muted
        case check(ok: Bool)
    }

    let text: String
    let style: Style

    static func domainTitle(_ domain: String) -> String {
        switch domain {
        case "session": return "Focus session"
        case "schedules": return "Schedules"
        case "limits": return "Time Limits"
        case "openLimits": return "Open Limits"
        case "usageCooldowns": return "Usage Cooldowns"
        case "delayedBlock": return "Delayed Block"
        case "webRestrictions": return "Website rules"
        case "removalGuard": return "App deletion guard"
        default: return "Protection"
        }
    }

    static func mergedHealth(
        observation: FlintProtectionObservation?,
        armingHealth: FlintArmingHealth
    ) -> FlintArmingHealth {
        var domains = observation?.domains ?? [:]
        for (name, report) in armingHealth.domains {
            if domains[name] == nil || report.updatedAt >= domains[name]!.updatedAt { domains[name] = report }
        }
        return FlintArmingHealth(domains: domains)
    }

    init(
        domain: String,
        report: FlintArmingHealth.DomainReport,
        activeSession: Bool = false,
        sessionHasCurrentIssue: Bool = false
    ) {
        let title = Self.domainTitle(domain)
        if let until = report.suspendedUntil {
            text = "\(title): suspended for recovery until \(FlintEmergencyPassStatus.dateText(until))"
            style = .muted
            return
        }
        if domain == "webRestrictions" {
            text = "Website rules: \(report.armed) applied (not independently verifiable)"
            style = .muted
            return
        }
        if domain == "removalGuard" {
            text = "App deletion guard: \(report.armed == 1 ? "requested from Screen Time" : "not requested"). Results vary by iOS version."
            style = .muted
            return
        }
        let summary = "\(title): \(report.enabled) enabled · \(report.attempted) attempted · \(report.armed) armed · "
            + (report.observed.map { "\($0) observed registered" } ?? "registration not observed")
        let currentFailure = report.failures.contains {
            domain != "session" || $0.activityName == "session"
                || (activeSession && $0.activityName != "session.lastAttempt")
        }
        text = summary
        if !currentFailure && (report.enabled == 0 || (domain == "session" && !sessionHasCurrentIssue)) {
            style = .muted
        } else {
            style = .check(ok: !currentFailure && report.observed != nil)
        }
    }
}

/// Pure presentation for the You screen's Emergency Pass fact, health check row, and action card.
/// Uses `hasAvailablePass` rather than `isAvailable` so an unspent pass with no active rules
/// (`.nothingToRecover`) displays consistently as Available without a warning icon.
struct SettingsEmergencyPassPresentation: Equatable {
    let shortValue: String
    let checkOK: Bool
    let isChecking: Bool
    let checkLabel: String
    let actionDetail: String
    let actionTrailing: String

    init(status: FlintEmergencyPassStatus?, checking: Bool = false) {
        if checking {
            shortValue = "Checking…"
            checkOK = false
            isChecking = true
            checkLabel = "Emergency Pass · Checking status…"
            actionDetail = "Checking status…"
            actionTrailing = "Details"
            return
        }
        isChecking = false
        let label = status?.label ?? "Protection state unavailable"
        actionDetail = label
        checkLabel = "Emergency Pass · \(label)"
        guard let status else {
            shortValue = "Unavailable"
            checkOK = false
            actionTrailing = "Details"
            return
        }
        if status.needsApplication {
            shortValue = "Needs attention"
            checkOK = false
            actionTrailing = "Details"
        } else if status.pass.isRecovering {
            shortValue = "Recovering"
            checkOK = false
            actionTrailing = "Details"
        } else if status.hasAvailablePass {
            shortValue = "Available"
            checkOK = true
            actionTrailing = "Available"
        } else {
            shortValue = status.nextAvailableAt.map {
                "Next \($0.formatted(.dateTime.month(.abbreviated).day()))"
            } ?? "Unavailable"
            checkOK = false
            actionTrailing = "Details"
        }
    }
}

@MainActor
final class CompletionNotificationSettingsModel: ObservableObject {
    static let breakEndingAccessibilityID = "settings.notifications.breakEnding.toggle"
    static let preBlockAccessibilityID = "settings.notifications.preBlock.toggle"
    static let settingsLinkAccessibilityID = "settings.completionNotifications.settings"

    @Published private(set) var status: UNAuthorizationStatus?
    @Published private(set) var isRequesting = false
    @Published private(set) var enabled = true
    @Published private(set) var breakEndingEnabled = false
    @Published private(set) var preBlockEnabled = false
    private let notifier: FlintCompletionNotifier

    init(notifier: FlintCompletionNotifier = .shared) {
        self.notifier = notifier
        self.enabled = notifier.isEnabled
        self.breakEndingEnabled = notifier.isBreakEndingEnabled
        self.preBlockEnabled = notifier.isPreBlockEnabled
    }

    var allowed: Bool { status.map(FlintCompletionNotifier.isAuthorized) == true }
    var canToggle: Bool { Self.canToggle(status: status, isRequesting: isRequesting) }
    var breakEndingIsOn: Bool { allowed && breakEndingEnabled }
    var preBlockIsOn: Bool { allowed && preBlockEnabled }
    var statusText: String { Self.statusText(status: status, enabled: enabled) }
    var showsSettingsLink: Bool { Self.showsSettingsLink(status: status) }

    static func canToggle(status: UNAuthorizationStatus?, isRequesting: Bool) -> Bool {
        guard let status, !isRequesting else { return false }
        return FlintCompletionNotifier.isAuthorized(status) || status == .notDetermined
    }

    static func breakEndingHint(status: UNAuthorizationStatus?, canToggle: Bool) -> String {
        if !canToggle && status == .denied {
            return "Unavailable while iOS notifications are off. Use Open iOS Settings below."
        }
        return "Off by default. Sends a local alert 1 minute before a 5-minute break ends."
    }

    static func preBlockHint(status: UNAuthorizationStatus?, canToggle: Bool) -> String {
        if !canToggle && status == .denied {
            return "Unavailable while iOS notifications are off. Use Open iOS Settings below."
        }
        return "Off by default. Sends a local alert 5 minutes before a scheduled block starts."
    }

    static func statusText(status: UNAuthorizationStatus?, enabled: Bool) -> String {
        guard let status else { return "Checking…" }
        switch status {
        case .notDetermined: return "Optional"
        case .denied: return "Off in Settings"
        case .authorized: return enabled ? "On" : "Off"
        case .provisional: return enabled ? "On (quiet)" : "Off (quiet permission)"
        case .ephemeral: return enabled ? "On (temporary)" : "Off (temporary permission)"
        @unknown default: return "Check Settings"
        }
    }
    static func showsSettingsLink(status: UNAuthorizationStatus?) -> Bool {
        guard let status else { return false }
        switch status {
        case .notDetermined, .authorized: return false
        case .denied, .provisional, .ephemeral: return true
        @unknown default: return true
        }
    }
    func refresh() {
        notifier.authorizationStatus { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                let previouslyAllowed = self.allowed
                self.status = status
                self.enabled = self.notifier.isEnabled
                self.breakEndingEnabled = self.notifier.isBreakEndingEnabled
                self.preBlockEnabled = self.notifier.isPreBlockEnabled
                if !previouslyAllowed && self.allowed && (self.breakEndingEnabled || self.preBlockEnabled) {
                    self.notifier.reconcileHeadsUpWarnings()
                }
            }
        }
    }
    func request() {
        guard !isRequesting, status == .notDetermined else { return }
        isRequesting = true
        notifier.requestPermission { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRequesting = false
                self.refresh()
            }
        }
    }
    func setEnabled(_ value: Bool) { enabled = value; notifier.setEnabled(value) }

    func setBreakEndingEnabled(_ value: Bool) {
        guard canToggle else { return }
        if !value {
            breakEndingEnabled = false
            notifier.setBreakEndingEnabled(false)
            return
        }
        if allowed {
            breakEndingEnabled = true
            notifier.setBreakEndingEnabled(true)
        } else if status == .notDetermined {
            isRequesting = true
            notifier.enableBreakEndingWithPermission { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isRequesting = false
                    self.refresh()
                }
            }
        }
    }

    func setPreBlockEnabled(_ value: Bool) {
        guard canToggle else { return }
        if !value {
            preBlockEnabled = false
            notifier.setPreBlockEnabled(false)
            return
        }
        if allowed {
            preBlockEnabled = true
            notifier.setPreBlockEnabled(true)
        } else if status == .notDetermined {
            isRequesting = true
            notifier.enablePreBlockWithPermission { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isRequesting = false
                    self.refresh()
                }
            }
        }
    }
}

struct CompletionNotificationSettingsRow: View {
    @StateObject private var notifications = CompletionNotificationSettingsModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "bell")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(FlintBrand.emberText)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Notifications")
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Local alerts on this iPhone. Never shows app or site names.")
                        .font(FlintFont.text(13, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Rectangle().fill(FlintBrand.border).frame(height: 1)

            settingRow(
                title: "Session ended",
                subtitle: "A quiet nudge when a session ends."
            ) {
                trailingControl
            }

            Rectangle().fill(FlintBrand.border).frame(height: 1)

            settingRow(
                title: "Break ending warning",
                subtitle: "1 minute before a 5-minute break ends."
            ) {
                Toggle(isOn: Binding(
                    get: { notifications.breakEndingIsOn },
                    set: notifications.setBreakEndingEnabled
                )) {
                    Text("Break ending warning")
                }
                .toggleStyle(EmberToggleStyle(showsLabel: false))
                .disabled(!notifications.canToggle)
                .fixedSize()
                .accessibilityIdentifier(CompletionNotificationSettingsModel.breakEndingAccessibilityID)
                .accessibilityLabel("Break ending warning")
                .accessibilityHint(CompletionNotificationSettingsModel.breakEndingHint(
                    status: notifications.status,
                    canToggle: notifications.canToggle
                ))
            }

            Rectangle().fill(FlintBrand.border).frame(height: 1)

            settingRow(
                title: "Upcoming schedule warning",
                subtitle: "5 minutes before a scheduled block starts."
            ) {
                Toggle(isOn: Binding(
                    get: { notifications.preBlockIsOn },
                    set: notifications.setPreBlockEnabled
                )) {
                    Text("Upcoming schedule warning")
                }
                .toggleStyle(EmberToggleStyle(showsLabel: false))
                .disabled(!notifications.canToggle)
                .fixedSize()
                .accessibilityIdentifier(CompletionNotificationSettingsModel.preBlockAccessibilityID)
                .accessibilityLabel("Upcoming schedule warning")
                .accessibilityHint(CompletionNotificationSettingsModel.preBlockHint(
                    status: notifications.status,
                    canToggle: notifications.canToggle
                ))
            }

            if notifications.showsSettingsLink {
                VStack(alignment: .leading, spacing: 6) {
                    if notifications.status == .denied {
                        Text("Notifications are off in iOS Settings.")
                            .font(FlintFont.text(13, weight: .medium))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Link("Open iOS Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                        .font(FlintFont.text(14, weight: .semibold))
                        .foregroundStyle(FlintBrand.emberText)
                        .frame(minHeight: 44, alignment: .leading)
                        .accessibilityIdentifier(CompletionNotificationSettingsModel.settingsLinkAccessibilityID)
                }
            }

            Text("Optional and local-only. Schedule warnings refresh when you open Flint (up to 16 upcoming starts) and are not guaranteed after long offline periods.")
                .font(FlintFont.text(12))
                .foregroundStyle(FlintBrand.stone)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        .onAppear { notifications.refresh() }
        .onChange(of: scenePhase) { if $0 == .active { notifications.refresh() } }
    }

    @ViewBuilder
    private func settingRow<Control: View>(
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        let copy = VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(FlintFont.text(15, weight: .medium, relativeTo: .body))
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(FlintFont.text(13, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    copy
                    control()
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    copy
                    Spacer(minLength: 8)
                    control()
                }
            }
        }
        .frame(minHeight: 44, alignment: .leading)
    }

    @ViewBuilder private var trailingControl: some View {
        if notifications.allowed {
            Toggle(isOn: Binding(get: { notifications.enabled }, set: notifications.setEnabled)) {
                Text("Focus time notifications")
            }
            .toggleStyle(EmberToggleStyle(showsLabel: false))
            .fixedSize()
            .accessibilityIdentifier("settings.completionNotifications.toggle")
        } else if notifications.status == .notDetermined {
            Button(notifications.isRequesting ? "Requesting…" : "Enable", action: notifications.request)
                .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                .disabled(notifications.isRequesting)
                .accessibilityIdentifier("settings.completionNotifications.request")
        } else {
            Text(notifications.statusText)
                .font(FlintFont.text(12, weight: .semibold))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsReapplyFeedback: Equatable, Sendable {
    let text: String
    let isError: Bool
}

enum SettingsReapplyPresentation {
    static func lastCheckedLine(observation: FlintProtectionObservation?) -> String {
        if let observedAt = observation?.observedAt {
            return "Last checked: \(observedAt.formatted(date: .omitted, time: .shortened))"
        }
        return "Not checked yet"
    }

    static func buttonTitle(isRunning: Bool, healthy: Bool) -> String {
        if isRunning { return "Re-applying rules…" }
        return healthy ? "Re-apply active rules" : "Check & re-apply rules"
    }

    static func isButtonDisabled(isRunning: Bool, allowsScreenTime: Bool) -> Bool {
        isRunning || !allowsScreenTime
    }

    static func disabledAccessibilityHint(
        allowsScreenTime: Bool,
        isReapplying: Bool,
        isCheckInProgress: Bool
    ) -> String {
        if !allowsScreenTime {
            return "Allow Screen Time access in Settings before re-applying rules."
        }
        if isReapplying {
            return "Re-applying active rules now."
        }
        if isCheckInProgress {
            return "Checking protection status now."
        }
        return ""
    }

    static func feedbackMessage(
        observation: FlintProtectionObservation,
        allowsScreenTime: Bool,
        storageReadable: Bool,
        recovery: RuleRecoveryStatus? = nil,
        activeSession: Bool = false,
        sessionHasCurrentIssue: Bool = false
    ) -> SettingsReapplyFeedback {
        let hasNotAuthorized = observation.domains.values.contains { $0.notAuthorized == true }
        if !allowsScreenTime || hasNotAuthorized {
            return SettingsReapplyFeedback(
                text: "Screen Time access is off. Turn it on in Settings, then re-apply active rules.",
                isError: true
            )
        }
        let hasRecoveryFailure = observation.domains.values.contains { report in
            report.failures.contains { $0.reason.localizedCaseInsensitiveContains("recovery") }
        }
        if !storageReadable || hasRecoveryFailure || recovery == .unavailable {
            return SettingsReapplyFeedback(
                text: "Couldn’t read saved rules right now. Your existing blocks weren’t changed. Try again in a moment.",
                isError: true
            )
        }
        if recovery == .applying {
            return SettingsReapplyFeedback(
                text: "Emergency Pass recovery is still finishing. Try again in a moment.",
                isError: true
            )
        }
        let domainSuspendedUntil = observation.domains.values.compactMap(\.suspendedUntil).max()
        let pausedUntil: Date?
        if case let .paused(until)? = recovery {
            pausedUntil = until
        } else if recovery != .enforcing {
            pausedUntil = domainSuspendedUntil
        } else {
            pausedUntil = nil
        }
        if let pausedUntil {
            let resumeTime = pausedUntil.formatted(date: .omitted, time: .shortened)
            return SettingsReapplyFeedback(
                text: "Protection is paused for Emergency Pass recovery until \(resumeTime). Active rules weren’t re-applied.",
                isError: false
            )
        }
        let hasCurrentFailure = observation.domains.contains { domain, report in
            report.failures.contains { failure in
                domain != "session"
                    || failure.activityName == "session"
                    || (activeSession && failure.activityName != "session.lastAttempt")
            }
        }
        let hasDomainIssue = hasCurrentFailure || sessionHasCurrentIssue || observation.domains.values.contains { report in
            report.rearmFailed == true
                || report.recordUnreadable == true
                || (report.suspendedUntil != nil && recovery == .enforcing)
        }
        if hasDomainIssue {
            return SettingsReapplyFeedback(
                text: "Some rules still need attention. Review the items above.",
                isError: true
            )
        }
        let time = observation.observedAt.formatted(date: .omitted, time: .shortened)
        return SettingsReapplyFeedback(
            text: "Active rules re-applied. Last checked at \(time).",
            isError: false
        )
    }
}
