import SwiftUI
import UIKit
import FlintCore

enum SessionBreakActionLayout {
    static let resumeButtonTitle = "Resume block now"

    static func endButtonTitle(for level: BreakLevel) -> String? {
        switch level {
        case .easy: return "End session"
        case .harder: return "End early"
        case .hardcore: return nil
        }
    }

    static func requiresEndConfirmationDialog(for level: BreakLevel) -> Bool {
        level == .easy
    }

    static func breakStatusAccessibilityLabel(applicationPending: Bool, remaining: TimeInterval) -> String {
        applicationPending ? "Applying break" : "Break, \(SessionView.spoken(remaining)) left"
    }
}

/// A running session: remaining time, end time, single icon stack without duplicate overflow,
/// release terms, and the exit controls permitted by the break level.
struct SessionView: View {
    @ObservedObject var vm: SessionViewModel
    @ObservedObject var auth: AuthorizationModel
    var readRecoveryGate: () -> FlintPassRecoveryGate

    @MainActor
    init(
        vm: SessionViewModel,
        auth: AuthorizationModel? = nil,
        readRecoveryGate: @escaping () -> FlintPassRecoveryGate = {
            #if DEBUG
            if let override = SessionTightenPreviewFixture.recoveryGateOverride() {
                return override
            }
            #endif
            return FlintPassRecoveryGate.read()
        }
    ) {
        self.vm = vm
        self.auth = auth ?? AuthorizationModel()
        self.readRecoveryGate = readRecoveryGate
        _recoveryGate = State(initialValue: readRecoveryGate())
    }

    @State private var showPass = false
    @State private var showTightenSheet = false
    @State private var tightenSessionID: String?
    @State private var showExtendSheet = false
    @State private var extendSessionID: String?
    @State private var passStatus: FlintEmergencyPassStatus?
    @State private var recoveryGate: FlintPassRecoveryGate = .enforcing
    @State private var passRefreshID = UUID()
    @State private var lastObservedBreakID: String?
    @State private var breakHydrated = false
    @State private var confirmingEndSessionDuringBreak = false
    @State private var typingChallengePhrase: String?
    @State private var lastTypingChallengePhrase: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme

    private var liveGate: FlintLiveProtectionGate {
        FlintLiveProtectionGate.evaluate(authorized: auth.isApproved, recoveryGate: recoveryGate)
    }

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                EmberLandscape(horizonOffset: 8, orbCenter: nil)
                if !typeSize.isAccessibilitySize {
                    SunArc(progress: vm.progress)
                }
            } else {
                FlintGroundBackground(fadeHeight: 280, glow: 0.14)
            }

            if let active = vm.active {
                let displayName = FlintDisplayText.trimmedName(active.name, fallback: "Focus session")
                if typeSize.isAccessibilitySize {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 16) {
                            sessionHeaderPills(active, displayName: displayName)
                            sessionCountdown(active)
                                .frame(maxWidth: .infinity)
                            Text("Breathe with the light.")
                                .font(FlintFont.display(17))
                                .foregroundStyle(FlintBrand.softBone)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 12) {
                                if !liveGate.isEnforcing {
                                    sessionProtectionWarning(liveGate)
                                }
                                controlBar(active)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 32)
                    }
                } else {
                    VStack(spacing: 0) {
                        sessionHeaderPills(active, displayName: displayName)
                        sessionCountdown(active)
                        Spacer(minLength: 12)
                        Text("Breathe with the light.")
                            .font(FlintFont.display(17))
                            .foregroundStyle(FlintBrand.softBone)
                            .padding(.bottom, 16)
                        VStack(alignment: .leading, spacing: 12) {
                            if !liveGate.isEnforcing {
                                sessionProtectionWarning(liveGate)
                            }
                            controlBar(active)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 32)
                }
            }

            if showPass {
                EmergencyPassSheet(
                    onKeep: { withAnimation(.easeOut(duration: 0.3)) { showPass = false } },
                    onApplied: {
                        recoveryGate = readRecoveryGate()
                        vm.emergencyPassDidApply()
                        showPass = false
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .fullScreenCover(isPresented: Binding(get: { vm.harderStop != nil }, set: { if !$0 { cancelHarderStopFlow() } })) {
            if let wait = vm.harderStop {
                if vm.activeRequiresTypingChallenge, let phrase = typingChallengePhrase {
                    HarderTypingChallengeView(
                        phrase: phrase,
                        onBack: cancelHarderStopFlow,
                        onConfirmStop: confirmHarderStopAfterTyping
                    )
                } else if vm.activeRequiresTypingChallenge {
                    BreakWaitView(
                        wait: wait,
                        onBack: cancelHarderStopFlow,
                        onStop: beginTypingChallengeIfReady,
                        finalAction: "Continue to typing check",
                        explanation: "After the wait, type a short phrase to end early. If the urge has passed, go back — that doesn't count against you.",
                        readyExplanation: "Your wait is complete. Continue to the typing check to end early, or go back to keep focusing."
                    )
                } else {
                    BreakWaitView(wait: wait, onBack: vm.cancelStop, onStop: vm.confirmStop)
                }
            }
        }
        .onChange(of: vm.harderStop) { wait in
            if wait == nil {
                typingChallengePhrase = nil
            }
        }
        .fullScreenCover(isPresented: Binding(get: { vm.breakWait != nil }, set: { if !$0 { vm.cancelBreak() } })) {
            if let wait = vm.breakWait {
                BreakWaitView(wait: wait, onBack: vm.cancelBreak, onStop: vm.confirmBreak,
                    finalAction: "Take a 5-minute break", heading: "Harder · Break requested",
                    explanation: vm.breakPreview.message + " The session keeps running. Going back cancels the wait without spending it.",
                    readyExplanation: "Your wait is complete. Confirm up to 5 minutes of access. The session keeps running.")
            }
        }
        .alert("Take a 5-minute break", isPresented: $vm.confirmingBreak) {
            Button("Cancel", role: .cancel, action: vm.cancelBreak)
            Button("Take a 5-minute break", action: vm.confirmBreak)
        } message: { Text(vm.breakPreview.message) }
        .alert("End focus session?", isPresented: $confirmingEndSessionDuringBreak) {
            Button("Keep session", role: .cancel) {}
            Button("End session", role: .destructive, action: vm.stop)
        } message: {
            Text("Your break and focus session will end now. Blocked apps will stay accessible.")
        }
        .sheet(isPresented: $showTightenSheet) {
            if let active = vm.active {
                AddToSessionBlockSheet(
                    vm: vm,
                    expectedSessionID: tightenSessionID ?? active.id,
                    onClose: { showTightenSheet = false }
                )
            }
        }
        .sheet(isPresented: $showExtendSheet) {
            if let active = vm.active {
                ExtendSessionSheet(
                    vm: vm,
                    expectedSessionID: extendSessionID ?? active.id,
                    onClose: { showExtendSheet = false }
                )
            }
        }
        .onAppear {
            #if DEBUG
            vm.applyEasyBreakBudgetFixtureIfPresent()
            #endif
            auth.refresh()
            recoveryGate = readRecoveryGate()
            refreshPassStatus()
            vm.refreshBreakStatus()
            vm.refreshRemovalGuardOffPending()
            lastObservedBreakID = vm.ordinaryBreak?.grant.id
            breakHydrated = true
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                auth.refresh()
                recoveryGate = readRecoveryGate()
                refreshPassStatus()
                vm.refreshBreakStatus()
                vm.refreshRemovalGuardOffPending()
            }
        }
        .onChange(of: vm.ordinaryBreak?.grant.id) { newID in
            let previousID = lastObservedBreakID
            lastObservedBreakID = newID
            let currentGate = readRecoveryGate()
            if let message = Self.breakTransitionAnnouncement(
                previousID: previousID,
                newID: newID,
                hydrated: breakHydrated,
                resumingBreak: vm.resumingBreak,
                recoveryGate: currentGate,
                hasActiveSession: vm.active != nil
            ) {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        .onChange(of: vm.resumingBreak) { restoring in
            let currentGate = readRecoveryGate()
            if let message = Self.resumeCompletionAnnouncement(
                restoring: restoring,
                ordinaryBreakID: vm.ordinaryBreak?.grant.id,
                recoveryGate: currentGate,
                hasActiveSession: vm.active != nil
            ) {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        .onChange(of: vm.errorText) { message in
            guard let message, !message.isEmpty else { return }
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
            auth.refresh()
            recoveryGate = readRecoveryGate()
            refreshPassStatus()
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in
            recoveryGate = readRecoveryGate()
            refreshPassStatus()
        }
        .task(id: recoveryExpiryRefreshDate) {
            guard let target = recoveryExpiryRefreshDate else { return }
            let delay = max(0.1, target.timeIntervalSinceNow)
            let nanos = UInt64(min(delay, 86_400) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            auth.refresh()
            recoveryGate = readRecoveryGate()
            refreshPassStatus()
        }
    }

    private var recoveryExpiryRefreshDate: Date? {
        FlintExpiryRefreshSchedule.nextRefreshDate(now: Date(), recoveryGate: recoveryGate)
    }

    private func sessionHeaderPills(_ active: FlintActiveSession, displayName: String) -> some View {
        let levelPill = FlintDotPill(
            text: levelName(active.breakLevel),
            tint: FlintBrand.emberText,
            dot: nil,
            icon: active.breakLevel == .easy ? "lock.open" : "lock"
        )
        .accessibilityLabel("\(levelName(active.breakLevel)) break level")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                FlintDotPill(text: displayName, tint: FlintBrand.bone)
                Spacer(minLength: 8)
                levelPill
            }
            VStack(alignment: .leading, spacing: 8) {
                FlintDotPill(text: displayName, tint: FlintBrand.bone)
                levelPill
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func sessionCountdown(_ active: FlintActiveSession) -> some View {
        if active.endsAt != nil {
            VStack(spacing: 8) {
                if let phase = vm.phaseLine {
                    Text(phase)
                        .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.emberText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("session.pomodoro.phase")
                }
                Text(Self.clock(vm.remaining))
                    .flintNumber(84)
                    .accessibilityLabel("\(Self.spoken(vm.remaining)) left")
                Text(endsLine(active))
                    .flintSecondary(14)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(spokenEndsLine(active))
            }
            .padding(.top, 16)
        } else {
            Text("No time limit")
                .flintTitle(34)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, typeSize.isAccessibilitySize ? 16 : 50)
        }
    }

    @ViewBuilder
    private func sessionProtectionWarning(_ gate: FlintLiveProtectionGate) -> some View {
        switch gate {
        case .enforcing:
            EmptyView()
        case .pausedUnauthorized:
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Screen Time access is off", systemImage: "exclamationmark.triangle")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.emberText)
                    Text("This session stays on its schedule, but blocking is paused until Screen Time access is restored.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                    AuthorizationControls(auth: auth, identifierPrefix: "session.authorization")
                }
            }
            .accessibilityIdentifier("session.protection.warning")
        case let .suspendedRecovery(until):
            let now = vm.sessionClock.now()
            let calendar = vm.sessionClock.calendar()
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Protection paused for recovery", systemImage: "shield.slash")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.emberText)
                    Text("Emergency Pass suspended blocking until \(FlintEndTimeFormatting.display(until, relativeTo: now, calendar: calendar)).")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Emergency Pass suspended blocking until \(FlintEndTimeFormatting.spoken(until, relativeTo: now, calendar: calendar)).")
                }
            }
            .accessibilityIdentifier("session.protection.warning")
        case .unavailable:
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Protection state unavailable", systemImage: "exclamationmark.triangle")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.emberText)
                    Text("Flint can’t verify whether blocking is active or paused for recovery right now. This session stays on its schedule.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("session.protection.warning")
        }
    }

    private func controlBar(_ active: FlintActiveSession) -> some View {
        let enforcing = liveGate.isEnforcing
        return VStack(alignment: .leading, spacing: 12) {
            if let resting = vm.activeSelection, SessionViewModel.count(of: resting) > 0 {
                let restingCount = SessionViewModel.count(of: resting)
                let scopeCopy: String = {
                    let summary = SessionViewModel.summary(of: resting)
                    switch liveGate {
                    case .enforcing:
                        return active.isAllowList
                            ? "Allow List · \(summary) available"
                            : "\(summary) resting"
                    case .pausedUnauthorized:
                        return "\(summary) selected · paused while Screen Time is off"
                    case .suspendedRecovery:
                        return "\(summary) selected · paused for recovery"
                    case .unavailable:
                        return "\(summary) selected · protection state unavailable"
                    }
                }()
                let spokenCopy: String = {
                    let summary = SessionViewModel.summary(of: resting)
                    switch liveGate {
                    case .enforcing:
                        return active.isAllowList
                            ? "Allow List, \(summary) available"
                            : "\(summary) resting"
                    case .pausedUnauthorized:
                        return "\(summary) selected, paused while Screen Time is off"
                    case .suspendedRecovery:
                        return "\(summary) selected, paused for recovery"
                    case .unavailable:
                        return "\(summary) selected, protection state unavailable"
                    }
                }()
                HStack(spacing: 10) {
                    FlintAppIconStack(
                        targets: resting.flintPickedTargets,
                        size: 32,
                        border: FlintBrand.card,
                        limit: 5,
                        resting: enforcing && !active.isAllowList,
                        totalCount: restingCount
                    )
                    Spacer(minLength: 8)
                    Text(scopeCopy)
                        .font(FlintFont.text(12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenCopy)
                .accessibilityIdentifier("session.resting.summary")
            }

            let showTighten = !active.isAllowList
            let showExtend = active.endsAt != nil && active.pomodoro == nil
            if showTighten && showExtend {
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 8) {
                        tightenActionButton(active, fixedSingleLine: false)
                        extendActionButton(active, fixedSingleLine: false)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            tightenActionButton(active, fixedSingleLine: true)
                            extendActionButton(active, fixedSingleLine: true)
                        }
                        VStack(spacing: 8) {
                            tightenActionButton(active, fixedSingleLine: false)
                            extendActionButton(active, fixedSingleLine: false)
                        }
                    }
                }
            } else if showTighten {
                tightenActionButton(active, fixedSingleLine: false)
            } else if showExtend {
                extendActionButton(active, fixedSingleLine: false)
            }

            if showTighten, let confirmation = vm.tightenConfirmationMessage {
                let bannerText = Text(confirmation)
                    .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("session.tighten.banner")
                let dismissButton = Button("Dismiss", action: vm.dismissTightenConfirmation)
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .accessibilityIdentifier("session.tighten.banner.dismiss")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        bannerText
                        Spacer(minLength: 8)
                        dismissButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        bannerText
                        dismissButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if showExtend, let extendConfirmation = vm.extendConfirmationMessage {
                let bannerText = Text(extendConfirmation)
                    .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("session.extend.banner")
                let dismissButton = Button("Dismiss", action: vm.dismissExtendConfirmation)
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .accessibilityIdentifier("session.extend.banner.dismiss")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        bannerText
                        Spacer(minLength: 8)
                        dismissButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        bannerText
                        dismissButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            FlintHairline()

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    levelSummary(active)
                    Spacer(minLength: 8)
                    passButton
                }
                VStack(alignment: .leading, spacing: 10) {
                    levelSummary(active)
                    passButton
                }
            }

            if vm.resumingBreak {
                Text("Applying protection")
                    .flintSecondary(12)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("session.break.status")
            } else if showsActiveBreakStatus {
                activeBreakControls(active)
            } else {
                breakStatusPreview(active)
                breakRow(active)
            }
            if let error = vm.errorText {
                Text(error).font(FlintFont.text(12)).foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("session.action.error")
            }
            if let notice = vm.breakNotice {
                let noticeText = Text(notice)
                    .flintSecondary(12)
                    .fixedSize(horizontal: false, vertical: true)
                let dismissButton = Button("Dismiss", action: vm.acknowledgeBreakNotice)
                    .buttonStyle(GhostButtonStyle(height: 44))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        noticeText
                        Spacer(minLength: 8)
                        dismissButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        noticeText
                        dismissButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(FlintBrand.card.opacity(0.94))
        )
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    private func tightenActionButton(_ active: FlintActiveSession, fixedSingleLine: Bool) -> some View {
        let disabledHint = tightenDisabledHint(for: active)
        return Button {
            tightenSessionID = active.id
            showTightenSheet = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Add more to block")
                    .fixedSize(horizontal: fixedSingleLine, vertical: false)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(GhostButtonStyle(height: 44))
        .disabled(disabledHint != nil)
        .accessibilityIdentifier("session.tighten.button")
        .accessibilityLabel("Add more to block")
        .accessibilityHint(
            disabledHint
                ?? "Adds extra apps, categories, or websites for the rest of this session without changing already blocked items."
        )
    }

    private func extendActionButton(_ active: FlintActiveSession, fixedSingleLine: Bool) -> some View {
        let disabledHint = extendDisabledHint(for: active)
        return Button {
            extendSessionID = active.id
            showExtendSheet = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "clock.badge.plus")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Extend session")
                    .fixedSize(horizontal: fixedSingleLine, vertical: false)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(GhostButtonStyle(height: 44))
        .disabled(disabledHint != nil)
        .accessibilityIdentifier("session.extend.button")
        .accessibilityLabel("Extend session")
        .accessibilityHint(
            disabledHint
                ?? "Adds more time to this session without shortening or weakening it."
        )
    }

    func extendDisabledHint(for active: FlintActiveSession) -> String? {
        if vm.ordinaryBreak != nil || vm.resumingBreak || showsActiveBreakStatus {
            return "Resume your session before extending it."
        }
        switch liveGate {
        case .enforcing:
            break
        case .pausedUnauthorized:
            return "Restore Screen Time access before extending this session."
        case .suspendedRecovery:
            return "Resume protection before extending this session."
        case .unavailable:
            return "Protection state unavailable right now."
        }
        let guardOff = vm.activeRemovalGuardOffPending
        if guardOff.pending {
            return SessionViewModel.extendErrorText(for: .removalGuardOffPending(until: guardOff.until))
        }
        if FlintSessionExtensionMath.maxAddableMinutes(for: active, clock: vm.sessionClock) < 1 {
            return "This session is already at the 23h 59m maximum."
        }
        return nil
    }

    private func tightenDisabledHint(for active: FlintActiveSession) -> String? {
        if vm.ordinaryBreak != nil || vm.resumingBreak {
            return "Resume your session before adding more to block."
        }
        switch liveGate {
        case .enforcing:
            break
        case .pausedUnauthorized:
            return "Restore Screen Time access before adding more to block."
        case .suspendedRecovery:
            return "Resume protection before adding more to block."
        case .unavailable:
            return "Protection state unavailable right now."
        }
        if vm.activeSelection == nil {
            return "Protection state unavailable right now."
        }
        return nil
    }

    private func levelSummary(_ active: FlintActiveSession) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(levelLine(active.breakLevel))
                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.bone)
            Text(levelDetail(active))
                .font(FlintFont.text(13, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(spokenLevelDetail(active))
        }
    }

    private var passButton: some View {
        Button {
            refreshPassStatus()
            withAnimation(.easeOut(duration: 0.3)) { showPass = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "key.viewfinder").font(.system(size: 13, weight: .medium))
                Text(passStatus?.hasAvailablePass == true ? "Pass · 1" : "Pass")
                    .font(FlintFont.text(13, weight: .semibold))
            }
        }
        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
        .accessibilityLabel("Emergency Pass, \(passStatus?.label ?? "protection state unavailable")")
    }

    static func resolvedEndDate(for active: FlintActiveSession, clock: FlintClock) -> Date? {
        active.stableLogicalEnd(clock: clock) ?? active.endsAt
    }

    static func endsLine(
        for active: FlintActiveSession,
        clock: FlintClock,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let resolvedCalendar = calendar ?? clock.calendar()
        var parts: [String] = []
        if let endsAt = resolvedEndDate(for: active, clock: clock) {
            let formatted = FlintEndTimeFormatting.atDisplay(
                endsAt,
                relativeTo: clock.now(),
                calendar: resolvedCalendar,
                timeZone: timeZone,
                locale: locale
            )
            parts.append("ends \(formatted)")
        }
        if let planned = active.plannedDuration {
            let minutes = Int((planned / 60).rounded())
            parts.append("\(minutes) min session")
        }
        return parts.joined(separator: " · ")
    }

    static func spokenEndsLine(
        for active: FlintActiveSession,
        clock: FlintClock,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        let resolvedCalendar = calendar ?? clock.calendar()
        var parts: [String] = []
        if let endsAt = resolvedEndDate(for: active, clock: clock) {
            let formatted = FlintEndTimeFormatting.atSpoken(
                endsAt,
                relativeTo: clock.now(),
                calendar: resolvedCalendar,
                timeZone: timeZone,
                locale: locale
            )
            parts.append("Ends \(formatted)")
        }
        if let planned = active.plannedDuration {
            let minutes = Int((planned / 60).rounded())
            parts.append("\(minutes)-minute session")
        }
        return parts.joined(separator: ", ")
    }

    private func endsLine(_ active: FlintActiveSession) -> String {
        Self.endsLine(for: active, clock: vm.sessionClock)
    }

    private func spokenEndsLine(_ active: FlintActiveSession) -> String {
        Self.spokenEndsLine(for: active, clock: vm.sessionClock)
    }

    private func beginTypingChallengeIfReady() {
        guard vm.activeRequiresTypingChallenge, let wait = vm.harderStop else { return }
        switch wait {
        case let .waiting(until, _):
            guard until <= Date() else { return }
        case .ready:
            break
        }
        let next = FlintTypingChallenge.nextPhrase(excluding: lastTypingChallengePhrase)
        lastTypingChallengePhrase = next
        typingChallengePhrase = next
    }

    private func cancelHarderStopFlow() {
        typingChallengePhrase = nil
        vm.cancelStop()
    }

    private func confirmHarderStopAfterTyping() {
        typingChallengePhrase = nil
        vm.confirmStop()
    }

    static func levelDetail(
        for active: FlintActiveSession,
        clock: FlintClock,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        switch active.breakLevel {
        case .easy: return "You can stop whenever you like."
        case .harder:
            return active.requiresTypingChallenge
                ? "Each early stop waits a few minutes, then asks for a short phrase."
                : "Each early stop waits a few minutes first."
        case .hardcore:
            if let endsAt = resolvedEndDate(for: active, clock: clock) {
                let resolvedCalendar = calendar ?? clock.calendar()
                let formatted = FlintEndTimeFormatting.display(
                    endsAt,
                    relativeTo: clock.now(),
                    calendar: resolvedCalendar,
                    timeZone: timeZone,
                    locale: locale
                )
                return "Hardcore runs until \(formatted) unless you use Emergency Pass."
            }
            return "Hardcore runs until the set end unless you use Emergency Pass."
        }
    }

    static func spokenLevelDetail(
        for active: FlintActiveSession,
        clock: FlintClock,
        calendar: Calendar? = nil,
        timeZone: TimeZone? = nil,
        locale: Locale = .current
    ) -> String {
        switch active.breakLevel {
        case .easy, .harder:
            return levelDetail(
                for: active,
                clock: clock,
                calendar: calendar,
                timeZone: timeZone,
                locale: locale
            )
        case .hardcore:
            if let endsAt = resolvedEndDate(for: active, clock: clock) {
                let resolvedCalendar = calendar ?? clock.calendar()
                let formatted = FlintEndTimeFormatting.spoken(
                    endsAt,
                    relativeTo: clock.now(),
                    calendar: resolvedCalendar,
                    timeZone: timeZone,
                    locale: locale
                )
                return "Hardcore runs until \(formatted) unless you use Emergency Pass."
            }
            return "Hardcore runs until the set end unless you use Emergency Pass."
        }
    }

    private func levelDetail(_ active: FlintActiveSession) -> String {
        Self.levelDetail(for: active, clock: vm.sessionClock)
    }

    private func spokenLevelDetail(_ active: FlintActiveSession) -> String {
        Self.spokenLevelDetail(for: active, clock: vm.sessionClock)
    }

    private var showsActiveBreakStatus: Bool {
        #if DEBUG
        if vm.debugActiveBreakPreview { return true }
        #endif
        return vm.ordinaryBreak != nil
    }

    var cooldownAccessibilityLabel: String {
        if vm.isBreakCooldownSuppressedBySessionEnd {
            return "No more breaks before this session ends"
        }
        let rem = max(1, vm.breakCooldownRemainingCount ?? 1)
        let breaksText = rem == 1 ? "1 break" : "\(rem) breaks"
        return "Next break available in \(Self.spoken(vm.breakCooldownRemaining)). \(breaksText) left this session."
    }

    var breakButtonAccessibilityHint: String {
        if vm.breakPreview.kind == .confirm, let rem = vm.breakPreview.remainingBreaks {
            let breaksText = rem == 1 ? "1 break" : "\(rem) breaks"
            let categorySuffix = vm.breakPreview.message.contains("whole categories")
                ? " Selected categories are released as whole categories." : ""
            return "Up to 5 minutes of access. \(breaksText) left this session.\(categorySuffix)"
        }
        return vm.breakPreview.message
    }

    static func breakTransitionAnnouncement(
        previousID: String?,
        newID: String?,
        hydrated: Bool,
        resumingBreak: Bool,
        recoveryGate: FlintPassRecoveryGate,
        hasActiveSession: Bool
    ) -> String? {
        guard hydrated, newID != previousID else { return nil }
        if newID != nil {
            return "5-minute break started"
        }
        guard !resumingBreak, hasActiveSession, recoveryGate == .enforcing else { return nil }
        return "Break ended. Protection is back."
    }

    static func resumeCompletionAnnouncement(
        restoring: Bool,
        ordinaryBreakID: String?,
        recoveryGate: FlintPassRecoveryGate,
        hasActiveSession: Bool
    ) -> String? {
        guard !restoring, ordinaryBreakID == nil, hasActiveSession, recoveryGate == .enforcing else { return nil }
        return "Break ended. Protection is back."
    }

    @ViewBuilder private func activeBreakControls(_ active: FlintActiveSession) -> some View {
        let pending = vm.ordinaryBreak?.applicationPending == true
        VStack(alignment: .leading, spacing: 12) {
            Text(pending ? "Applying break" : "Break · \(Self.clock(vm.breakRemaining)) left")
                .flintSecondary(12)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("session.break.status")
                .accessibilityLabel(
                    SessionBreakActionLayout.breakStatusAccessibilityLabel(
                        applicationPending: pending,
                        remaining: vm.breakRemaining
                    )
                )

            Button(SessionBreakActionLayout.resumeButtonTitle, action: vm.resumeBreakNow)
                .buttonStyle(BoneButtonStyle())
                .accessibilityIdentifier("session.break.resume")

            if let endTitle = SessionBreakActionLayout.endButtonTitle(for: active.breakLevel) {
                FlintHairline()
                    .padding(.vertical, 2)

                if SessionBreakActionLayout.requiresEndConfirmationDialog(for: active.breakLevel) {
                    Button(endTitle) {
                        confirmingEndSessionDuringBreak = true
                    }
                    .buttonStyle(QuietButtonStyle(color: FlintBrand.danger))
                    .accessibilityIdentifier("session.break.endSession")
                    .accessibilityHint("Asks for confirmation before ending this focus session.")
                } else {
                    Button(endTitle, action: vm.stop)
                        .buttonStyle(QuietButtonStyle(color: FlintBrand.danger))
                        .accessibilityIdentifier("session.break.endSession")
                        .accessibilityHint(vm.stopPreview)
                }
            }
        }
    }

    @ViewBuilder private func breakStatusPreview(_ active: FlintActiveSession) -> some View {
        if vm.isInPomodoroRest {
            EmptyView()
        } else if let cooldownLine = vm.breakCooldownStatusLine {
            Text(cooldownLine)
                .flintSecondary(12)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("session.break.status")
                .accessibilityLabel(cooldownAccessibilityLabel)
        } else if vm.breakPreview.isActionable {
            if let statusLine = vm.breakPreview.statusLine {
                Text(statusLine)
                    .flintSecondary(12)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("session.break.status")
            } else {
                EmptyView()
            }
        } else {
            Text(vm.breakPreview.statusLine ?? vm.breakPreview.message)
                .flintSecondary(12)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("session.break.status")
        }
    }

    @ViewBuilder private func breakRow(_ active: FlintActiveSession) -> some View {
        let showBreakButton = vm.breakPreview.isActionable && !vm.isInPomodoroRest && !showsActiveBreakStatus
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if showBreakButton {
                    breakActionButton
                }
                Spacer(minLength: 8)
                endEarlyControl(active)
            }
            VStack(alignment: .leading, spacing: 8) {
                if showBreakButton {
                    breakActionButton
                }
                endEarlyControl(active)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var breakActionButton: some View {
        Button(action: vm.requestBreak) {
            Text("Take a 5-minute break")
        }
        .buttonStyle(GhostButtonStyle(height: 44))
        .accessibilityLabel("Take a 5-minute break")
        .accessibilityHint(breakButtonAccessibilityHint)
    }

    @ViewBuilder private func endEarlyControl(_ active: FlintActiveSession) -> some View {
        if active.breakLevel != .hardcore {
            Button("End early", action: vm.stop)
                .buttonStyle(GhostButtonStyle(height: 44))
                .accessibilityHint(vm.stopPreview)
        } else {
            Text(vm.stopPreview)
                .font(FlintFont.text(12))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func refreshPassStatus() {
        let request = UUID(); passRefreshID = request
        Task {
            let result = await FlintEmergencyPassController.displayStatus()
            guard passRefreshID == request else { return }
            passStatus = try? result.get()
        }
    }

    private func levelName(_ level: BreakLevel) -> String {
        switch level {
        case .easy: "Easy"
        case .harder: "Harder"
        case .hardcore: "Hardcore"
        }
    }

    private func levelLine(_ level: BreakLevel) -> String {
        switch level {
        case .easy: "Stop any time"
        case .harder: "Stopping takes a short wait"
        case .hardcore: "Locked until it ends"
        }
    }

    static func clock(_ t: TimeInterval) -> String {
        let total = Int(t.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func spoken(_ t: TimeInterval) -> String {
        let total = max(0, Int(t.rounded()))
        if total < 60 { return "less than 1 minute" }
        let h = total / 3600, m = (total % 3600) / 60
        let hourText = h == 1 ? "1 hour" : "\(h) hours"
        let minuteText = m == 1 ? "1 minute" : "\(m) minutes"
        if h > 0 {
            return m > 0 ? "\(hourText) \(minuteText)" : hourText
        }
        return minuteText
    }
}

/// The sun's path across a session: dotted arc, solid travelled part, and breathing ember.
struct SunArc: View {
    let progress: Double
    var showsRings = true
    var complete = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    private let p0 = CGPoint(x: 50, y: 470), p1 = CGPoint(x: 195, y: 140), p2 = CGPoint(x: 340, y: 470)

    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width / 390
            let t = complete ? 1 : progress
            let point = bezier(t)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    ctx.scaleBy(x: s, y: s)
                    var full = Path()
                    full.move(to: p0); full.addQuadCurve(to: p2, control: p1)
                    if complete {
                        ctx.stroke(full, with: .color(FlintBrand.bone(0.35)), lineWidth: 1.2)
                    } else {
                        ctx.stroke(full, with: .color(FlintBrand.bone(0.22)),
                                   style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 7]))
                        var done = Path()
                        let c = CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t)
                        done.move(to: p0); done.addQuadCurve(to: point, control: c)
                        ctx.stroke(done, with: .color(FlintBrand.bone(0.5)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                        ctx.fill(Path(ellipseIn: CGRect(x: p2.x - 3, y: p2.y - 3, width: 6, height: 6)), with: .color(FlintBrand.bone(0.4)))
                    }
                }
                if showsRings && !complete {
                    ForEach([78.0, 104.0], id: \.self) { r in
                        Circle()
                            .stroke(FlintBrand.flame, lineWidth: r > 90 ? 0.8 : 1)
                            .frame(width: r * 2 * s, height: r * 2 * s)
                            .scaleEffect(reduceMotion ? 1 : (breathe ? 1.18 : 0.82))
                            .opacity(reduceMotion ? 0.4 : (breathe ? 0.6 : 0.25))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 4).repeatForever(autoreverses: true)
                                .delay(r > 90 ? 1 : 0), value: breathe)
                            .position(x: point.x * s, y: point.y * s)
                    }
                }
                EmberOrb(radius: (complete ? 40 : 44) * s, haloRadius: (complete ? 170 : 150) * s)
                    .position(x: point.x * s, y: (complete ? point.y - 8 : point.y) * s)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear { breathe = true }
    }

    private func bezier(_ t: Double) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
                       y: u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y)
    }
}

/// Coarse VoiceOver copy for `BreakWaitView` so 1-second timer ticks don't disrupt focus.
enum BreakWaitVoiceOver {
    static func bucketSeconds(for remaining: TimeInterval) -> Int {
        let secs = max(0, Int(remaining.rounded(.up)))
        if secs == 0 { return 0 }
        if secs <= 5 { return 5 }
        if secs <= 10 { return 10 }
        if secs <= 15 { return 15 }
        return ((secs + 14) / 15) * 15
    }

    static func countdownLabel(remaining: TimeInterval, finalAction: String) -> String {
        let bucket = bucketSeconds(for: remaining)
        if bucket == 0 { return readyAnnouncement(finalAction: finalAction) }
        if bucket < 60 { return "About \(bucket) seconds until \(finalAction)" }
        let minutes = bucket / 60
        let rem = bucket % 60
        if rem == 0 {
            return "About \(minutes) \(minutes == 1 ? "minute" : "minutes") until \(finalAction)"
        }
        return "About \(minutes) \(minutes == 1 ? "minute" : "minutes") \(rem) seconds until \(finalAction)"
    }

    static func readyAnnouncement(finalAction: String) -> String {
        "\(finalAction) is ready to confirm"
    }

    static func confirmButtonAccessibilityLabel(remaining: TimeInterval, finalAction: String) -> String {
        remaining > 0 ? "\(finalAction), waiting" : finalAction
    }

    static func shouldPostReadyAnnouncement(remaining: TimeInterval, alreadyAnnounced: inout Bool) -> Bool {
        if remaining > 0 {
            alreadyAnnounced = false
            return false
        }
        guard !alreadyAnnounced else { return false }
        alreadyAnnounced = true
        return true
    }
}

/// Harder's friction: a breathing wait before an early stop.
struct BreakWaitView: View {
    let wait: SessionViewModel.HarderStop
    let onBack: () -> Void
    let onStop: () -> Void
    var finalAction = "End early"
    var heading = "Harder · End early requested"
    var explanation = "After the wait, confirm End early. If the urge has passed, go back — that doesn't count against you."
    var readyExplanation: String?

    @State private var now = Date()
    @State private var breathe = false
    @State private var announcedReady = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var total: TimeInterval { max(1, wait.total) }

    private func remaining(for currentWait: SessionViewModel.HarderStop, at date: Date) -> TimeInterval {
        switch currentWait {
        case let .waiting(until, _): return max(0, until.timeIntervalSince(date))
        case .ready: return 0
        }
    }

    private var left: TimeInterval {
        remaining(for: wait, at: now)
    }

    private func postReadyAnnouncementIfNeeded(for currentWait: SessionViewModel.HarderStop, at date: Date) {
        let currentRemaining = remaining(for: currentWait, at: date)
        guard BreakWaitVoiceOver.shouldPostReadyAnnouncement(remaining: currentRemaining, alreadyAnnounced: &announcedReady) else {
            return
        }
        UIAccessibility.post(notification: .announcement, argument: BreakWaitVoiceOver.readyAnnouncement(finalAction: finalAction))
    }

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            GeometryReader { geometry in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        Text(heading)
                            .flintEyebrow()
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(minHeight: 30)
                            .background(RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? 14 : 15, style: .continuous).fill(FlintBrand.card))
                            .overlay(RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? 14 : 15, style: .continuous).strokeBorder(FlintBrand.border))
                            .padding(.top, 24)
                        Text("Breathe while you wait.")
                            .flintTitle(30)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 18)
                            .padding(.horizontal, 20)
                        Text(left == 0 ? (readyExplanation ?? explanation) : explanation)
                            .flintSecondary(15)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .frame(maxWidth: 300)
                            .padding(.top, 10)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 24)
                        ZStack {
                            Circle()
                                .fill(RadialGradient(colors: [FlintBrand.ember.opacity(0.26), FlintBrand.ember.opacity(0.06),
                                                              FlintBrand.ember.opacity(0)],
                                                     center: .center, startRadius: 0, endRadius: 130))
                                .frame(width: 280, height: 280)
                                .scaleEffect(reduceMotion ? 0.9 : (breathe ? 1 : 0.78))
                            Circle().stroke(FlintBrand.border, lineWidth: 2).frame(width: 256, height: 256)
                            Circle()
                                .trim(from: 0, to: 1 - left / total)
                                .stroke(FlintBrand.emberText, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 256, height: 256)
                            VStack(spacing: 8) {
                                Text(SessionView.clock(left)).flintNumber(64)
                                Text(reduceMotion ? "breathe slowly" : (breathe ? "breathe out" : "breathe in")).flintSecondary()
                            }
                        }
                        .frame(width: 280, height: 280)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(BreakWaitVoiceOver.countdownLabel(remaining: left, finalAction: finalAction))
                        Spacer(minLength: 24)

                        VStack(spacing: 8) {
                            Button("I’m good, go back", action: onBack).buttonStyle(BoneButtonStyle())
                            let confirmShape = RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? 18 : 24, style: .continuous)
                            Button(action: onStop) {
                                Text(left > 0 ? "\(finalAction) · in \(SessionView.clock(left))" : finalAction)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(QuietButtonStyle())
                            .overlay(confirmShape.strokeBorder(FlintBrand.controlBorder))
                            .disabled(left > 0)
                            .accessibilityLabel(BreakWaitVoiceOver.confirmButtonAccessibilityLabel(remaining: left, finalAction: finalAction))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 36)
                    .frame(minHeight: geometry.size.height)
                }
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { tick in
            now = tick
            postReadyAnnouncementIfNeeded(for: wait, at: tick)
        }
        .onChange(of: wait) { updatedWait in
            let sample = Date()
            now = sample
            postReadyAnnouncementIfNeeded(for: updatedWait, at: sample)
        }
        .onAppear {
            let sample = Date()
            now = sample
            postReadyAnnouncementIfNeeded(for: wait, at: sample)
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 4).repeatForever(autoreverses: true)) { breathe = true }
        }
    }
}

/// Rounded top corners only (iOS 16 has no `UnevenRoundedRectangle`).
struct UnevenTop: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

/// A session ran to its end: actual focused duration and Done.
struct SessionCompleteView: View {
    @ObservedObject private var history = FocusHistoryModel.shared
    let finished: SessionViewModel.Finished
    let onDone: () -> Void
    let onAgain: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                EmberLandscape(horizonOffset: 8, orbCenter: nil, showsMist: false)
                SunArc(progress: 1, showsRings: false, complete: true)
            } else {
                FlintGroundBackground(fadeHeight: 280, glow: 0.14)
            }
            GeometryReader { geometry in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        Text("\(FlintDisplayText.trimmedName(finished.name, fallback: "Focus")) · Complete")
                            .flintEyebrow(FlintBrand.mist)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 30)
                            .background(Capsule().fill(FlintBrand.card))
                            .overlay(Capsule().strokeBorder(FlintBrand.border))
                            .padding(.top, 48)

                        Text("The ember has set.")
                            .flintTitle(34)
                            .padding(.top, 18)
                        Text(completeLine)
                            .flintSecondary(15)
                            .padding(.top, 10)
                        if let rounds = finished.roundsText {
                            Text(rounds)
                                .flintSecondary(13)
                                .padding(.top, 4)
                                .accessibilityIdentifier("session.complete.rounds")
                        }
                        if finished.isPreview { Text("DEBUG · Seeded preview events").flintSecondary(12).padding(.top, 8) }
                        if finished.historyDegraded { Text(FocusHistoryText.degraded).flintSecondary(13).padding(.top, 8) }

                        Spacer(minLength: 24)
                        stats
                        Spacer(minLength: 16).frame(maxHeight: 28)

                        VStack(spacing: 8) {
                            Button("Done", action: onDone).buttonStyle(BoneButtonStyle())
                            Button("Go again", action: onAgain).buttonStyle(QuietButtonStyle())
                                .frame(minHeight: 48)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 36)
                    .frame(minHeight: geometry.size.height)
                }
            }
        }
    }

    private var completeLine: String {
        let minutes = Int((finished.focusedSeconds / 60).rounded())
        if minutes >= 60 {
            let h = minutes / 60, m = minutes % 60
            return m == 0 ? "\(h) hours, start to finish." : "\(h) hours \(m) minutes, start to finish."
        }
        return "\(minutes) \(minutes == 1 ? "minute" : "minutes"), start to finish."
    }

    private var stats: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            statCard(value: FocusHistoryText.duration(finished.todaySeconds), label: "Today")
            statCard(value: FocusHistoryText.duration(finished.focusedSeconds), label: "This session")
        }
    }

    private func statCard(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(FlintFont.display(24, relativeTo: .title2))
                .monospacedDigit()
                .foregroundStyle(FlintBrand.bone)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(FlintFont.text(11, weight: .semibold, relativeTo: .caption2))
                .tracking(1.4)
                .textCase(.uppercase)
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card.opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
    }
}
